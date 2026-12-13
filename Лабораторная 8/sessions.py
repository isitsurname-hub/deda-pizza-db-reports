"""Two workers and a separate observer. Run via scripts/check_labs.py 8."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from time import sleep
import json
import psycopg

setup = """CREATE SCHEMA experiment;
CREATE TABLE experiment.batch AS
SELECT batch_id, ingredient_id, 10::integer AS remaining
FROM deda_pizza.ingredient_batch WHERE batch_id IN (-1,-2);
CREATE TABLE experiment.expense(batch_id bigint, qty integer);"""
reset = """DELETE FROM experiment.expense;
UPDATE experiment.batch SET remaining=10;"""
state = """SELECT b.batch_id, b.remaining, coalesce(sum(e.qty),0) AS spent
FROM experiment.batch b LEFT JOIN experiment.expense e USING(batch_id)
GROUP BY b.batch_id,b.remaining ORDER BY b.batch_id DESC;"""
read = """CREATE TEMP TABLE request ON COMMIT DROP AS
SELECT batch_id,remaining FROM experiment.batch
WHERE batch_id=-1 AND remaining>=7"""
write = """UPDATE experiment.batch b SET remaining=r.remaining-7
FROM request r WHERE b.batch_id=r.batch_id RETURNING b.remaining;"""
journal = """INSERT INTO experiment.expense SELECT batch_id,7 FROM request;"""
atomic = """WITH changed AS (
    UPDATE experiment.batch SET remaining=remaining-7
    WHERE batch_id=-1 AND remaining>=7 RETURNING batch_id
)
INSERT INTO experiment.expense SELECT batch_id,7 FROM changed RETURNING qty;"""
lock1 = "SELECT remaining FROM experiment.batch WHERE batch_id=-1 FOR UPDATE;"
lock2 = lock1.replace("-1","-2")
spend = """UPDATE experiment.batch SET remaining=remaining-1
WHERE batch_id IN (-1,-2) AND remaining>=1;"""
both = "INSERT INTO experiment.expense VALUES(-1,1),(-2,1);"
db.execute(setup)
cases = []

def execute(c, statement):
    try:
        cur = c.execute(statement)
        return str(cur.fetchall()) if cur.description else cur.statusmessage
    except psycopg.errors.DeadlockDetected as e:
        return e.sqlstate+" "+str(e)

def step(c, statement):
    value = execute(c,statement)
    trace.append([1 if c is a else 2,statement,value])
    return value

def pending(c, other, statement):
    future = pool.submit(execute,c,statement)
    for _ in range(300):
        blockers = db.execute("SELECT pg_blocking_pids(%s)",(c.info.backend_pid,)).fetchone()[0]
        if other.info.backend_pid in blockers:
            trace.append([2,statement,"ожидание T1, pg_blocking_pids = "+str(blockers)])
            return future
        sleep(.01)
    raise RuntimeError("wait not confirmed")

def resume(future):
    value = future.result(timeout=5)
    trace.append([2,"-- завершение ожидавшей команды",value])
    return value

with connect() as a, connect() as b, ThreadPoolExecutor(1) as pool:
    assert a.info.backend_pid != b.info.backend_pid
    for case in ["Последовательно","Гонка","FOR UPDATE","Атомарный UPDATE","Deadlock","Общий порядок"]:
        db.execute(reset)
        trace = []
        start = db.execute(state).fetchall()
        assert start == [(-1,10,0),(-2,10,0)]
        begin = "BEGIN ISOLATION LEVEL READ COMMITTED;"
        step(a,begin)
        if case == "Последовательно":
            for c in (a,b):
                if c is b:
                    step(c,begin)
                step(c,read+";")
                step(c,write)
                step(c,journal)
                step(c,"COMMIT;")
        else:
            step(b,begin)
            if case == "Гонка":
                for c in (a,b):
                    step(c,read+";")
                    assert step(c,"SELECT remaining FROM request;") == "[(10,)]"
                for c in (a,b):
                    step(c,write)
                    step(c,journal)
                    step(c,"COMMIT;")
            elif case == "FOR UPDATE":
                stmt = read+" FOR UPDATE;"
                step(a,stmt)
                f = pending(b,a,stmt)
                step(a,write)
                step(a,journal)
                step(a,"COMMIT;")
                resume(f)
                assert step(b,write) == "[]"
                step(b,journal)
                step(b,"COMMIT;")
            elif case == "Атомарный UPDATE":
                assert step(a,atomic) == "[(7,)]"
                f = pending(b,a,atomic)
                step(a,"COMMIT;")
                assert resume(f) == "[]"
                step(b,"COMMIT;")
            elif case == "Deadlock":
                step(a,lock1)
                step(b,lock2)
                f = pending(b,a,lock1)
                first = step(a,lock2)
                second = resume(f)
                assert sum(x.startswith("40P01") for x in (first,second)) == 1
                victim, winner = (a,b) if first.startswith("40P01") else (b,a)
                step(victim,"ROLLBACK;")
                step(winner,spend)
                step(winner,both)
                step(winner,"COMMIT;")
            else:
                step(a,lock1)
                f = pending(b,a,lock1)
                for c in (a,b):
                    if c is b:
                        assert resume(f) == "[(9,)]"
                    step(c,lock2)
                    step(c,spend)
                    step(c,both)
                    assert step(c,"COMMIT;") == "COMMIT"
        end = db.execute(state).fetchall()
        expected = [(-1,3,14 if case=="Гонка" else 7),(-2,10,0)]
        if case in ("Deadlock","Общий порядок"):
            qty = 1 if case=="Deadlock" else 2
            expected = [(-1,10-qty,qty),(-2,10-qty,qty)]
        assert end == expected, (case,end,trace)
        cases.append(dict(name=case,trace=trace,before=start,after=end))
        print(case,end)
    Path(__file__).with_name("results.json").write_text(json.dumps(dict(setup=setup,reset=reset,
        state=state,pids=[a.info.backend_pid,b.info.backend_pid],cases=cases),ensure_ascii=False,indent=2),encoding="utf8")
