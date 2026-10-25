"""Load one snapshot date into RAW by calling the four load procedures (for the backfill workflow).

Unlike snowflake_deploy.py this never asks anything: it runs in GitHub Actions, where every value comes from
the environment. The connection uses DBT_ROLE (the key of DBT_USER), which needs the temporary grants in
snowflake/backfill/01_grant_dbt_load.sql.

Usage:
  python3 scripts/load_day.py 2026-10-21

Environment: SNOWFLAKE_ACCOUNT, SNOWFLAKE_USER, SNOWFLAKE_ROLE, SNOWFLAKE_WAREHOUSE,
SNOWFLAKE_PRIVATE_KEY_PATH, SNOWFLAKE_PRIVATE_KEY_PASSPHRASE.
Exit code 0 = all four datasets loaded, 1 = a procedure raised an error, 2 = bad arguments or missing environment.
"""
import os
import sys
from datetime import date

JOBS = ("LOAD_BRANCHES", "LOAD_CUSTOMERS", "LOAD_ACCOUNTS", "LOAD_TRANSACTIONS")
REQUIRED = ("SNOWFLAKE_ACCOUNT", "SNOWFLAKE_USER", "SNOWFLAKE_ROLE", "SNOWFLAKE_WAREHOUSE",
            "SNOWFLAKE_PRIVATE_KEY_PATH", "SNOWFLAKE_PRIVATE_KEY_PASSPHRASE")


def connect(env):
    import snowflake.connector
    from cryptography.hazmat.primitives import serialization

    with open(env["SNOWFLAKE_PRIVATE_KEY_PATH"], "rb") as f:
        key = serialization.load_pem_private_key(f.read(), password=env["SNOWFLAKE_PRIVATE_KEY_PASSPHRASE"].encode())
    der = key.private_bytes(encoding=serialization.Encoding.DER, format=serialization.PrivateFormat.PKCS8,
                            encryption_algorithm=serialization.NoEncryption())
    return snowflake.connector.connect(
        account=env["SNOWFLAKE_ACCOUNT"], user=env["SNOWFLAKE_USER"], private_key=der,
        role=env["SNOWFLAKE_ROLE"], warehouse=env["SNOWFLAKE_WAREHOUSE"],
        session_parameters={"QUERY_TAG": "bankorg_load_day"})


def main(argv, env=None, connector=connect):
    env = dict(os.environ if env is None else env)
    if len(argv) != 1:
        print("usage: python3 scripts/load_day.py YYYY-MM-DD", file=sys.stderr)
        return 2
    try:
        day = date.fromisoformat(argv[0])
    except ValueError:
        print(f"not a date: {argv[0]}", file=sys.stderr)
        return 2
    missing = [n for n in REQUIRED if not env.get(n)]
    if missing:
        print("missing environment variables: " + ", ".join(missing), file=sys.stderr)
        return 2

    conn = connector(env)
    try:
        cur = conn.cursor()
        for job in JOBS:
            # job names are constants and the date is a validated date: nothing from outside goes into the SQL
            cur.execute(f"CALL PRD_RAW.OPS.LOAD_DATASET('{job}', '{day.isoformat()}'::DATE)")
            print(f"{job} {day}: {cur.fetchone()[0]}", flush=True)
    except Exception as e:
        print(f"FAILED {day}: {e}", file=sys.stderr)
        return 1
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
