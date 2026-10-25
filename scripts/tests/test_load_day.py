"""Tests of scripts/load_day.py: the four calls, the argument checks and the failure exit. No Snowflake needed.

Run: python3 -m unittest discover -s scripts/tests -v
"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import load_day as LD  # noqa: E402

ENV = {"SNOWFLAKE_ACCOUNT": "a", "SNOWFLAKE_USER": "u", "SNOWFLAKE_ROLE": "DBT_ROLE",
       "SNOWFLAKE_WAREHOUSE": "DBT_WH", "SNOWFLAKE_PRIVATE_KEY_PATH": "/k.p8",
       "SNOWFLAKE_PRIVATE_KEY_PASSPHRASE": "x"}


class Cursor:
    def __init__(self, fail_on=None):
        self.sql, self.fail_on = [], fail_on

    def execute(self, sql):
        self.sql.append(sql)
        if self.fail_on and self.fail_on in sql:
            raise RuntimeError("procedure raised")

    def fetchone(self):
        return ("OK: loaded",)


class Conn:
    def __init__(self, cur):
        self.cur, self.closed = cur, False

    def cursor(self):
        return self.cur

    def close(self):
        self.closed = True


class LoadDayTests(unittest.TestCase):
    def run_main(self, argv, env=ENV, fail_on=None):
        cur = Cursor(fail_on)
        rc = LD.main(argv, env=env, connector=lambda e: Conn(cur))
        return rc, cur

    def test_calls_the_four_procedures_in_order_for_the_date(self):
        rc, cur = self.run_main(["2026-10-21"])
        self.assertEqual(rc, 0)
        self.assertEqual(cur.sql, [f"CALL PRD_RAW.OPS.LOAD_DATASET('{j}', '2026-10-21'::DATE)" for j in LD.JOBS])

    def test_bad_date_and_missing_arguments_exit_2_without_connecting(self):
        rc, cur = self.run_main(["21/10/2026"])
        self.assertEqual(rc, 2)
        self.assertEqual(cur.sql, [])
        self.assertEqual(self.run_main([])[0], 2)

    def test_missing_environment_exits_2(self):
        env = dict(ENV)
        del env["SNOWFLAKE_PRIVATE_KEY_PASSPHRASE"]
        rc, cur = self.run_main(["2026-10-21"], env=env)
        self.assertEqual(rc, 2)
        self.assertEqual(cur.sql, [])

    def test_a_failing_procedure_stops_the_run_with_exit_1(self):
        rc, cur = self.run_main(["2026-10-21"], fail_on="LOAD_ACCOUNTS")
        self.assertEqual(rc, 1)
        self.assertEqual(len(cur.sql), 3)                  # branches, customers, accounts; transactions never ran


if __name__ == "__main__":
    unittest.main()
