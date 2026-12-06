"""Generate and load reproducible Lab 4 test data into PostgreSQL."""

import argparse
import sys
from datetime import datetime, timedelta
from decimal import Decimal
from getpass import getpass
from pathlib import Path
from random import Random

import psycopg
from faker import Faker
from psycopg import sql


CATALOG = (
    (-2, -1, -1, 420),
    (-3, -2, -1, 500),
    (-4, -1, -2, 550),
    (-5, -2, -2, 650),
)

RECIPE_NORMS = {
    -2: {-1: 200, -2: 50, -3: 75},
    -3: {-1: 200, -2: 50, -3: 70, -4: 55},
    -4: {-1: 260, -2: 60, -3: 95},
    -5: {-1: 260, -2: 60, -3: 90, -4: 70},
}

COLUMNS = {
    "client": "client_id, full_name, phone, bonus_balance, registered_at",
    "customer_order": (
        "order_id, restaurant_id, client_id, order_type, delivery_address, "
        "delivery_area_id, created_at, planned_ready_at, "
        "payment_method, paid_at, current_status, cancel_reason"
    ),
    "order_item": "order_item_id, order_id, pizza_id, size_id, recipe_id, quantity",
    "position_modification": (
        "order_item_id, size_id, change_id, change_type, ingredient_id, pizza_partner_id, partner_recipe_id, "
        "target_half, quantity, price_delta, created_at"
    ),
    "status_event": "order_id, status, employee_id, event_time, reason",
    "ingredient_writeoff": "restaurant_id, ingredient_id, batch_id, order_item_id, quantity, reason, comment, created_at",
    "courier_route": (
        "route_id, restaurant_id, courier_id, route_date, planned_start_at, "
        "actual_start_at, planned_end_at, actual_end_at, status"
    ),
    "route_point": (
        "route_id, order_id, sequence, planned_arrival_at, actual_arrival_at, "
        "delivery_status, not_delivered_reason"
    ),
    "applied_promocode": (
        "order_id, promocode_id, code_snapshot, discount_type_snapshot, "
        "discount_value_snapshot, discount_amount, applied_at"
    ),
    "bonus_transaction": "client_id, order_id, operation_type, amount, balance_after, created_at",
}


def ingredient_use(recipe, modification):
    norms = RECIPE_NORMS[recipe]
    amounts = {ingredient: Decimal(amount) for ingredient, amount in norms.items()}
    if modification is None:
        return amounts

    _, kind, ingredient, _, partner_recipe, _, portions, _ = modification
    if kind == "HALF":
        partner = RECIPE_NORMS[partner_recipe]
        return {
            key: Decimal(norms.get(key, 0) + partner.get(key, 0)) / 2
            for key in sorted(norms.keys() | partner.keys(), reverse=True)
        }
    if kind == "ADD":
        amounts[ingredient] += portions * norms[ingredient]
    else:
        amounts.pop(ingredient)
    return amounts


def build_rows(order_count, seed):
    random = Random(seed)
    fake = Faker("ru_RU")
    fake.seed_instance(seed)
    rows = {table: [] for table in COLUMNS}
    client_count = max(10, (order_count + 2) // 3)
    balances = [0] * client_count
    start = datetime(2026, 10, 5, 12)
    stock_used = {ingredient: Decimal(0) for ingredient in (-1, -2, -3, -4)}

    for number in range(1, order_count + 1):
        order_id = -number
        client_index = random.randrange(client_count - 1)
        client_id = -(client_index + 1)
        center = random.randrange(2) == 0
        restaurant, manager, courier = (-1, -1, -2) if center else (-2, -3, -4)
        address = "Москва, ул. Тверская, 1" if center else "Москва, Ленинградский проспект, 10"
        recipe, pizza, size, price = random.choice(CATALOG)
        quantity = random.randint(1, 3)
        created = start + timedelta(minutes=(number - 1) * 14400 / order_count)
        paid = created + timedelta(minutes=2)
        cooking = paid + timedelta(minutes=3)
        ready = cooking + timedelta(minutes=random.randint(7, 24))
        delivered = ready + timedelta(minutes=20)
        kind = random.choice(("delivery", "takeaway", "dine_in"))
        outcome = random.randrange(10)
        state = "completed"
        reason = None
        mod = None

        if recipe == -2 and number % 3 == 0:
            mod, price = (-1, "ADD", -3, None, None, "whole", 1, 50), price + 50
        elif recipe == -2 and number % 3 == 1:
            mod, price = (-3, "HALF", None, -2, -3, "whole", None, 40), price + 40
        elif recipe == -3 and number % 3 == 0:
            mod, price = (-2, "REMOVE", -4, None, None, "whole", None, -30), price - 30

        if outcome == 0:
            state, reason = "cancelled", "Отмена до начала приготовления"
        elif kind == "delivery" and outcome == 1:
            state, reason = "returned_to_restaurant", "Клиент не вышел на связь"

        total = price * quantity
        discount = Decimal(total) / 10 if number % 5 == 0 else Decimal(0)
        cooked_then_cancelled = state == "cancelled" and number % 2 == 0
        if cooked_then_cancelled:
            reason = "Отмена после начала приготовления"
        pay_at = None if state == "cancelled" and not cooked_then_cancelled else paid
        rows["customer_order"].append((
            order_id, restaurant, client_id, kind, address if kind == "delivery" else None,
            restaurant if kind == "delivery" else None, created, ready,
            "card" if pay_at else None, pay_at,
            state, reason if state == "cancelled" else None,
        ))
        rows["order_item"].append((order_id, order_id, pizza, size, recipe, quantity))
        if mod:
            rows["position_modification"].append((order_id, size, *mod, created))
        rows["status_event"].append((order_id, "accepted", manager, created, None))
        if state == "cancelled":
            if cooked_then_cancelled:
                rows["status_event"].extend((
                    (order_id, "paid", manager, paid, None),
                    (order_id, "cooking_started", manager, cooking, None),
                ))
            cancelled_at = ready if cooked_then_cancelled else paid
            rows["status_event"].append((order_id, state, manager, cancelled_at, reason))
        else:
            rows["status_event"].extend((
                (order_id, "paid", manager, paid, None),
                (order_id, "cooking_started", manager, cooking, None),
                (order_id, "ready", manager, ready, None),
            ))
            if kind == "delivery":
                departure = ready + timedelta(minutes=2)
                rows["status_event"].append((order_id, "handed_to_courier", courier, departure, None))
                rows["courier_route"].append((
                    order_id, restaurant, courier, departure.date(), departure, departure, delivered, delivered, "completed",
                ))
                rows["route_point"].append((
                    order_id, order_id, 1, delivered, delivered,
                    "delivered" if state == "completed" else "not_delivered", reason,
                ))
            rows["status_event"].append((order_id, state, courier if kind == "delivery" else manager, delivered, reason))
        if state == "completed" or cooked_then_cancelled:
            writeoff_reason = "cancellation" if cooked_then_cancelled else "production"
            writeoff_time = cancelled_at if cooked_then_cancelled else delivered
            for ingredient, amount in ingredient_use(recipe, mod).items():
                used = amount * quantity
                stock_used[ingredient] += used
                rows["ingredient_writeoff"].append((
                    restaurant, ingredient, ingredient, order_id, used, writeoff_reason,
                    reason if cooked_then_cancelled else None, writeoff_time,
                ))
        if discount and state != "cancelled":
            rows["applied_promocode"].append((order_id, -1, "DEDA10", "percent", 10, discount, created))

        if state == "completed":
            accrual = max(1, int((total - discount) / 20))
            rows["bonus_transaction"].append((client_id, order_id, "accrual", accrual, None, delivered))

    rows["bonus_transaction"].sort(key=lambda row: row[-1])
    for index, (client_id, order_id, operation, amount, _, happened_at) in enumerate(rows["bonus_transaction"]):
        client_index = -client_id - 1
        balances[client_index] += amount
        rows["bonus_transaction"][index] = (client_id, order_id, operation, amount, balances[client_index], happened_at)

    for index, balance in enumerate(balances):
        rows["client"].append((
            -(index + 1), fake.name(), fake.unique.numerify("+7999#######"),
            balance, fake.date_time_between_dates(
                datetime_start=start - timedelta(days=365),
                datetime_end=start - timedelta(days=1),
            ),
        ))
    return rows, stock_used


def prompt_password(user):
    if sys.stdin.isatty():
        return getpass(f"PostgreSQL password for {user}: ")

    import tkinter
    from tkinter import simpledialog

    window = tkinter.Tk()
    window.withdraw()
    try:
        return simpledialog.askstring("PostgreSQL", f"Password for {user}:", show="•", parent=window)
    finally:
        window.destroy()


def load_dataset(connection, rows, stock_used):
    checks = Path(__file__).resolve().parents[1] / "tests" / "sql" / "lab04-smoke.sql"
    with connection.cursor() as cursor:
        cursor.execute("SET LOCAL search_path TO deda_pizza, pg_catalog")
        # Serialize fixture loads and reject an already populated order dataset.
        cursor.execute("LOCK TABLE customer_order IN SHARE ROW EXCLUSIVE MODE")
        if cursor.execute("SELECT EXISTS (SELECT 1 FROM customer_order)").fetchone()[0]:
            raise ValueError("This database already has orders. Use a fresh lab database for the fixture.")

        for table, records in rows.items():
            if not records:
                continue
            columns = sql.SQL(", ").join(map(sql.Identifier, COLUMNS[table].split(", ")))
            statement = sql.SQL("COPY {} ({}) FROM STDIN").format(sql.Identifier(table), columns)
            with cursor.copy(statement) as copy:
                for record in records:
                    copy.write_row(record)

        cursor.executemany(
            "UPDATE ingredient_batch SET remaining = remaining - %s WHERE batch_id = %s",
            [(amount, batch) for batch, amount in stock_used.items()],
        )
        cursor.execute(checks.read_text(encoding="utf-8"))


def connect(args):
    settings = {
        "host": args.host,
        "port": args.port,
        "dbname": args.db,
        "user": args.user,
        "connect_timeout": 5,
    }
    try:
        return psycopg.connect(**settings)
    except psycopg.OperationalError as error:
        if args.use_saved_password or error.pgconn is None or not error.pgconn.needs_password:
            raise

    password = prompt_password(args.user)
    if password is None:
        return None
    return psycopg.connect(**settings, password=password)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="localhost")
    parser.add_argument("--db", default="deda_pizza")
    parser.add_argument("--user", default="postgres")
    parser.add_argument("--port", type=int, default=5432)
    parser.add_argument("--orders", type=int, default=1000)
    parser.add_argument("--seed", type=int, default=79)
    parser.add_argument("--use-saved-password", action="store_true", help="Do not prompt for a PostgreSQL password")
    args = parser.parse_args()
    if not 1 <= args.orders <= 100_000:
        parser.error("--orders must be between 1 and 100000")

    try:
        connection = connect(args)
        if connection is None:
            print("Load cancelled.")
            return 0
        with connection:
            rows, stock_used = build_rows(args.orders, args.seed)
            load_dataset(connection, rows, stock_used)
    except (psycopg.Error, ValueError) as error:
        print(f"Load failed: {error}", file=sys.stderr)
        return 1

    print(f"Loaded {len(rows['customer_order']):,} orders and {len(rows['status_event']):,} status events.")
    print("Database checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
