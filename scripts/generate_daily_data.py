"""Generate ONE day of synthetic core-banking feeds: branches, customers, accounts, transactions.

Stateful and deterministic: day D evolves the state saved for the latest earlier day
(bootstrapped from data/initial/core_banking/*_original_*.csv on the first run), so
re-running the same date gives the same files (idempotent) and a rerun after a
backfill of earlier days stays consistent.

Output (mirrors the GCS layout in snowflake/14_create_gcs_integration.sql):
  <out>/core_banking/<dataset>/snapshot_date=YYYY-MM-DD/<dataset>_YYYYMMDD.csv
  <out>/core_banking/<dataset>/snapshot_date=YYYY-MM-DD/_SUCCESS.json  (per-dataset readiness marker)
Upload the CSV first and its _SUCCESS.json last; each dataset can be uploaded and loaded on its own.
branches/customers/accounts = full snapshot of the day; transactions = CDC delta (I/U/D events).
A transfer posts both sides (DIRECTION DR and CR, same LEG_NO). A posted outgoing transfer sometimes has a
second leg (LEG_NO 2, a transfer fee, usually on the sending account, sometimes on another account of the same
customer); only its DR side exists. The initial files only have LEG_NO 1.

Usage:
  python3 scripts/generate_daily_data.py --date 2026-10-19
  python3 scripts/generate_daily_data.py --date 2026-10-18 --out data/generated --seed 7
"""
import argparse
import csv
import glob
import hashlib
import json
import random
import shutil
import sys
from datetime import date, datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import generate_initial_data as g  # reuse value generators and column headers

REPO = Path(__file__).resolve().parents[1]
INITIAL = REPO / "data" / "initial" / "core_banking"
HEADERS = {"branches": None, "customers": g.CUST_H, "accounts": g.ACC_H, "transactions": g.TXN_H}
DATASETS = list(HEADERS)
STATE_KEYS = {"branches": "BRANCH_CODE", "customers": "CUSTOMER_ID", "accounts": "ACCOUNT_ID",
              "transactions": "TRANSACTION_ID"}


def read(path):
    with open(path, newline="") as f:
        return list(csv.reader(f))


def write(path, header, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(header)
        w.writerows(rows)


def load_state(state_dir, day):
    """Latest saved state strictly before `day`, else the bootstrap sample files."""
    prev = sorted(p for p in state_dir.glob("dt=*") if p.name[3:] < day.isoformat())
    # State written before a column change (e.g. LEG_NO/DIRECTION) cannot be evolved: start from the initial files
    while prev and read(prev[-1] / "transactions.csv")[0] != g.TXN_H:
        print(f"ignoring {prev[-1].name}: transactions header is outdated", file=sys.stderr)
        prev.pop()
    if prev:
        d, src = prev[-1], lambda n: prev[-1] / f"{n}.csv"
    else:
        d = None
        src = lambda n: Path(glob.glob(str(INITIAL / n / f"{n}_original_*.csv"))[0])
    st = {}
    for n in DATASETS:
        rows = read(src(n))
        st[n] = (rows[0], rows[1:])
    return st, (d.name[3:] if d else None)


def evolve_branches(rows, day):
    # reference data: almost never changes; ~1% chance one active satellite closes
    if g.rnd.random() < 0.01:
        cand = [r for r in rows if r[7] == "ACTIVE" and r[6] == "SATELLITE"]
        if cand:
            r = g.rnd.choice(cand)
            r[7], r[9] = "CLOSED", day.isoformat()
    return rows


def evolve_customers(rows, branches, day):
    active_br = [b for b in branches if b[7] == "ACTIVE"]
    by_id = {r[0]: r for r in rows}
    # new customers (continue the id sequence)
    nxt = max(int(r[0][3:]) for r in rows)
    new = []
    g.N_CUSTOMERS = g.rnd.randint(2, 6)  # customers() builds ids 1..N, re-id below
    hdr_br = [dict(zip(["BRANCH_CODE", "BRANCH_NAME", "REGION", "CITY", "PROVINCE", "ADDRESS_LINE",
                        "BRANCH_TYPE", "BRANCH_STATUS", "OPEN_DATE", "CLOSE_DATE"], b)) for b in active_br]
    for r in g.customers(hdr_br):
        nxt += 1
        r[0] = f"CUS{nxt:06d}"
        r[14] = day.isoformat()
        r[11] = g.rnd.choices(["RETAIL", "PREMIUM", "SME"], [75, 18, 7])[0]
        r[13], r[12] = "ACTIVE", "PENDING"
        new.append(r)
    # attribute changes on existing customers (these drive SCD2 history downstream)
    for r in g.rnd.sample(rows, max(1, len(rows) // 60)):
        kind = g.rnd.choice(["address", "phone", "segment", "kyc", "status"])
        if r[13] == "CLOSED":
            continue
        if kind == "address":
            r[7] = f"{g.rnd.randint(1, 300)} {g.rnd.choice(g.STREETS)}"
        elif kind == "phone":
            r[6] = "09" + "".join(str(g.rnd.randint(0, 9)) for _ in range(8))
        elif kind == "segment":
            r[11] = g.rnd.choice(["RETAIL", "PREMIUM", "SME", "PRIVATE"])
        elif kind == "kyc":
            r[12] = "VERIFIED" if r[12] != "VERIFIED" else "EXPIRED"
        else:
            r[13] = g.rnd.choice(["ACTIVE", "DORMANT"])
    return rows + new


def evolve_accounts(rows, customers, day):
    cust_br = {c[0]: c[10] for c in customers}
    existing_ids = {r[1] for r in rows}
    nxt = max(int(r[0][3:]) for r in rows)
    codes = sorted(set(cust_br.values()))
    for c in customers:
        if c[0] in existing_ids:
            continue
        # brand-new customer: open a checking account today (+ sometimes a savings)
        for t in ["CHECKING"] + (["SAVINGS"] if g.rnd.random() < 0.4 else []):
            nxt += 1
            rows.append([f"ACC{nxt:07d}", c[0], str(g.rnd.randint(10**9, 10**10 - 1)), t, "ACTIVE", "VND",
                         str(g.rnd.randint(1, 50) * 1_000_000), "",
                         "0.0450" if t == "SAVINGS" else "", c[10], day.isoformat(), ""])
    # existing customer opens an extra account
    for c in g.rnd.sample(customers, 2):
        if c[13] == "ACTIVE" and c[0] in existing_ids:
            nxt += 1
            rows.append([f"ACC{nxt:07d}", c[0], str(g.rnd.randint(10**9, 10**10 - 1)),
                         g.rnd.choice(["SAVINGS", "CREDIT_CARD"]), "ACTIVE", "VND",
                         "0", "50000000", "", c[10], day.isoformat(), ""])
    # status changes
    for r in g.rnd.sample(rows, max(1, len(rows) // 80)):
        if r[4] == "CLOSED":
            continue
        r[4] = g.rnd.choice(["ACTIVE", "DORMANT", "FROZEN", "CLOSED"])
        if r[4] == "CLOSED":
            r[11], r[6] = day.isoformat(), "0"
    return rows


def apply_balance(accounts, txns_today):
    """Move CURRENT_BALANCE with today's POSTED events (a CR side adds, a DR side subtracts)."""
    by_id = {a[0]: a for a in accounts}
    for t in txns_today:
        if t[9] != "POSTED" or t[12] == "D":
            continue
        a = by_id.get(t[3])
        if not a or a[4] == "CLOSED":
            continue
        amt = float(t[5]) * (1 if t[2] == "CR" else -1)
        bal = float(a[6]) + amt
        a[6] = f"{bal:.2f}" if a[5] == "USD" else str(int(bal))


def txn_events(state_txns, accounts, day):
    """Today's CDC events: U for older PENDING, new I events, a few reversals / one delete.

    A leg is (transaction_id, leg_no); its sides (DR and CR) always change together.
    """
    seq = max((int(r[14]) for r in state_txns), default=0)
    ts0 = datetime.combine(day, datetime.min.time())
    out = []

    def stamp(lo=0, hi=86399):
        return (ts0 + timedelta(seconds=g.rnd.randint(lo, hi))).strftime("%Y-%m-%d %H:%M:%S")

    def change(sides, status, change_type, ts):
        for r in sides:
            n = list(r)
            if status:
                n[9] = status
            n[12], n[13] = change_type, ts
            out.append(n)

    # current state per leg = last event of each side
    cur = {}
    for r in state_txns:
        cur.setdefault((r[0], r[1]), {})[r[2]] = r
    legs = [list(sides.values()) for sides in cur.values()]
    pending = [sides for sides in legs if sides[0][9] == "PENDING" and sides[0][12] != "D"]
    for sides in pending:
        change(sides, "POSTED" if g.rnd.random() > 0.03 else "FAILED", "U", stamp(3600))
    posted = [sides for sides in legs if sides[0][9] == "POSTED" and sides[0][12] != "D"
              and any(r[4] in ("WITHDRAWAL", "TRANSFER_OUT") for r in sides)]
    for sides in g.rnd.sample(posted, min(2, len(posted))):
        change(sides, "REVERSED", "U", stamp(3600))
    failed = [sides for sides in legs if sides[0][9] == "FAILED" and sides[0][12] != "D"]
    if failed and g.rnd.random() < 0.3:
        change(g.rnd.choice(failed), None, "D", stamp(3600))
    # new transactions on live accounts
    live = [a for a in accounts if a[4] == "ACTIVE"]
    by_number = {a[2]: a for a in accounts}
    tid = max(int(r[0][3:]) for r in state_txns)
    # Fee legs use their own random stream, so the rest of the day's data is the same with or without them
    fee_rnd = random.Random(f"fee-leg:{day}")
    by_cust = {}                       # customer -> its ACTIVE VND checking/savings accounts, which can pay a fee
    for a in live:
        if a[3] in ("CHECKING", "SAVINGS") and a[5] == "VND":
            by_cust.setdefault(a[1], []).append(a)
    for _ in range(g.rnd.randint(120, 220)):
        a = g.rnd.choice(live)
        t = g.rnd.choices(*zip(*g.TXN_BY_TYPE[a[3]]))[0]
        ts = stamp()
        tid += 1
        cp = g.rnd.choice(accounts)[2] if t in ("TRANSFER_IN", "TRANSFER_OUT") else ""
        status = g.rnd.choice(["PENDING", "POSTED", "POSTED"])
        channel = g.rnd.choice(g.CHANNELS[t])
        amt = g.amount(t, a[5])
        desc = g.rnd.choice(g.DESC[t])
        out.append([f"TXN{tid:09d}", 1, g.direction(t), a[0], t, amt, a[5], ts, channel,
                    status, cp, desc, "I", ts, 0])
        # A transfer to another active account in the same currency also posts the other side:
        # same LEG_NO, opposite DIRECTION
        other = by_number.get(cp)
        if other and other[0] != a[0] and other[4] == "ACTIVE" and other[5] == a[5]:
            pt = g.PAIR_TYPE[t]
            out.append([f"TXN{tid:09d}", 1, g.direction(pt), other[0], pt, amt, a[5], ts, channel,
                        status, a[2], desc, "I", ts, 0])
        # A posted outgoing transfer sometimes also charges a transfer fee: leg 2 of the same transaction.
        # Usually the fee comes off the sending account; 20% of the time it comes off another VND account
        # of the same customer. Only the DR side exists: the bank's fee income account is not modelled.
        if t == "TRANSFER_OUT" and status == "POSTED" and fee_rnd.random() < 0.5:
            others = [x for x in by_cust.get(a[1], []) if x[0] != a[0]]
            payer = fee_rnd.choice(others) if others and fee_rnd.random() < 0.2 else a
            v = fee_rnd.randint(5, 55)
            fee = f"{v / 25:.2f}" if payer[5] == "USD" else str(v * 1000)
            out.append([f"TXN{tid:09d}", 2, "DR", payer[0], "FEE", fee, payer[5], ts, channel, "POSTED", "",
                        "Transfer fee", "I", ts, 0])
    out.sort(key=lambda r: (r[13], r[0], r[1], r[2]))
    for r in out:
        seq += 1
        r[14] = str(seq)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--date", required=True, help="business date, YYYY-MM-DD")
    ap.add_argument("--out", default=str(REPO / "data" / "generated"), help="output root")
    ap.add_argument("--state", help="state dir (default: <out>/_state)")
    ap.add_argument("--seed", type=int, default=20261018)
    a = ap.parse_args()

    day = date.fromisoformat(a.date)
    out = Path(a.out)
    state_dir = Path(a.state) if a.state else out / "_state"
    # per-day seed -> same date always yields the same data
    g.rnd.seed(int(hashlib.sha256(f"{a.seed}:{day}".encode()).hexdigest(), 16) % 2**32)

    st, based_on = load_state(state_dir, day)
    bh, br = st["branches"]
    ch, cu = st["customers"]
    ah, ac = st["accounts"]
    th, tx = st["transactions"]

    br = evolve_branches(br, day)
    cu = evolve_customers(cu, br, day)
    ac = evolve_accounts(ac, cu, day)
    events = txn_events(tx, ac, day)
    apply_balance(ac, events)

    ymd = day.strftime("%Y%m%d")
    files = {}
    for name, header, rows in [("branches", bh, br), ("customers", ch, cu),
                               ("accounts", ah, ac), ("transactions", th, events)]:
        p = out / "core_banking" / name / f"snapshot_date={day}" / f"{name}_{ymd}.csv"
        write(p, header, rows)
        files[name] = {"path": str(p.relative_to(out)), "rows": len(rows)}
        # readiness marker for this dataset, next to its CSV (upload it last)
        (p.parent / "_SUCCESS.json").write_text(json.dumps(
            {"dataset": name, "snapshot_date": str(day), "based_on": based_on,
             "file": p.name, "rows": len(rows)}, indent=2) + "\n")

    # carry state forward: transactions state = history + today's events
    sd = state_dir / f"dt={day}"
    if sd.exists():
        shutil.rmtree(sd)
    for name, header, rows in [("branches", bh, br), ("customers", ch, cu), ("accounts", ah, ac),
                               ("transactions", th, tx + events)]:
        write(sd / f"{name}.csv", header, rows)

    print(f"snapshot_date={day} (based on {based_on or 'initial files'})")
    for n, f in files.items():
        print(f"  {n:<13}{f['rows']:>6} rows  {f['path']}")


if __name__ == "__main__":
    main()
