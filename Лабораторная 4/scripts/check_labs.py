"""Run from repository root with .venv/Scripts/python scripts/check_labs.py 6 7 8."""
import os
import secrets
import socket
import subprocess
import sys
import tempfile
from pathlib import Path
import runpy
import psycopg

bin_dir = Path(os.getenv("PGBIN", "C:/Program Files/PostgreSQL/19/bin"))
os.environ.update(PGHOST="127.0.0.1", PGUSER="lab", PGDATABASE="postgres",
                  PGPASSWORD=secrets.token_hex(24), PGCLIENTENCODING="UTF8")
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    os.environ["PGPORT"] = str(sock.getsockname()[1])

def run(name, *args, **kwargs):
    subprocess.run([bin_dir / name, *args], check=True, stdout=subprocess.DEVNULL, **kwargs)

def connect():
    return psycopg.connect(host="127.0.0.1", port=os.environ["PGPORT"], user="lab",
        dbname=os.environ["PGDATABASE"], autocommit=True,
        options="-c search_path=deda_pizza,pg_catalog -c statement_timeout=60000")

def sql(file):
    return Path(file).read_text(encoding="utf-8-sig")

with tempfile.TemporaryDirectory(prefix="pizza79_") as tmp:
    data = Path(tmp) / "data"
    password = Path(tmp)/"init"
    password.write_text(os.environ["PGPASSWORD"], encoding="ascii")
    run("initdb", "-D", data, "-U", "lab", "-A", "scram-sha-256", "--pwfile="+str(password),
        "--locale=C", "-E", "UTF8")
    password.unlink()
    run("pg_ctl", "-D", data, "-l", Path(tmp)/"server.txt", "-o",
        "-h 127.0.0.1 -p "+os.environ["PGPORT"], "-w", "start")
    try:
        with connect() as db:
            print(db.execute("show server_version").fetchone())
            if Path(db.execute("show data_directory").fetchone()[0]) != data:
                raise RuntimeError()
            run("psql","-P","pager=off","-X","-v","ON_ERROR_STOP=1","-1","-f","db/install.sql")
            evidence = ["PostgreSQL "+db.execute("show server_version").fetchone()[0]]
            if "7" in sys.argv:
                root = Path("labs/07-query-optimization")
                with db.transaction(force_rollback=True):
                    db.execute(sql("tests/sql/lab05-fixture.sql"))
                    queries = sorted(Path("db/queries").glob("0*.sql"))
                    expected = [db.execute(sql(f)).fetchall() for f in queries]
                    db.execute(sql(root/"indexes.sql"))
                    for i,f in enumerate(queries,1):
                        variant = root/f"{i}-after.sql"
                        rows = db.execute(sql(variant if variant.exists() else f)).fetchall()
                        assert rows == expected[i-1]
                        evidence.append(f"lab05-fixture.sql Q{i} equal rows {len(rows)} PASS")
            if "review6" in sys.argv:
                db.execute(sql("db/schema/006-operations.sql"))
                runpy.run_path("tests/check06.py", init_globals=dict(db=db,connect=connect,review=True))
            if "6" in sys.argv:
                run("psql","-P","pager=off","-X","-v","ON_ERROR_STOP=1","-f","tests/sql/lab05-examples.sql")
                evidence.append("lab05-examples.sql PASS")
                db.execute(sql("db/schema/006-operations.sql"))
                runpy.run_path("tests/check06.py", init_globals=dict(db=db,connect=connect,sql=sql))
            if "7" in sys.argv or "8" in sys.argv:
                db.execute("create database analytics79")
                os.environ["PGDATABASE"] = "analytics79"
                run("psql","-P","pager=off","-X","-v","ON_ERROR_STOP=1","-1","-f","db/install.sql")
        if sys.argv[1:] == ["review6"]:
            sys.exit(0)
        with connect() as db:
            if "7" in sys.argv:
                from generate_test_data import build_rows, load_dataset
                with db.transaction():
                    load_dataset(db, *build_rows(3000, 79))
                run("psql","-P","pager=off","-X","-v","ON_ERROR_STOP=1","-f","tests/sql/lab04-boundaries.sql")
                evidence.append("lab04-boundaries.sql PASS")
            db.execute(sql("db/schema/006-operations.sql"))
            for n, file in [("7","labs/07-query-optimization/measure.py"),
                            ("8","labs/08-concurrency/sessions.py")]:
                if n in sys.argv:
                    runpy.run_path(file, init_globals=dict(db=db,connect=connect,sql=sql))
            if all(n in sys.argv for n in ("6","7","8")):
                db.execute(sql("tests/sql/lab04-smoke.sql"))
                evidence.append("lab04-smoke.sql after 006-operations.sql, indexes.sql and sessions.py PASS")
                Path("tests/integration.txt").write_text("\n".join(evidence)+"\n",encoding="utf8")
    finally:
        run("pg_ctl","-D",data,"-m","fast","-w","stop")
