"""Tests of scripts/snowflake_deploy.py. No Snowflake needed: a fake connector records what would run.

Run: python3 -m unittest discover -s scripts/tests -v
"""
import os
import sys

import unittest
import unittest.mock
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import snowflake_deploy as D  # noqa: E402

KEYWORDS = ("CREATE", "ALTER", "USE", "GRANT", "DROP", "SELECT", "SHOW", "DESC", "LS", "TRUNCATE", "MERGE",
            "EXECUTE", "CALL", "INSERT", "COMMENT", "SET", "REVOKE", "LIST", "UPDATE")

class FakePrompter:
    def __init__(self, interactive, answers=(), yes=()):
        self.interactive = interactive
        self.answers = list(answers)
        self.yes = list(yes)
        self.said, self.asked, self.secret_flags = [], [], []

    def say(self, text=""):
        self.said.append(text)

    def yes_no(self, question):
        self.asked.append(question)
        return self.yes.pop(0) if self.yes else False

    def ask(self, question, secret):
        self.asked.append(question)
        self.secret_flags.append(secret)
        return self.answers.pop(0)

class FakeError(Exception):
    def __init__(self, msg, errno):
        super().__init__(msg)
        self.errno = errno

class FakeCursor:
    def __init__(self, fail=None):
        self.sql, self.fail, self.counter = [], fail or {}, 0

    def execute(self, sql):
        self.sql.append(sql)
        for needle, err in self.fail.items():
            if needle in sql:
                raise err

    def fetchone(self):
        self.counter += 0
        return (0,)

    def fetchall(self):
        return []

class FakeConn:
    def __init__(self, cursor):
        self._cursor, self.closed = cursor, False

    def cursor(self):
        return self._cursor

    def close(self):
        self.closed = True

def values_env():
    return {
        "SNOWFLAKE_ACCOUNT": "myorg-acct", "SNOWFLAKE_ADMIN_USER": "admin",
        "SNOWFLAKE_ADMIN_PRIVATE_KEY_PATH": __file__, "SNOWFLAKE_ADMIN_PRIVATE_KEY_PASSPHRASE": "pass-phrase",
        "DBT_USER_PUBLIC_KEY": "MIIBkey", "GITHUB_TOKEN": "ghp_secrettoken",
        "R2_ACCOUNT_ID": "acct123", "R2_ACCESS_KEY_ID": "r2keyid", "R2_SECRET_ACCESS_KEY": "r2secret",
    }

class SplitTests(unittest.TestCase):
    def test_semicolons_inside_strings_dollar_blocks_and_comments(self):
        sql = """-- header with a ; and a quote's
        USE ROLE SYSADMIN;
        SELECT 'a;b', 'it''s', "x;y";   -- trailing; comment
        /* block ; comment */
        CREATE PROCEDURE p() RETURNS NUMBER LANGUAGE SQL AS $$ BEGIN SELECT 1; RETURN 1; END; $$;
        SELECT 1"""
        got = D.split_statements(sql)
        self.assertEqual(len(got), 4)
        self.assertIn("'a;b'", got[1])
        self.assertIn("CREATE PROCEDURE", got[2])              # the comments before it stay with it
        self.assertIn("RETURN 1; END;", got[2])
        self.assertEqual(got[-1], "SELECT 1")

    def test_comment_only_input_has_no_statements(self):
        self.assertEqual(D.split_statements("-- only a comment;\n/* and ; this */\n"), [])

    def test_every_real_file_splits_into_real_statements(self):
        files = sorted(D.SQL_DIR.glob("[0-9][0-9]_*.sql")) + sorted(D.WEB_DIR.glob("[0-9][0-9]_*.sql"))
        self.assertGreaterEqual(len(files), 15)
        for f in files:
            stmts = D.split_statements(f.read_text())
            self.assertTrue(stmts, f"{f.name} has no statement")
            for s in stmts:
                code = "\n".join(ln for ln in s.splitlines() if not ln.strip().startswith(("--", "//")))
                first = code.strip().split()[0].upper()
                self.assertIn(first, KEYWORDS, f"{f.name}: odd statement start {first!r}")

class PlanTests(unittest.TestCase):
    def test_deploy_runs_numbered_files_in_order_and_never_the_destructive_ones(self):
        steps = D.deploy_steps(False, set())
        numbers = [s.number for s in steps]
        self.assertEqual(numbers, sorted(numbers))
        self.assertTrue(all(n < 90 for n in numbers))
        self.assertNotIn("web_monitor", " ".join(s.label for s in steps))

    def test_web_group_is_opt_in_and_skip_works(self):
        self.assertTrue(any("web_monitor" in s.label for s in D.deploy_steps(True, set())))
        self.assertFalse(any(s.number == 0 and "web" not in s.label for s in D.deploy_steps(False, {"00"})))

    def test_placeholders_of_the_real_files(self):
        by = {s.label: s.placeholders for s in D.deploy_steps(True, set())}
        self.assertEqual(by["00_create_github_integration.sql"], ["GITHUB_TOKEN"])
        self.assertEqual(by["02_create_role_and_user.sql"], ["DBT_USER_PUBLIC_KEY"])
        self.assertEqual(by["14_create_r2_stage.sql"], ["R2_ACCESS_KEY_ID", "R2_ACCOUNT_ID", "R2_SECRET_ACCESS_KEY"])
        self.assertEqual(by["web_monitor/03_create_web_role_and_user.sql"], ["WEB_USER_PUBLIC_KEY"])

    def test_substitute_escapes_quotes(self):
        self.assertEqual(D.substitute("x = '{{ GITHUB_TOKEN }}'", {"GITHUB_TOKEN": "a'b\\c"}), "x = 'a''b\\\\c'")

    def test_reset_and_drop_files_tolerate_missing_objects_and_keep_the_storage_integration(self):
        reset, drop = D.Step(D.RESET_FILE), D.Step(D.DROP_FILE)
        self.assertTrue(reset.tolerate_missing and drop.tolerate_missing)
        self.assertNotIn("DROP STORAGE INTEGRATION", drop.text.upper())
        self.assertNotIn("LOAD_JOB_CONFIG", reset.text.replace("(OPS.LOAD_JOB_CONFIG stays)", ""))

class InputPhaseTests(unittest.TestCase):
    def run_main(self, argv, env, prompter, cursor=None):
        cursor = cursor or FakeCursor()
        calls = {"connect": 0, "values": None, "asked_before_connect": None}

        def connector(values):
            calls["connect"] += 1
            calls["values"] = dict(values)
            calls["asked_before_connect"] = len(prompter.asked)
            return FakeConn(cursor)

        rc = D.main(argv, env=env, prompter=prompter, connector=connector, check_libraries=lambda: [])
        return rc, calls, cursor

    def test_dry_run_connects_to_nothing_and_asks_nothing(self):
        p = FakePrompter(True)
        rc, calls, cur = self.run_main(["--deploy", "--dry-run"], {}, p)
        self.assertEqual(rc, 0)
        self.assertEqual(calls["connect"], 0)
        self.assertEqual(p.asked, [])
        self.assertIn("Dry run", "\n".join(p.said))

    def test_no_terminal_and_values_missing_stops_with_exit_2_listing_all_of_them(self):
        p = FakePrompter(False)
        rc, calls, cur = self.run_main(["--deploy"], {"SNOWFLAKE_ACCOUNT": "x"}, p)
        self.assertEqual(rc, 2)
        self.assertEqual(calls["connect"], 0)
        text = "\n".join(p.said)
        for name in ("SNOWFLAKE_ADMIN_USER", "SNOWFLAKE_ADMIN_PRIVATE_KEY_PATH",
                     "SNOWFLAKE_ADMIN_PRIVATE_KEY_PASSPHRASE", "DBT_USER_PUBLIC_KEY", "GITHUB_TOKEN",
                     "R2_ACCOUNT_ID", "R2_ACCESS_KEY_ID", "R2_SECRET_ACCESS_KEY"):
            self.assertIn(name, text)

    def test_no_terminal_with_everything_set_runs_without_asking(self):
        p = FakePrompter(False)
        rc, calls, cur = self.run_main(["--deploy"], values_env(), p)
        self.assertEqual(rc, 0)
        self.assertEqual(p.asked, [])
        self.assertEqual(calls["connect"], 1)

    def test_all_questions_come_first_numbered_and_secrets_are_hidden(self):
        env = {"SNOWFLAKE_ACCOUNT": "myorg-acct"}                       # one preset, eight to ask
        # questions follow the order of the files: 00 (GITHUB_TOKEN), 02 (DBT_USER_PUBLIC_KEY), 14 (R2_*, A-Z)
        answers = ["admin", __file__, "pass-phrase", "ghp_secrettoken", "MIIBkey", "r2keyid", "acct123", "r2secret"]
        p = FakePrompter(True, answers=answers, yes=[False])
        rc, calls, cur = self.run_main(["--deploy"], env, p)
        self.assertEqual(rc, 0)
        self.assertIn("Need 8 values (1 kept from the environment).", p.said)
        asked = [q for q in p.asked if q.startswith("[")]
        self.assertEqual([q.split("]")[0] for q in asked], [f"[{i}/8" for i in range(1, 9)])
        self.assertEqual(p.secret_flags, [False, False, True, True, False, True, False, True])
        self.assertEqual(calls["asked_before_connect"], len(p.asked))    # nothing is asked after the run starts
        self.assertEqual(len(p.asked), 9)                                # 1 y/N + 8 questions, no more

    def test_preset_value_can_be_re_entered_with_y(self):
        env = values_env()
        p = FakePrompter(True, answers=["other-account"], yes=[True] + [False] * 8)
        rc, calls, cur = self.run_main(["--deploy"], env, p)
        self.assertEqual(rc, 0)
        self.assertIn("Need 1 values (8 kept from the environment).", p.said)
        self.assertEqual(calls["values"]["SNOWFLAKE_ACCOUNT"], "other-account")
        self.assertEqual(calls["values"]["GITHUB_TOKEN"], "ghp_secrettoken")

    def test_secret_values_are_never_printed(self):
        p = FakePrompter(False)
        self.run_main(["--deploy"], values_env(), p)
        out = "\n".join(p.said)
        self.assertNotIn("pass-phrase", out)
        self.assertNotIn("ghp_secrettoken", out)
        self.assertIn("****", out)

    def test_wrong_confirmation_stops_before_connecting(self):
        p = FakePrompter(False)
        env = dict(values_env(), CONFIRM_ACCOUNT="not-the-account")
        rc, calls, cur = self.run_main(["--reset-data", "--deploy"], env, p)
        self.assertEqual(rc, 1)
        self.assertEqual(calls["connect"], 0)

    def test_reset_without_confirmation_and_no_terminal_exits_2(self):
        rc, calls, cur = self.run_main(["--reset-data"], values_env(), FakePrompter(False))
        self.assertEqual(rc, 2)
        self.assertEqual(calls["connect"], 0)

    def test_confirm_flag_matches_account_and_runs_reset_before_deploy(self):
        p = FakePrompter(False)
        rc, calls, cur = self.run_main(["--reset-data", "--deploy", "--confirm", "MyOrg-Acct"], values_env(), p)
        self.assertEqual(rc, 0)
        sql = "\n".join(cur.sql)
        self.assertLess(sql.index("TRUNCATE TABLE IF EXISTS PRD_RAW.CORE_BANKING.BRANCHES"),
                        sql.index("CREATE DATABASE IF NOT EXISTS PRD_RAW"))

class RunTests(unittest.TestCase):
    def run_main(self, argv, env, cursor):
        p = FakePrompter(False)
        rc = D.main(argv, env=env, prompter=p, connector=lambda v: FakeConn(cursor), check_libraries=lambda: [])
        return rc, "\n".join(p.said)

    def test_placeholders_are_replaced_before_running_and_none_is_left(self):
        cur = FakeCursor()
        rc, out = self.run_main(["--deploy"], values_env(), cur)
        self.assertEqual(rc, 0)
        sql = "\n".join(cur.sql)
        self.assertIn("ghp_secrettoken", sql)
        self.assertIn("MIIBkey", sql)
        self.assertNotIn("{{", sql)

    def test_public_key_file_or_pem_is_reduced_to_the_body(self):
        pem = "-----BEGIN PUBLIC KEY-----\nAAA\nBBB\n-----END PUBLIC KEY-----"
        self.assertEqual(D.normalize_public_key(pem), "AAABBB")

    def test_public_key_given_as_a_path_with_tilde_is_read_from_the_file(self):
        import tempfile
        with tempfile.TemporaryDirectory() as home:
            pub = Path(home) / "k.pub"
            pub.write_text("-----BEGIN PUBLIC KEY-----\nCCC\nDDD\n-----END PUBLIC KEY-----\n")
            with unittest.mock.patch.dict(os.environ, {"HOME": home}):
                self.assertEqual(D.normalize_public_key("~/k.pub"), "CCCDDD")

    def test_error_stops_the_run_and_the_message_hides_secrets(self):
        cur = FakeCursor(fail={"CREATE DATABASE IF NOT EXISTS PRD_RAW": FakeError("boom ghp_secrettoken", 1234)})
        rc, out = self.run_main(["--deploy"], values_env(), cur)
        self.assertEqual(rc, 1)
        self.assertIn("FAILED", out)
        self.assertNotIn("ghp_secrettoken", out)
        self.assertNotIn("CREATE TABLE IF NOT EXISTS CUSTOMERS", "\n".join(cur.sql))   # nothing ran after the failure

    def test_reset_skips_objects_that_are_not_there_but_a_deploy_does_not(self):
        missing = FakeError("does not exist", 2003)
        cur = FakeCursor(fail={"TRUNCATE TABLE IF EXISTS PRD_RAW.CORE_BANKING.BRANCHES": missing})
        rc, out = self.run_main(["--reset-data", "--confirm", "myorg-acct"], values_env(), cur)
        self.assertEqual(rc, 0)
        self.assertIn("skipped (object not there)", out)
        cur2 = FakeCursor(fail={"CREATE DATABASE IF NOT EXISTS PRD_RAW": missing})
        rc2, _ = self.run_main(["--deploy"], values_env(), cur2)
        self.assertEqual(rc2, 1)

    def test_load_initial_calls_the_four_jobs_after_the_deploy(self):
        cur = FakeCursor()
        rc, out = self.run_main(["--deploy", "--load-initial", "2026-10-01"], values_env(), cur)
        self.assertEqual(rc, 0)
        calls = [s for s in cur.sql if s.startswith("CALL PRD_RAW.OPS.LOAD_DATASET")]
        self.assertEqual(len(calls), 4)
        self.assertIn("'2026-10-01'::DATE", calls[0])
        self.assertGreater(cur.sql.index(calls[0]), max(i for i, s in enumerate(cur.sql) if s.startswith("CREATE")))

    def test_selftest_passes_when_the_state_is_stable_and_fails_when_it_moves(self):
        rc, out = self.run_main(["--deploy", "--selftest"], values_env(), FakeCursor())
        self.assertEqual(rc, 0)
        self.assertIn("selftest OK", out)

        class Growing(FakeCursor):
            def fetchone(self):
                self.counter += 1
                return (self.counter,)

        rc2, out2 = self.run_main(["--deploy", "--selftest"], values_env(), Growing())
        self.assertEqual(rc2, 1)
        self.assertIn("selftest FAILED", out2)

class LibraryCheckTests(unittest.TestCase):
    def test_missing_library_stops_before_any_question_or_connection(self):
        p = FakePrompter(True, answers=["never asked"])
        rc = D.main(["--deploy"], env={}, prompter=p,
                    connector=lambda v: self.fail("must not connect"),
                    check_libraries=lambda: ["snowflake-connector-python"])
        self.assertEqual(rc, 2)
        self.assertEqual(p.asked, [])
        self.assertIn("pip install -r requirements.txt", "\n".join(p.said))

    def test_real_check_names_what_is_missing(self):
        with unittest.mock.patch.dict(sys.modules, {"snowflake.connector": None}):
            self.assertIn("snowflake-connector-python", D.missing_libraries())


if __name__ == "__main__":
    unittest.main()
