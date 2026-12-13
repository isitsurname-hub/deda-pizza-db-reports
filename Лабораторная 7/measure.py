"""Run via scripts/check_labs.py 7."""
from pathlib import Path
import re
import json

root = Path(__file__).parent
files = sorted(Path("db/queries").glob("0*.sql"))
assert len(files) == 5
def plan(query):
    return "\n".join(row[0] for row in db.execute("EXPLAIN (ANALYZE, BUFFERS) "+query))

def measure(query, name):
    plan(query)
    plans = [plan(query) for _ in range(3)]
    times = [float(re.search(r"Execution Time: ([\d.]+)",p)[1]) for p in plans]
    median = sorted(times)[1]
    (root/(name+".txt")).write_text(plans[times.index(median)]+"\n",encoding="utf8")
    print(name,times,flush=True)
    return times

tables = "restaurant pizza size ingredient recipe ingredient_quantity ingredient_batch client customer_order order_item position_modification ingredient_writeoff status_event courier_route route_point employee delivery_area promocode applied_promocode bonus_transaction permissible_change"
counts = {t:db.execute("select count(*) from "+t).fetchone()[0] for t in tables.split()}
db.execute("VACUUM ANALYZE")
results = {}
original = {}
for i,file in enumerate(files,1):
    query = sql(file)
    results[i] = dict(before=measure(query,f"{i}-before"))
    original[i] = db.execute(query).fetchall()

db.execute(sql(root/"indexes.sql"))
db.execute("ANALYZE;")
for i,file in enumerate(files,1):
    variant = root/f"{i}-after.sql"
    query = sql(variant if variant.exists() else file)
    results[i]["after"] = measure(query,f"{i}-after")
    rows = db.execute(query).fetchall()
    assert rows == original[i], i
    results[i]["equal_rows"] = len(rows)

example = "SELECT * FROM deda_pizza.status_event;"

ex = plan(example)
assert "Seq Scan on status_event" in ex
(root/"unused.txt").write_text(example+"\n"+ex,encoding="utf8")
(root/"results.json").write_text(json.dumps(dict(date=str(db.execute("select current_date").fetchone()[0]),
    counts=counts,results=results),indent=2),encoding="utf8")
