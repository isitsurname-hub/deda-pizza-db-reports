"""Run via scripts/check_labs.py 6 on a fresh fixture."""
import json
from concurrent.futures import ThreadPoolExecutor
from time import sleep
from pathlib import Path
import psycopg

setup = """
INSERT INTO client(client_id,full_name,phone,bonus_balance) VALUES (79,'Тест','7900',500);
INSERT INTO bonus_transaction(client_id,operation_type,amount,balance_after,created_by)
VALUES(79,'adjustment',500,500,-1);
UPDATE promocode SET valid_from=now()-interval '1 day',valid_to=now()+interval '1 day';
INSERT INTO ingredient_batch(batch_id,ingredient_id,batch_number,supplier_name,
received_at,expire_at,quantity,remaining) VALUES
(71,-1,'A','Тест',current_date-2,current_date+1,10,10),
(72,-1,'B','Тест',current_date-2,current_date+1,10,10),
(73,-1,'C','Тест',current_date-2,current_date-1,10,10);
INSERT INTO employee(employee_id,restaurant_id,full_name,phone,role,hire_date)
VALUES(79,-1,'Второй','791','courier',current_date-1);
INSERT INTO customer_order(order_id,restaurant_id,client_id,order_type,delivery_address,
delivery_area_id,created_at,current_status)
SELECT n,-1,79,'delivery',boundary,-1,now()-interval '5 minutes','ready'
FROM delivery_area CROSS JOIN generate_series(71,72) n WHERE area_id=-1;
INSERT INTO order_item(order_id,pizza_id,size_id,recipe_id,quantity)
VALUES (71,-1,-1,-2,1),(72,-1,-1,-2,1);
INSERT INTO status_event(order_id,status,employee_id,event_time)
SELECT n,'ready',-1,now()-interval '1 minute' FROM generate_series(71,72) n;
"""
db.execute(setup)
checks = []
review = globals().get("review", False)
if review:
    previous = json.loads(Path("labs/06-triggers/results.json").read_text(encoding="utf8"))["checks"]
    repeat = {row[0] for row in previous[11:30]+previous[31:37]}
def scalar(query):
    row = db.execute(query).fetchone()
    return str(row[0]) if row else 'нет строк'

def snapshot():
    return [db.execute("select * from "+t+" order by 1").fetchall() for t in
        "recipe ingredient_quantity ingredient_batch ingredient_writeoff customer_order order_item position_modification applied_promocode bonus_transaction client status_event courier_route route_point".split()]

extra = False

def test(title, statement, expected, prep="", query=None):
    if review and not extra and title not in repeat:
        return
    query = query or monitor
    with db.transaction(force_rollback=True):
        if prep:
            db.execute(prep)
        before = scalar(query)
        original = snapshot()
        result = "OK"
        try:
            with db.transaction():
                cursor = db.execute(statement)
                if "ON CONFLICT" in statement:
                    rows = cursor.fetchall()
                    assert rows == ([(7902,)] if "7902" in statement else [])
                    result = cursor.statusmessage+" "+str(rows)
        except psycopg.Error as error:
            result = error.diag.message_primary
            assert snapshot() == original, title
        after = scalar(query)
        ok = (expected[1:] in result and result != "OK") if expected.startswith("!") else ((result == "OK" or result.startswith("INSERT 0 ")) and after == expected)
        print(title, result, after)
        assert ok, (title,expected,result,after)
        checks.append([title,prep,statement,query,before,expected,result,after])

monitor = "SELECT count(*) FROM recipe"
insert = "INSERT INTO recipe(pizza_id,size_id,version,base_price,valid_from,valid_to) VALUES "
pair = insert+"(-1,-1,3,200,'2024-01-01','2024-06-30'),(-1,-1,4,210,'2024-07-01','2024-12-31')"
test("Смежные периоды",pair,"7")
test("Общий последний день",pair.replace("07-01","06-30"),"!версией 3")
test("Открытый конец",insert+"(-1,-1,3,200,'2030-01-01',NULL)","!версией 2")
test("Две строки без самоконфликта","UPDATE recipe SET valid_from=valid_from+1 WHERE version>=3","2",pair,
     "SELECT count(*) FROM recipe WHERE version>=3 AND extract(day FROM valid_from)=2")
test("Пересечение при UPDATE","UPDATE recipe SET valid_to='2026-01-01' WHERE recipe_id=-1","!версией 2")
monitor = "SELECT sum(quantity) FROM ingredient_quantity WHERE recipe_id=-2"
test("Правка нормы","UPDATE ingredient_quantity SET quantity=1 WHERE recipe_id=-2","!версии 2")
test("Новая норма","INSERT INTO ingredient_quantity(recipe_id,ingredient_id,quantity,unit,is_removable) VALUES(-2,-4,1,'g',true)","!версии 2")
test("Удаление нормы","DELETE FROM ingredient_quantity WHERE recipe_id=-2","!версии 2")
test("Перенос в использованный рецепт","UPDATE ingredient_quantity SET recipe_id=-2 WHERE recipe_id=-5 AND ingredient_id=-4","!версии 2")
test("Цена в истории","UPDATE recipe SET base_price=1 WHERE recipe_id=-2","!Цена версии")
test("Неиспользованный состав","UPDATE ingredient_quantity SET quantity=1 WHERE recipe_id=-5","4.000","","SELECT sum(quantity) FROM ingredient_quantity WHERE recipe_id=-5")

monitor = """SELECT string_agg(remaining::int||'/'||status,',' ORDER BY batch_id)
FROM ingredient_batch WHERE batch_id IN (71,72)"""
write = "INSERT INTO ingredient_writeoff(restaurant_id,ingredient_id,batch_id,quantity,reason) VALUES "
one = write+"(-1,-1,71,7,'manual')"
test("Расход семи",one,"3/active,10/active")
test("До нуля",one+",(-1,-1,71,3,'manual')","0/depleted,10/active")
test("Перерасход второй строкой",one+",(-1,-1,71,4,'manual')","!доступно 3")
for title,qty in [("Ноль",0),("Минус",-1),("Сверх остатка",11)]:
    test(title,one.replace(",7,",f",{qty},"),"!доступно 10")
test("Просрочка",one.replace("71","73"),"!Партия C",query="select remaining from ingredient_batch where batch_id=73")
test("День истечения",one,"3/active,10/active","UPDATE ingredient_batch SET expire_at=current_date WHERE batch_id=71")
change = "UPDATE ingredient_writeoff SET "
test("Исправление",change+"quantity=8","2/active,10/active",one)
test("Повтор без изменения",change+"quantity=7","3/active,10/active",one)
test("Другая партия",change+"batch_id=72","10/active,3/active",one)
test("Откат возврата",change+"batch_id=73","!Партия C",one)
test("Удаление","DELETE FROM ingredient_writeoff","!Удаление",one)
test("Возврат из depleted",change+"quantity=1","9/active,10/active",one.replace(",7,",",10,"))

monitor = """SELECT concat_ws('/',(SELECT count(*) FROM customer_order),
 (SELECT count(*) FROM order_item),(SELECT count(*) FROM position_modification),
 (SELECT sum(payable_amount) FROM customer_order_price WHERE order_id NOT IN (71,72)),
 (SELECT bonus_balance FROM client WHERE client_id=79),
 (SELECT count(*) FROM status_event WHERE status='accepted'))"""
prices = monitor
base = dict(pizza_id=-1,size_id=-1,quantity=1)
half = dict(change_id=-3)
add = dict(change_id=-1,quantity=2)
mix = dict(base,quantity=2,changes=[dict(add,target_half="base"),half,dict(change_id=-2,target_half="partner")])
def order(items,code="NULL",bonus=0):
    return f"CALL place_order(-1,79,-1,'{json.dumps(items,separators=(',',':'))}','takeaway',NULL,NULL,{code},{bonus},NULL)"
simple = order([base])
combo = order([mix,dict(base,size_id=-2)],"'DEDA10'",50)
test("Одна позиция",simple,"3/3/0/420.00/500.00/1")
test("HALF, ADD, REMOVE, размер, 10% и бонусы",combo,"3/4/3/1291.00/450.00/1")
test("Снимки и обе версии",combo,"-2,-3,40.00,25.00,-15.00,149.00,450.00",query="""
SELECT concat_ws(',',i.recipe_id,h.partner_recipe_id,h.price_delta,a.price_delta,r.price_delta,
p.discount_amount,b.balance_after) FROM order_item i
JOIN position_modification h USING(order_item_id)
JOIN position_modification a USING(order_item_id)
JOIN position_modification r USING(order_item_id)
JOIN applied_promocode p USING(order_id) JOIN bonus_transaction b USING(order_id)
WHERE h.change_type='HALF' AND a.change_type='ADD' AND r.change_type='REMOVE'""")
test("Состав партнёра","DELETE FROM ingredient_quantity WHERE recipe_id=-3","!версии 1",combo)
test("Вторая позиция без рецепта",order([base,dict(base,size_id=79)]),"!Нет действующего")
test("Пустой заказ",order([]),"!Нужны")
test("Предел ADD",order([dict(base,changes=[dict(add,quantity=3)])]),"3/3/1/470.00/500.00/1")
test("Лишняя порция",order([dict(base,changes=[dict(add,quantity=4)])]),"!порций")
test("Чужая матрица",order([dict(base,changes=[dict(change_id=-2)])]),"!Недопустимое")
test("HALF без рецепта",order([mix]),"!Нет рецепта партнёра","UPDATE recipe SET status='archived' WHERE recipe_id=-3")
test("Повтор HALF",order([dict(base,changes=[half,half])]),"!Повтор")
test("Не указана сторона",order([dict(base,changes=[half,add])]),"!половину")
test("Несовместимость",order([base],"'UNUSED20'",1),"!Промокод")
test("Фиксированная скидка",order([base],"'UNUSED20'"),"3/3/0/400.00/500.00/1")
test("Исчерпан лимит",order([base],"'DEDA10'"),"!Лимит","UPDATE promocode SET usage_limit_per_client=1;"+order([base],"'DEDA10'"))
test("Нехватка бонусов",order([base],bonus=501),"!бонусы")
test("Минимум рубль",order([base],bonus=419),"3/3/0/1.00/81.00/1")
test("Ниже рубля",order([base],bonus=420),"!сумма")
test("Истёкший код",order([base],"'DEDA10'"),"!Промокод","UPDATE promocode SET valid_to=localtimestamp")
test("Доставка",simple.replace("'takeaway',NULL,NULL","'delivery',-1,'Москва, ул. Тверская, 1'"),"3/3/0/420.00/500.00/1")

monitor = """SELECT concat_ws('/',(SELECT count(*) FROM courier_route),
 (SELECT string_agg(order_id||':'||sequence,',' ORDER BY sequence) FROM route_point),
 (SELECT count(*) FROM customer_order WHERE current_status='handed_to_courier'),
 (SELECT count(*) FROM status_event WHERE status='handed_to_courier'))"""
route = "CALL make_route(-2,ARRAY[72,71],ARRAY[localtimestamp+interval '10 min',localtimestamp+interval '20 min'],NULL)"
single = "CALL make_route(-2,ARRAY[71],ARRAY[localtimestamp+interval '20 min'],NULL)"
test("Одна точка",single,"1/71:1/1/1")
test("Две точки",route,"1/72:1,71:2/2/2")
test("Сохранение времени",route,"10,20",query="SELECT string_agg((extract(epoch FROM planned_arrival_at-localtimestamp)/60)::int::text,',' ORDER BY sequence) FROM route_point")
test("Повтор заказа",route.replace("72,71","72,72"),"!недоступен")
test("Не готов",route,"!недоступен","UPDATE customer_order SET current_status='accepted' WHERE order_id=71")
test("Адрес второй точки",route,"!Зона","UPDATE customer_order SET delivery_address='Вне' WHERE order_id=71")
test("Архивная зона",route,"!Зона","UPDATE delivery_area SET status='archived'")
test("Нарушение срока",route.replace("20 min","70 min"),"!срок")
test("Обратное время",route.replace("20 min","5 min"),"!срок")
test("Не курьер",route.replace("(-2","(-1"),"!Курьер")
test("Занят курьер",route,"!Курьер",single)
test("Чужой план",route,"!недоступен","""INSERT INTO courier_route(route_id,restaurant_id,courier_id,route_date,planned_start_at)
VALUES(79,-1,79,current_date,now());
INSERT INTO route_point(route_id,order_id,sequence,planned_arrival_at) VALUES(79,71,1,now())""")

test("Изменённый перечень адресов",single,"!Зона","UPDATE delivery_area SET boundary='Другой адрес' WHERE area_id=-1")
test("Разная длина списков",route.replace("72,71","71"),"!списки")
test("Неверная зона при приёме",simple.replace("'takeaway',NULL,NULL","'delivery',-2,'Москва, ул. Тверская, 1'"),"!Адрес")
test("Порог промокода",order([base],"'DEDA10'"),"!Промокод","UPDATE promocode SET min_order_amount=500")
test("Общий лимит",order([base],"'DEDA10'"),"!Лимит","UPDATE promocode SET usage_limit_total=1;"+order([base],"'DEDA10'"))
test("Потолок скидки",order([base],"'DEDA10'"),"410.00","UPDATE promocode SET max_discount_amount=10",
     "SELECT payable_amount FROM customer_order_price WHERE order_id NOT IN (71,72)")

def race(title,first,second,query,expected,error):
    before = scalar(query)
    with connect() as a, connect() as b, ThreadPoolExecutor(1) as pool:
        a.execute("BEGIN")
        a.execute(first)
        future = pool.submit(b.execute,second)
        for _ in range(200):
            if a.info.backend_pid in db.execute("SELECT pg_blocking_pids(%s)",(b.info.backend_pid,)).fetchone()[0]:
                break
            sleep(.01)
        else:
            a.execute("ROLLBACK")
            raise RuntimeError("no wait")
        a.execute("COMMIT")
        try:
            future.result()
        except psycopg.Error as e:
            result = e.diag.message_primary
            assert error in result
        else:
            raise RuntimeError("expected rejection")
    after = scalar(query)
    assert after == expected
    checks.append([title,"",f"-- T1 BEGIN\n{first};\n-- T2 (ожидание до COMMIT T1)\n{second}",query,before,
                   "!"+error+" / "+expected,"T1 COMMIT, T2 ждала, "+result,after])

extra = True
if review:
    stock = """SELECT concat_ws('/', b.remaining, count(w.writeoff_id), coalesce(sum(w.quantity),0),
                 b.remaining + coalesce(sum(w.quantity),0))
FROM ingredient_batch b LEFT JOIN ingredient_writeoff w USING(batch_id)
WHERE b.batch_id=71 GROUP BY b.remaining"""
    first = """INSERT INTO ingredient_writeoff(writeoff_id,restaurant_id,ingredient_id,batch_id,quantity,reason)
VALUES(7901,-1,-1,71,2,'manual')"""
    test("Конфликт ключа", first+" ON CONFLICT DO NOTHING RETURNING writeoff_id",
         "8.000/1/2.000/10.000", first, stock)
    test("Конфликт и новая строка", first+",(7902,-1,-1,71,3,'manual') ON CONFLICT DO NOTHING RETURNING writeoff_id",
         "5.000/2/5.000/10.000", first, stock)
    test("Отказ переноса обе партии", change+"batch_id=72,quantity=11","!доступно 10",one,
         """SELECT string_agg(b.batch_id||':'||b.remaining||':'||coalesce(w.quantity,0),',' ORDER BY b.batch_id)
            FROM ingredient_batch b LEFT JOIN ingredient_writeoff w USING(batch_id)
            WHERE b.batch_id IN (71,72)""")
    test("Повтор ADD сверх лимита",order([dict(base,changes=[add,add])]),"!position_modification_order_item",query=prices)
    test("Нет нормы E6 для топпинга",order([dict(base,changes=[add])]),"!ингредиент",
         "UPDATE permissible_change SET ingredient_id=-4 WHERE change_id=-1",prices)
    test("Норма только в архиве",order([dict(base,changes=[add])]),"!ингредиент",
         """UPDATE permissible_change SET ingredient_id=-4 WHERE change_id=-1;
            INSERT INTO ingredient_quantity(recipe_id,ingredient_id,quantity,unit,is_removable)
            VALUES(-1,-4,20,'g',true)""",prices)
    test("Вторая активная версия", "UPDATE recipe SET status='active' WHERE recipe_id=-1",
         "!recipe_one_active",query="SELECT count(*) FROM recipe WHERE pizza_id=-1 AND size_id=-1 AND status='active'")
    test("Истекла основная версия",combo,"!Нет действующего",
         "UPDATE recipe SET valid_to=current_date-1 WHERE recipe_id=-2",prices)
    test("Будущая версия партнёра",combo,"!Нет рецепта партнёра",
         "UPDATE recipe SET valid_from=current_date+1 WHERE recipe_id=-3",prices)
    test("Последний день обеих версий",combo,"3/4/3/1291.00/450.00/1",
         "UPDATE recipe SET valid_to=current_date WHERE recipe_id IN (-2,-3)",prices)
    test("Чужая сторона ADD",order([base,dict(base,changes=[half,dict(add,target_half='partner')])]),
         "!Недопустимое",query=prices)
    test("Истекло правило партнёра",combo,"!Недопустимое",
         "UPDATE permissible_change SET valid_to=current_date-1 WHERE change_id=-2",prices)

race("Два расхода",one,one,"SELECT remaining FROM ingredient_batch WHERE batch_id=71","3.000","доступно 3")
if not review:
    race("Два курьера",single,single.replace("(-2","(79"),monitor,"1/71:1/1/1","недоступен")
output = "review.json" if review else "results.json"
Path("labs/06-triggers",output).write_text(json.dumps(dict(setup=setup,checks=checks),ensure_ascii=False,indent=2),encoding="utf8")
print(len(checks),"PASS")
