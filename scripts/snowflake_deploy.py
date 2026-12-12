"""Deploy, reset or drop the Snowflake side of bankorg by running the numbered SQL files in snowflake/.

Every file is idempotent, so --deploy can run any number of times: no error, no duplicated rows.
Run it on your own machine (it needs a user that can use ACCOUNTADMIN, SECURITYADMIN and SYSADMIN).

Usage:
  python3 scripts/snowflake_deploy.py --deploy                       run snowflake/NN_*.sql (NN below 90) in order
  python3 scripts/snowflake_deploy.py --deploy --with web            ... and snowflake/web_monitor/*.sql
  python3 scripts/snowflake_deploy.py --deploy --skip 00             leave one file out (here the GitHub integration)
  python3 scripts/snowflake_deploy.py --deploy --selftest            deploy twice, fail if anything differs
  python3 scripts/snowflake_deploy.py --reset-data --deploy --load-initial 2026-12-01 --confirm <account>
  python3 scripts/snowflake_deploy.py --drop-all [--deploy] --confirm <account>
  python3 scripts/snowflake_deploy.py --deploy --dry-run             print the plan and the values needed, connect to nothing

Values (all asked ONCE, before anything runs; a value already in the environment is kept unless you say y):
  SNOWFLAKE_ACCOUNT, SNOWFLAKE_ADMIN_USER, SNOWFLAKE_ADMIN_PRIVATE_KEY_PATH, SNOWFLAKE_ADMIN_PRIVATE_KEY_PASSPHRASE
  plus one per {{ PLACEHOLDER }} found in the files that will run (DBT_USER_PUBLIC_KEY, GITHUB_TOKEN,
  R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, WEB_USER_PUBLIC_KEY) and, for --reset-data / --drop-all, the account name typed as a confirmation.
Answers stay in memory: never written to a file, never printed (secrets show as ****).
Without a terminal nothing can be asked: the run needs every value in the environment, or it stops with exit code 2
and the list of what is missing, before it connects.

Order of a run: --reset-data / --drop-all, then --deploy, then --load-initial.
Exit codes: 0 done, 1 a step failed or the confirmation was wrong, 2 bad arguments or missing values.
"""
import argparse
import getpass
import os
import re
import sys
from datetime import date
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
SQL_DIR = REPO / "snowflake"
WEB_DIR = SQL_DIR / "web_monitor"
DESTRUCTIVE_FROM = 90                   # files numbered 90 and up are never part of a plain deploy
RESET_FILE = SQL_DIR / "90_reset_data.sql"
DROP_FILE = SQL_DIR / "99_drop_all.sql"
PLACEHOLDER = re.compile(r"\{\{\s*([A-Z][A-Z0-9_]*)\s*\}\}")
MISSING_OBJECT_ERRNOS = (2003, 2043)    # object does not exist or not authorized
LOAD_JOBS = ("LOAD_BRANCHES", "LOAD_CUSTOMERS", "LOAD_ACCOUNTS", "LOAD_TRANSACTIONS")
PROJECT_DATABASES = ("PRD_RAW", "PRD_STAGING", "PRD_SILVER", "PRD_GOLD", "PRD_GOVERNANCE", "PRD_PLATFORM")


class Var:
    def __init__(self, name, desc, secret=False, kind="text", reenter=True):
        self.name, self.desc, self.secret, self.kind, self.reenter = name, desc, secret, kind, reenter


CONNECTION = [
    Var("SNOWFLAKE_ACCOUNT", "Snowflake account identifier, e.g. myorg-myaccount"),
    Var("SNOWFLAKE_ADMIN_USER", "admin user name (can use ACCOUNTADMIN, SECURITYADMIN, SYSADMIN)"),
    Var("SNOWFLAKE_ADMIN_PRIVATE_KEY_PATH", "path of the admin private key (.p8)", kind="file"),
    Var("SNOWFLAKE_ADMIN_PRIVATE_KEY_PASSPHRASE", "passphrase of that key (hidden)", secret=True),
]
PLACEHOLDERS = {
    "DBT_USER_PUBLIC_KEY": Var("DBT_USER_PUBLIC_KEY", "public key of DBT_USER: the body of bankorg_dbt.pub, or the path of that file", kind="pubkey"),
    "GITHUB_TOKEN": Var("GITHUB_TOKEN", "GitHub token for the Git integration (hidden)", secret=True),
    "R2_ACCOUNT_ID": Var("R2_ACCOUNT_ID", "Cloudflare account id (the part before .r2.cloudflarestorage.com)"),
    "R2_ACCESS_KEY_ID": Var("R2_ACCESS_KEY_ID", "Access Key ID of the R2 API token (hidden)", secret=True),
    "R2_SECRET_ACCESS_KEY": Var("R2_SECRET_ACCESS_KEY", "Secret Access Key of the R2 API token (hidden)", secret=True),
    "WEB_USER_PUBLIC_KEY": Var("WEB_USER_PUBLIC_KEY", "public key of WEB_USER: the body of the web .pub, or the path of that file", kind="pubkey"),
}
CONFIRM = Var("CONFIRM_ACCOUNT", "type the Snowflake account name to confirm the deletion", reenter=False)


# ---- SQL files -----------------------------------------------------------------------------------------------

def split_statements(sql):
    """Split a SQL script on ';' outside strings, $$ blocks and comments. Comment-only chunks are dropped."""
    out, buf, has_code = [], [], False
    i, n = 0, len(sql)
    while i < n:
        c, two = sql[i], sql[i:i + 2]
        if two in ("--", "//"):
            j = sql.find("\n", i)
            j = n if j == -1 else j
            buf.append(sql[i:j])
            i = j
        elif two == "/*":
            j = sql.find("*/", i + 2)
            j = n if j == -1 else j + 2
            buf.append(sql[i:j])
            i = j
        elif two == "$$":
            j = sql.find("$$", i + 2)
            if j == -1:
                raise ValueError("unterminated $$ block")
            buf.append(sql[i:j + 2])
            has_code, i = True, j + 2
        elif c in ("'", '"'):
            j = i + 1
            while j < n:
                if c == "'" and sql[j] == "\\":
                    j += 2
                    continue
                if sql[j] == c:
                    if sql[j + 1:j + 2] == c:
                        j += 2
                        continue
                    break
                j += 1
            if j >= n:
                raise ValueError(f"unterminated {c} quote")
            buf.append(sql[i:j + 1])
            has_code, i = True, j + 1
        elif c == ";":
            if has_code:
                out.append("".join(buf).strip())
            buf, has_code = [], False
            i += 1
        else:
            buf.append(c)
            has_code = has_code or not c.isspace()
            i += 1
    if has_code:
        out.append("".join(buf).strip())
    return out


class Step:
    def __init__(self, path):
        self.path = Path(path)
        self.number = int(self.path.name[:2])
        self.text = self.path.read_text()
        self.statements = split_statements(self.text)
        self.placeholders = sorted(set(PLACEHOLDER.findall(self.text)))
        self.tolerate_missing = "-- @tolerate-missing" in self.text

    @property
    def label(self):
        rel = self.path.relative_to(SQL_DIR)
        return str(rel)


def deploy_steps(with_web, skip):
    files = sorted(p for p in SQL_DIR.glob("[0-9][0-9]_*.sql") if int(p.name[:2]) < DESTRUCTIVE_FROM)
    if with_web:
        files += sorted(WEB_DIR.glob("[0-9][0-9]_*.sql"))
    return [Step(p) for p in files if p.name[:2] not in skip]


def substitute(sql, values):
    def repl(m):
        v = values[m.group(1)]
        return v.replace("\\", "\\\\").replace("'", "''")
    return PLACEHOLDER.sub(repl, sql)


# ---- values ----------------------------------------------------------------------------------------------------

def normalize_public_key(value):
    """The key body on one line: accepts the body itself or the path of the .pub file."""
    path = os.path.expanduser(value.strip())
    if os.path.isfile(path):
        value = Path(path).read_text()
    lines = [ln.strip() for ln in value.splitlines() if ln.strip() and not ln.strip().startswith("-----")]
    return "".join(lines).replace(" ", "")


class Prompter:
    """Everything that talks to the person at the terminal; replaced in the tests."""
    interactive = sys.stdin.isatty()

    def say(self, text=""):
        print(text, flush=True)

    def yes_no(self, question):
        return input(question).strip().lower() in ("y", "yes")

    def ask(self, question, secret):
        return (getpass.getpass if secret else input)(question).strip()


def needed_vars(steps, destructive):
    names, seen = [], set()
    for s in steps:
        for p in s.placeholders:
            if p not in seen:
                seen.add(p)
                names.append(p)
    unknown = [p for p in names if p not in PLACEHOLDERS]
    if unknown:
        print(f"error: unknown placeholder(s) in the SQL files: {', '.join(unknown)}", file=sys.stderr)
        raise SystemExit(2)
    needed = list(CONNECTION) + [PLACEHOLDERS[p] for p in names]
    if destructive:
        needed.append(CONFIRM)
    return needed


def valid(var, value):
    if not value:
        return "an empty answer is not accepted"
    if var.kind == "file" and not os.path.isfile(os.path.expanduser(value)):
        return f"no such file: {value}"
    if var.kind == "pubkey" and not normalize_public_key(value):
        return "no key found in that value"
    return None


def collect(needed, env, prompter):
    """Gather every value in one pass, before anything runs. Returns {name: value}, or None if values are missing."""
    present = {v.name: env[v.name] for v in needed if env.get(v.name)}
    missing = [v for v in needed if v.name not in present]
    if not prompter.interactive:
        if missing:
            prompter.say("Missing values (no terminal to ask them; set them in the environment):")
            for v in missing:
                prompter.say(f"  {v.name}: {v.desc}")
            return None
        return present
    values, reenter = {}, set()
    for v in needed:
        if v.name in present:
            if not v.reenter:
                values[v.name] = present[v.name]
                continue
            shown = "hidden" if v.secret else present[v.name]
            if prompter.yes_no(f"{v.name} is already set ({shown}). Re-enter it? [y/N] "):
                reenter.add(v.name)
            else:
                values[v.name] = present[v.name]
    to_ask = [v for v in needed if v.name in reenter or v.name in {m.name for m in missing}]
    prompter.say(f"Need {len(to_ask)} values ({len(values)} kept from the environment).")
    for i, v in enumerate(to_ask, 1):
        while True:
            answer = prompter.ask(f"[{i}/{len(to_ask)}] {v.name} - {v.desc}: ", v.secret)
            problem = valid(v, answer)
            if v is CONFIRM or problem is None:
                break
            prompter.say(f"  {problem}")
        values[v.name] = answer
    return values


# ---- connection ------------------------------------------------------------------------------------------------

def connect(values):
    import snowflake.connector
    from cryptography.hazmat.primitives import serialization

    with open(os.path.expanduser(values["SNOWFLAKE_ADMIN_PRIVATE_KEY_PATH"]), "rb") as f:
        key = serialization.load_pem_private_key(
            f.read(), password=values["SNOWFLAKE_ADMIN_PRIVATE_KEY_PASSPHRASE"].encode())
    der = key.private_bytes(encoding=serialization.Encoding.DER, format=serialization.PrivateFormat.PKCS8,
                            encryption_algorithm=serialization.NoEncryption())
    return snowflake.connector.connect(
        account=values["SNOWFLAKE_ACCOUNT"], user=values["SNOWFLAKE_ADMIN_USER"], private_key=der,
        session_parameters={"QUERY_TAG": "bankorg_snowflake_deploy"})


class Failed(Exception):
    pass


class Runner:
    def __init__(self, cursor, values, say):
        self.cur, self.values, self.say = cursor, values, say
        self.secrets = [values[k] for k in ("SNOWFLAKE_ADMIN_PRIVATE_KEY_PASSPHRASE", "GITHUB_TOKEN",
                                                   "R2_ACCESS_KEY_ID", "R2_SECRET_ACCESS_KEY") if k in values]

    def mask(self, text):
        for s in self.secrets:
            text = text.replace(s, "****")
        return text

    def run_step(self, step):
        done = skipped = 0
        for n, stmt in enumerate(step.statements, 1):
            sql = substitute(stmt, self.values)
            try:
                self.cur.execute(sql)
                done += 1
            except Exception as e:                       # the connector raises its own error classes
                errno = getattr(e, "errno", None)
                if step.tolerate_missing and errno in MISSING_OBJECT_ERRNOS:
                    skipped += 1
                    continue
                first = self.mask(stmt).strip().splitlines()[0][:120]
                raise Failed(f"{step.label}, statement {n}/{len(step.statements)} ({first}): {self.mask(str(e))}")
        note = f", {skipped} skipped (object not there)" if skipped else ""
        self.say(f"  ok  {step.label}  ({done} statements{note})")

    def load_initial(self, day):
        self.cur.execute("USE ROLE SYSADMIN")
        self.cur.execute("USE WAREHOUSE LOAD_WH")
        for job in LOAD_JOBS:
            try:
                self.cur.execute(f"CALL PRD_RAW.OPS.LOAD_DATASET('{job}', '{day}'::DATE)")
                self.say(f"  ok  {job} {day}: {self.cur.fetchone()[0]}")
            except Exception as e:
                raise Failed(f"{job} {day}: {self.mask(str(e))}")

    def state(self):
        """What a second deploy must leave unchanged: row counts of the data and ops tables, object counts."""
        s = {}
        for t in ("CORE_BANKING.CUSTOMERS", "CORE_BANKING.ACCOUNTS", "CORE_BANKING.TRANSACTIONS",
                  "CORE_BANKING.BRANCHES", "OPS.LOAD_LOG", "OPS.MONITOR_LOG", "OPS.LOAD_JOB_CONFIG"):
            s[t] = self.count(f"SELECT COUNT(*) FROM PRD_RAW.{t}")
        for db in PROJECT_DATABASES:
            for view in ("SCHEMATA", "TABLES", "PROCEDURES", "STAGES", "FILE_FORMATS"):
                s[f"{db}.{view}"] = self.count(f"SELECT COUNT(*) FROM {db}.INFORMATION_SCHEMA.{view}")
        try:
            self.cur.execute("SHOW TASKS IN DATABASE PRD_RAW")
            rows = self.cur.fetchall()
            s["tasks"] = len(rows)
        except Exception:
            s["tasks"] = "missing"
        return s

    def count(self, sql):
        try:
            self.cur.execute(sql)
            return self.cur.fetchone()[0]
        except Exception:
            return "missing"


# ---- main --------------------------------------------------------------------------------------------------------

def parse(argv):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--deploy", action="store_true", help="run the numbered SQL files (below 90) in order")
    ap.add_argument("--with", dest="with_", choices=["web"], help="also run the optional group of scripts")
    ap.add_argument("--skip", nargs="+", default=[], metavar="NN", help="file numbers to leave out, e.g. 00")
    ap.add_argument("--reset-data", action="store_true", help="truncate RAW and the logs, drop the dbt schemas")
    ap.add_argument("--drop-all", action="store_true", help="drop every object of the project")
    ap.add_argument("--load-initial", metavar="YYYY-MM-DD", help="load the 4 datasets of that date into RAW")
    ap.add_argument("--confirm", metavar="ACCOUNT", help="account name, for --reset-data / --drop-all")
    ap.add_argument("--selftest", action="store_true", help="deploy twice and fail if anything differs")
    ap.add_argument("--dry-run", action="store_true", help="print the plan and the values needed; connect to nothing")
    a = ap.parse_args(argv)
    if not (a.deploy or a.reset_data or a.drop_all or a.load_initial):
        ap.error("give at least one of --deploy, --reset-data, --drop-all, --load-initial")
    if a.reset_data and a.drop_all:
        ap.error("--reset-data and --drop-all exclude each other")
    if a.selftest and not a.deploy:
        ap.error("--selftest needs --deploy")
    if a.load_initial:
        try:
            date.fromisoformat(a.load_initial)
        except ValueError:
            ap.error("--load-initial needs a date like 2026-12-01")
    return a


def build_plan(a):
    """[(title, [Step])] in run order."""
    plan = []
    if a.reset_data:
        plan.append(("reset data (DESTRUCTIVE)", [Step(RESET_FILE)]))
    if a.drop_all:
        plan.append(("drop all (DESTRUCTIVE)", [Step(DROP_FILE)]))
    if a.deploy:
        plan.append(("deploy", deploy_steps(a.with_ == "web", set(a.skip))))
    return plan


def print_plan(a, plan, values, say):
    say("Plan:")
    for title, steps in plan:
        say(f"  {title}")
        for s in steps:
            say(f"    {s.label}  ({len(s.statements)} statements)")
    if a.load_initial:
        say(f"  load initial: {', '.join(LOAD_JOBS)} for {a.load_initial}")
    if a.selftest:
        say("  selftest: the deploy runs twice and the two states are compared")
    if a.reset_data and not a.deploy:
        say("  note: without --deploy the dropped dbt schemas are not created again")
    if values:
        say(f"  account {values.get('SNOWFLAKE_ACCOUNT', '?')}, admin user {values.get('SNOWFLAKE_ADMIN_USER', '?')}, key {values.get('SNOWFLAKE_ADMIN_PRIVATE_KEY_PATH', '?')}")
        hidden = [n for n in ("SNOWFLAKE_ADMIN_PRIVATE_KEY_PASSPHRASE", "GITHUB_TOKEN") if n in values]
        if hidden:
            say("  secrets: " + ", ".join(f"{n}=****" for n in hidden))


def missing_libraries():
    """Python packages the connection needs; checked before any value is asked."""
    missing = []
    for mod, pkg in (("snowflake.connector", "snowflake-connector-python"), ("cryptography", "cryptography")):
        try:
            __import__(mod)
        except ImportError:
            missing.append(pkg)
    return missing


def main(argv=None, env=None, prompter=None, connector=connect, check_libraries=missing_libraries):
    a = parse(argv if argv is not None else sys.argv[1:])
    env = dict(os.environ if env is None else env)
    prompter = prompter or Prompter()
    say = prompter.say
    if a.confirm:
        env["CONFIRM_ACCOUNT"] = a.confirm
    plan = build_plan(a)
    all_steps = [s for _, steps in plan for s in steps]
    destructive = a.reset_data or a.drop_all
    needed = needed_vars(all_steps, destructive)

    if a.dry_run:
        print_plan(a, plan, None, say)
        say("Values needed:")
        for v in needed:
            say(f"  {v.name}: {'set in the environment' if env.get(v.name) else 'would be asked'}")
        say("Dry run: nothing was connected or changed.")
        return 0

    missing = check_libraries()
    if missing:
        say(f"Missing Python packages: {', '.join(missing)}.")
        say("Install them first, in the environment you run this with:")
        say("  pip install -r requirements.txt   (from the repository root, inside .venv)")
        return 2

    values = collect(needed, env, prompter)       # the one and only input phase
    if values is None:
        return 2
    if destructive and values["CONFIRM_ACCOUNT"].strip().lower() != values["SNOWFLAKE_ACCOUNT"].strip().lower():
        say("The confirmation does not match the account name. Nothing was changed.")
        return 1
    for name, var in PLACEHOLDERS.items():
        if name in values and var.kind == "pubkey":
            values[name] = normalize_public_key(values[name])
    print_plan(a, plan, values, say)

    conn = connector(values)
    try:
        runner = Runner(conn.cursor(), values, say)
        try:
            for title, steps in plan:
                say(f"{title}:")
                for s in steps:
                    runner.run_step(s)
            if a.selftest:
                first = runner.state()
                say("selftest: deploying a second time")
                for s in plan[-1][1]:
                    runner.run_step(s)
                second = runner.state()
                diff = {k: (first[k], second[k]) for k in first if first[k] != second[k]}
                if diff:
                    for k, (x, y) in diff.items():
                        say(f"  DIFFERENT {k}: {x} -> {y}")
                    say("selftest FAILED: a second deploy changed the state.")
                    return 1
                say(f"selftest OK: {len(first)} counts identical after the second deploy.")
            if a.load_initial:
                say("load initial:")
                runner.load_initial(a.load_initial)
        except Failed as e:
            say(f"FAILED: {e}")
            return 1
    finally:
        conn.close()
    say("Done.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
