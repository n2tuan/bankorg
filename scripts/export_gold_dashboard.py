"""Export the aggregates behind the Gold dashboard of tuannn.com (/projects/dashboard) to a JSON snapshot.

The dashboard is a static page: it reads this file, not Snowflake. The file holds the real column names and values of
PRD_GOLD.ACCOUNT.DAILY_ACCOUNT_BALANCE and PRD_GOLD.TRANSACTION.DAILY_TRANSACTION_SUMMARY, summed to what the page
shows (a day, a product group, a transaction type, a branch), so it stays small. Only reads: it runs `dbt show`.

Usage (needs dbt on the PATH and the dbt environment variables of the prod target, see dbt/.env.example):
  python3 scripts/export_gold_dashboard.py [--out PATH] [--days 90] [--branch-days 30]
The default PATH is ../tuannn.com/src/lib/gold-dashboard/gold-snapshot.json next to this repository.
Run it after the daily dbt build (and after any full refresh), then commit the file in the website repository.
"""
import argparse
import json
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
DBT_DIR = REPO / "dbt"
DEFAULT_OUT = REPO.parent / "tuannn.com" / "src" / "lib" / "gold-dashboard" / "gold-snapshot.json"

BALANCE = "{{ ref('daily_account_balance') }}"
TXN = "{{ ref('daily_transaction_summary') }}"

TABLES = {
    "DAILY_ACCOUNT_BALANCE": {
        "database": "PRD_GOLD", "schema": "ACCOUNT", "model": "daily_account_balance",
        "grain": "One row per day, branch and product group (balance_date, branch_code, product_group)",
        "dateColumn": "balance_date",
    },
    "DAILY_TRANSACTION_SUMMARY": {
        "database": "PRD_GOLD", "schema": "TRANSACTION", "model": "daily_transaction_summary",
        "grain": "One row per day, branch, product group and transaction type (transaction_date, branch_code, product_group, transaction_type)",
        "dateColumn": "transaction_date",
    },
}


def show(sql):
    """Run one query with `dbt show` and return its rows (a list of dicts with upper-case column names)."""
    p = subprocess.run(
        ["dbt", "show", "--target", "prod", "--output", "json", "--limit", "-1", "--inline", sql],
        cwd=DBT_DIR, capture_output=True, text=True,
    )
    lines = [ln for ln in p.stdout.splitlines() if ln.startswith("[")]
    if p.returncode != 0 or not lines:
        sys.exit(f"export_gold_dashboard: dbt show failed\n{p.stdout[-1500:]}\n{p.stderr[-500:]}")
    return json.loads(lines[-1])


def lower(rows):
    return [{k.lower(): v for k, v in r.items()} for r in rows]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default=str(DEFAULT_OUT))
    ap.add_argument("--days", type=int, default=90, help="days of daily history to keep (default 90)")
    ap.add_argument("--branch-days", type=int, default=30, help="days summed in the per-branch transaction table (default 30)")
    a = ap.parse_args()

    meta = {r["TABLE_NAME"]: r for r in show(
        "select table_name, row_count, convert_timezone('UTC', last_altered)::string last_altered "
        "from PRD_GOLD.INFORMATION_SCHEMA.TABLES where table_schema in ('ACCOUNT','TRANSACTION')")}
    tables = []
    for name, t in TABLES.items():
        rng = show(f"select count(*) n, min({t['dateColumn']})::string d0, max({t['dateColumn']})::string d1 from {{{{ ref('{t['model']}') }}}}")[0]
        lu = datetime.strptime(meta[name]["LAST_ALTERED"].replace(" Z", ""), "%Y-%m-%d %H:%M:%S.%f").replace(tzinfo=timezone.utc)
        tables.append({
            "name": name, "database": t["database"], "schema": t["schema"], "model": t["model"], "grain": t["grain"],
            "materialization": "table", "rowCount": int(meta[name]["ROW_COUNT"]), "countedRows": int(rng["N"]),
            "dateFrom": rng["D0"], "dateTo": rng["D1"], "lastUpdatedUtc": lu.isoformat().replace("+00:00", "Z"),
        })

    snapshot = {
        "generatedAt": datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
        "source": "Snowflake PRD_GOLD, exported with scripts/export_gold_dashboard.py in the bankorg repository",
        "historyDays": a.days,
        "branchDays": a.branch_days,
        "tables": tables,
        "balanceDaily": lower(show(
            f"select balance_date::string balance_date, product_group, sum(account_count) account_count, "
            f"sum(total_closing_balance) total_closing_balance, sum(total_inflow) total_inflow, sum(total_outflow) total_outflow "
            f"from {BALANCE} where balance_date > dateadd(day, -{a.days}, (select max(balance_date) from {BALANCE})) group by 1, 2 order by 1, 2")),
        "balanceByBranch": lower(show(
            f"select branch_code, branch_name, product_group, account_count, total_closing_balance, total_inflow, total_outflow "
            f"from {BALANCE} where balance_date = (select max(balance_date) from {BALANCE}) order by 1, 2")),
        "txnDaily": lower(show(
            f"select transaction_date::string transaction_date, product_group, transaction_type, sum(posted_count) posted_count, "
            f"sum(failed_count) failed_count, sum(posted_amount) posted_amount from {TXN} "
            f"where transaction_date > dateadd(day, -{a.days}, (select max(transaction_date) from {TXN})) group by 1, 2, 3 order by 1, 2, 3")),
        "txnByBranch": lower(show(
            f"select branch_code, any_value(branch_name) branch_name, product_group, transaction_type, sum(posted_count) posted_count, sum(failed_count) failed_count, "
            f"sum(posted_amount) posted_amount from {TXN} "
            f"where transaction_date > dateadd(day, -{a.branch_days}, (select max(transaction_date) from {TXN})) "
            f"group by branch_code, product_group, transaction_type order by branch_code, product_group, transaction_type")),
    }
    out = Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(snapshot, separators=(",", ":")) + "\n")
    print(f"{out}: {out.stat().st_size // 1024} KiB, "
          f"{len(snapshot['balanceDaily'])} balance days x groups, {len(snapshot['txnDaily'])} transaction rows, "
          f"{len(snapshot['balanceByBranch'])} branch rows, {len(snapshot['txnByBranch'])} branch transaction rows")


if __name__ == "__main__":
    main()
