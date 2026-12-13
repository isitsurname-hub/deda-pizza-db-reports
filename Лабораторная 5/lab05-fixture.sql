-- Контрольный набор ЛР5 для отдельной базы после db/install.sql.
-- Сценарий рассчитан на запуск внутри транзакции.
SET LOCAL search_path TO deda_pizza, pg_catalog;

CREATE TEMP TABLE lab05_clock ON COMMIT DROP AS
SELECT CURRENT_DATE - 1 + time '12:00' AS recent_day;

INSERT INTO client (client_id, full_name, phone) VALUES
    (501, 'Клиент A', '+79990000501'), (502, 'Клиент B', '+79990000502');

INSERT INTO customer_order (
    order_id, restaurant_id, client_id, order_type, delivery_address, delivery_area_id,
    created_at, planned_ready_at, current_status, cancel_reason
)
SELECT id, restaurant_id, client_id, kind,
       CASE WHEN kind = 'delivery' THEN 'Тестовый адрес' END,
       CASE WHEN kind = 'delivery' THEN restaurant_id END,
       recent_day + age, recent_day + age + make_interval(mins => ready_minutes),
       status::order_status, CASE WHEN status = 'cancelled' THEN 'Тестовая отмена' END
FROM lab05_clock CROSS JOIN (VALUES
    (501, -1, 501, 'delivery', interval '0', 15, 'completed'),
    (502, -1, 502, 'delivery', interval '0', 30, 'completed'),
    (503, -1, 501, 'takeaway', interval '0', 30, 'cancelled'),
    (504, -1, 501, 'takeaway', interval '0', 30, 'cancelled'),
    (505, -1, 501, 'delivery', interval '-1 month', 30, 'completed'),
    (506, -2, 502, 'delivery', interval '0', 30, 'returned_to_restaurant'),
    (507, -1, 501, 'takeaway', interval '-3 months', 30, 'completed')
) AS source(id, restaurant_id, client_id, kind, age, ready_minutes, status);

INSERT INTO order_item (order_item_id, order_id, pizza_id, size_id, recipe_id, quantity) VALUES
    (501, 501, -1, -1, -2, 2), (502, 502, -2, -1, -3, 1),
    (503, 503, -1, -1, -2, 1), (504, 504, -1, -1, -2, 1),
    (505, 505, -1, -1, -2, 1), (506, 506, -1, -1, -2, 1),
    (507, 507, -1, -1, -1, 1);

INSERT INTO position_modification (
    order_item_id, size_id, change_id, change_type, ingredient_id, pizza_partner_id,
    partner_recipe_id, target_half, quantity, price_delta, created_at
)
SELECT id, -1, change_id, kind::change_kind, ingredient_id, partner_id, partner_recipe,
       target, quantity, delta, recent_day
FROM lab05_clock CROSS JOIN (VALUES
    (501, -3, 'HALF', NULL, -2, -3, 'whole', NULL, 40),
    (501, -1, 'ADD', -3, NULL, NULL, 'base', 1, 25),
    (502, -2, 'REMOVE', -4, NULL, NULL, 'whole', NULL, -30)
) AS source(id, change_id, kind, ingredient_id, partner_id, partner_recipe, target, quantity, delta);

INSERT INTO status_event (order_id, status, employee_id, event_time, reason)
SELECT orders.order_id, source.status::order_status, CASE WHEN restaurant_id = -1 THEN -1 ELSE -3 END,
       created_at + make_interval(mins => minutes),
       CASE WHEN source.status IN ('cancelled', 'returned_to_restaurant') THEN 'Тестовая причина' END
FROM customer_order AS orders JOIN (VALUES
    (501, 'cooking_started', 5), (501, 'ready', 20), (501, 'completed', 72),
    (502, 'cooking_started', 10), (502, 'ready', 30), (502, 'completed', 55),
    (503, 'cooking_started', 5), (503, 'cancelled', 15), (504, 'cancelled', 4),
    (505, 'cooking_started', 5), (505, 'ready', 15), (505, 'completed', 45),
    (506, 'cooking_started', 5), (506, 'ready', 25), (506, 'returned_to_restaurant', 70),
    (507, 'cooking_started', 5), (507, 'ready', 56), (507, 'completed', 60)
) AS source(order_id, status, minutes) USING (order_id);

UPDATE ingredient_batch SET quantity = 525, remaining = 50, expire_at = CURRENT_DATE + 30
WHERE batch_id = -3;
INSERT INTO ingredient_batch (
    batch_id, ingredient_id, batch_number, supplier_name, received_at, expire_at, quantity, remaining
) VALUES
    (501, -3, 'CHEESE-LAB05', 'Учебный поставщик', CURRENT_DATE - 2, CURRENT_DATE + 30, 80, 5),
    (502, -3, 'CHEESE-PAST', 'Учебный поставщик', CURRENT_DATE - 10, CURRENT_DATE - 1, 700, 700);
INSERT INTO ingredient_writeoff (
    restaurant_id, ingredient_id, batch_id, order_item_id, quantity, reason, comment, created_at
)
SELECT orders.restaurant_id, -3, batch_id, orders.order_id, amount, reason,
       CASE WHEN reason = 'cancellation' THEN 'Тестовая причина' END, orders.created_at + interval '30 min'
FROM customer_order AS orders JOIN (VALUES
    (501, -3, 255, 'production'), (501, 501, 75, 'production'), (502, -3, 70, 'production'),
    (503, -3, 75, 'cancellation'), (506, -3, 75, 'production')
) AS source(order_id, batch_id, amount, reason) USING (order_id);

INSERT INTO courier_route (
    route_id, restaurant_id, courier_id, route_date, planned_start_at,
    actual_start_at, planned_end_at, actual_end_at, status
)
SELECT route_id, restaurant_id, courier, orders.created_at::date,
       orders.created_at + interval '32 min', orders.created_at + interval '32 min',
       orders.created_at + interval '80 min', orders.created_at + interval '80 min', 'completed'
FROM customer_order AS orders JOIN (VALUES (501, 501, -2), (505, 505, -2), (506, 506, -4))
    AS source(order_id, route_id, courier) USING (order_id);
INSERT INTO route_point (
    route_id, order_id, sequence, planned_arrival_at, actual_arrival_at, delivery_status, not_delivered_reason
)
SELECT route_id, orders.order_id, sequence,
       orders.created_at + make_interval(mins => planned), orders.created_at + make_interval(mins => arrived),
       status, CASE WHEN status = 'not_delivered' THEN 'Тестовый недовоз' END
FROM customer_order AS orders JOIN (VALUES
    (501, 501, 1, 65, 72, 'delivered'), (502, 501, 2, 59, 55, 'delivered'),
    (505, 505, 1, 45, 45, 'delivered'), (506, 506, 1, 70, 70, 'not_delivered')
) AS source(order_id, route_id, sequence, planned, arrived, status) USING (order_id);

UPDATE promocode
SET valid_from = CURRENT_DATE - 120, valid_to = CURRENT_DATE + 30,
    usage_limit_total = 2, usage_limit_per_client = 1
WHERE promocode_id = -1;
UPDATE promocode SET valid_from = CURRENT_DATE - 120, valid_to = CURRENT_DATE + 30 WHERE promocode_id = -2;
INSERT INTO applied_promocode (
    order_id, promocode_id, code_snapshot, discount_type_snapshot, discount_value_snapshot, discount_amount, applied_at
)
SELECT orders.order_id, promocode_id, promo.code, promo.discount_type, promo.discount_value, discount, orders.created_at
FROM customer_order AS orders JOIN (VALUES (505, -1, 42), (501, -1, 97), (502, -1, 47), (501, -2, 20))
    AS source(order_id, promocode_id, discount) USING (order_id)
JOIN promocode AS promo USING (promocode_id)
ORDER BY orders.created_at, orders.order_id;
INSERT INTO bonus_transaction (client_id, order_id, operation_type, amount, balance_after, created_at)
SELECT 501, 505, 'accrual', 20, 20, recent_day - interval '1 month' + interval '45 min' FROM lab05_clock
UNION ALL SELECT 501, 501, 'writeoff', 10, 10, recent_day + interval '1 min' FROM lab05_clock
UNION ALL SELECT 501, 501, 'accrual', 30, 40, recent_day + interval '72 min' FROM lab05_clock;
