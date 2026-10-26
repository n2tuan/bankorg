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

The data is double-entry, VND only (ADR 0004, scripts/ledger.py): every leg posts a DR and a CR side, the bank's
internal accounts (CASH, INTEREST_EXPENSE, FEE_INCOME) are the other side of deposits, withdrawals, interest and
fees. A new account starts with an OPENING_BALANCE posting; an account that closes ends with a posting that
empties it. A posted outgoing transfer sometimes has a second leg (LEG_NO 2, a transfer fee, usually on the
sending account, sometimes on another account of the same customer). CURRENT_BALANCE of every account is
recomputed from the POSTED postings, so a reversal or a delete gives the money back. A posting that would take a
deposit account below 0 or overpay a loan becomes FAILED. scripts/check_feed.py verifies all of this.

Usage:
  python3 scripts/generate_daily_data.py --date 2026-10-19
  python3 scripts/generate_daily_data.py --date 2026-10-02 --out data/generated --seed 7
"""
import argparse
import csv
import glob
import hashlib
import json
import random
import shutil
import sys
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import generate_initial_data as g  # reuse value generators and column headers
import ledger as L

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


def state_is_current(d):
    """A state from before a layout change (header, internal accounts) cannot be evolved."""
    if read(d / "transactions.csv")[0] != g.TXN_H:
        return False
    return any(r[1] == "" for r in read(d / "accounts.csv")[1:])


def load_state(state_dir, day):
    """Latest saved state strictly before `day`, else the bootstrap sample files."""
    prev = sorted(p for p in state_dir.glob("dt=*") if p.name[3:] < day.isoformat())
    while prev and not state_is_current(prev[-1]):
        print(f"ignoring {prev[-1].name}: state layout is outdated", file=sys.stderr)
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


def evolve_accounts(rows, customers, day, balance, busy):
    """Open accounts for new customers, sometimes an extra one, change some statuses.

    Returns (rows, openings, closing):
      openings {account_id: amount}  accounts opened today; txn_events posts their OPENING_BALANCE
      closing  {account_id: balance} accounts closed today; txn_events posts the posting that empties them
    An account with a PENDING leg (`busy`) is not closed today. CURRENT_BALANCE is set by main() at the end.
    """
    cust_br = {c[0]: c[10] for c in customers}
    existing_ids = {r[1] for r in rows}
    nxt = max(int(r[0][3:]) for r in rows)
    openings, closing, opened_today = {}, {}, set()
    for c in customers:
        if c[0] in existing_ids:
            continue
        # brand-new customer: open a checking account today (+ sometimes a savings)
        for t in ["CHECKING"] + (["SAVINGS"] if g.rnd.random() < 0.4 else []):
            nxt += 1
            acc_id = f"ACC{nxt:07d}"
            rows.append([acc_id, c[0], str(g.rnd.randint(10**9, 10**10 - 1)), t, "ACTIVE", "VND",
                         "0", "", "0.0450" if t == "SAVINGS" else "", c[10], day.isoformat(), ""])
            openings[acc_id] = g.rnd.randint(1, 50) * 1_000_000
            opened_today.add(acc_id)
    # existing customer opens an extra savings account
    for c in g.rnd.sample(customers, 2):
        if c[13] == "ACTIVE" and c[0] in existing_ids:
            nxt += 1
            acc_id = f"ACC{nxt:07d}"
            rows.append([acc_id, c[0], str(g.rnd.randint(10**9, 10**10 - 1)), "SAVINGS", "ACTIVE", "VND",
                         "0", "", "0.0450", c[10], day.isoformat(), ""])
            openings[acc_id] = g.rnd.randint(1, 50) * 1_000_000
            opened_today.add(acc_id)
    # status changes (customer accounts only; the bank's own accounts never change)
    cand = [r for r in rows if r[1] and r[0] not in opened_today]
    for r in g.rnd.sample(cand, max(1, len(cand) // 80)):
        if r[4] == "CLOSED":
            continue
        new_status = g.rnd.choice(["ACTIVE", "DORMANT", "FROZEN", "CLOSED"])
        if new_status == "CLOSED":
            if r[0] in busy:
                continue                          # money still on its way: close it another day
            r[4], r[11] = "CLOSED", day.isoformat()
            closing[r[0]] = balance.get(r[0], 0)
        else:
            r[4] = new_status
    return rows, openings, closing


def txn_events(state_txns, accounts, day, openings, closing, balance):
    """Today's CDC events: U for older PENDING, new I events, a few reversals / one delete.

    A leg is (transaction_id, leg_no); its sides (DR and CR) always change together.
    `balance` is the balance of every account at the start of the day. A posting is only POSTED when the
    accounts can take it (L.Room); otherwise it is FAILED.
    """
    seq = max((int(r[14]) for r in state_txns), default=0)
    out = []
    types = {a[0]: a[3] for a in accounts}
    status_of = {a[0]: a[4] for a in accounts}
    room = L.Room(types, balance, credits_add=False)

    def stamp(lo=0, hi=86399):
        return L.ts_string(day, g.rnd.randint(lo, hi))

    def change(sides, status, change_type, ts):
        for r in sides:
            n = list(r)
            if status:
                n[9] = status
            n[12], n[13] = change_type, ts
            out.append(n)

    def breaks_history(sides, status):
        """Would giving this leg `status` break the balance rule at some past moment?

        room only looks at the balance now, but a leg keeps its old TRANSACTION_TS: a reversal removes an old
        credit that a later debit relied on, and a PENDING debit that becomes POSTED counts from its own date.
        So the history of the accounts of the leg is replayed in time order with the change applied.
        """
        trial = []
        for r in sides:
            n = list(r)
            n[9], n[12], n[13] = status, "U", L.ts_string(day, 86399)
            trial.append(n)
        return bool(L.breaks(state_txns + out + trial, types, {r[3] for r in sides}))

    tid = max(int(r[0][3:]) for r in state_txns)
    # accounts opened today start with an OPENING_BALANCE; accounts closed today end with a posting that empties them
    for acc_id, amt in openings.items():
        tid += 1
        dr, cr = L.postings("OPENING_BALANCE", acc_id, amount=amt)
        out += L.leg_rows(f"TXN{tid:09d}", 1, dr, cr, amt, L.ts_string(day, 0), "BRANCH", "POSTED", "Opening balance")
        room.credit_now(acc_id, amt)
    for acc_id, bal in closing.items():
        if bal == 0:
            continue
        tid += 1
        ttype = "WITHDRAWAL" if bal > 0 else "DEPOSIT"       # a loan is paid off, a deposit account withdrawn
        dr, cr = L.postings(ttype, acc_id)
        out += L.leg_rows(f"TXN{tid:09d}", 1, dr, cr, abs(bal), L.ts_string(day, 86399), "BRANCH", "POSTED",
                          "Account closure")

    # current state per leg = latest event of each side
    cur = {}
    for r in L.latest_sides(state_txns).values():
        cur.setdefault((r[0], r[1]), []).append(r)
    legs = [cur[k] for k in sorted(cur)]
    pending = [sides for sides in legs if sides[0][9] == "PENDING" and sides[0][12] != "D"]
    for sides in pending:
        ok = g.rnd.random() > 0.03
        eff = L.effect(sides)
        if (ok and room.fits(eff) and not any(status_of.get(a) == "CLOSED" for a, _, _ in eff)
                and not breaks_history(sides, "POSTED")):
            room.apply(eff)
            change(sides, "POSTED", "U", stamp(3600))
        else:
            change(sides, "FAILED", "U", stamp(3600))
    posted = [sides for sides in legs if sides[0][9] == "POSTED" and sides[0][12] != "D"
              and any(r[4] in ("WITHDRAWAL", "TRANSFER_OUT") for r in sides)]
    for sides in g.rnd.sample(posted, min(2, len(posted))):
        back = L.flip(L.effect(sides))                     # the reversal gives the money back, and takes it from the receiver
        if (any(status_of.get(a) == "CLOSED" for a, _, _ in back) or not room.fits(back)
                or breaks_history(sides, "REVERSED")):
            continue
        room.apply(back)
        change(sides, "REVERSED", "U", stamp(3600))
    failed = [sides for sides in legs if sides[0][9] == "FAILED" and sides[0][12] != "D"]
    if failed and g.rnd.random() < 0.3:
        change(g.rnd.choice(failed), None, "D", stamp(3600))

    # new transactions on live accounts
    live = [a for a in accounts if a[1] and a[4] == "ACTIVE"]
    pool = [a for a in live if a[3] in L.DEPOSIT_TYPES]    # accounts a transfer can go to
    # Fee legs use their own random stream, so the rest of the day's data is the same with or without them
    fee_rnd = random.Random(f"fee-leg:{day}")
    by_cust = {}                       # customer -> its active deposit accounts, which can pay a fee
    for a in pool:
        by_cust.setdefault(a[1], []).append(a)
    for _ in range(g.rnd.randint(120, 220)):
        a = g.rnd.choice(live)
        t = g.rnd.choices(*zip(*g.TXN_BY_TYPE[a[3]]))[0]
        ts = stamp()
        tid += 1
        other = None
        if t in g.PAIR_TYPE:
            others = [x for x in pool if x[0] != a[0]]
            if others:
                other = g.rnd.choice(others)
            else:
                t = "DEPOSIT"                                # nobody to transfer with: a cash deposit instead
        status = g.rnd.choice(["PENDING", "POSTED", "POSTED"])
        channel = g.rnd.choice(g.CHANNELS[t])
        amt = int(g.amount(t))
        desc = g.rnd.choice(g.DESC[t])
        amt_asked = amt
        if status == "POSTED" and a[3] == "LOAN" and t == "DEPOSIT":
            amt = min(amt, room.room(a[0]))                  # a repayment never exceeds the debt left
            if amt <= 0:
                status, amt = "FAILED", amt_asked
        dr, cr = L.postings(t, a[0], other[0] if other else None, amt, a[2], other[2] if other else "")
        if status == "POSTED":
            sides = [(dr[0], "DR", amt), (cr[0], "CR", amt)]
            if room.fits(sides):
                room.apply(sides)
            else:
                status = "FAILED"                            # insufficient funds
        out += L.leg_rows(f"TXN{tid:09d}", 1, dr, cr, amt, ts, channel, status, desc)
        # A posted outgoing transfer sometimes also charges a transfer fee: leg 2 of the same transaction.
        # Usually the fee comes off the sending account; 20% of the time it comes off another deposit account
        # of the same customer. The other side is the bank's FEE_INCOME account.
        if t == "TRANSFER_OUT" and status == "POSTED" and fee_rnd.random() < 0.5:
            others = [x for x in by_cust.get(a[1], []) if x[0] != a[0]]
            payer = fee_rnd.choice(others) if others and fee_rnd.random() < 0.2 else a
            fee = fee_rnd.randint(5, 55) * 1000
            fdr, fcr = L.postings("FEE", payer[0])
            fsides = [(fdr[0], "DR", fee), (fcr[0], "CR", fee)]
            if room.fits(fsides):
                room.apply(fsides)
                out += L.leg_rows(f"TXN{tid:09d}", 2, fdr, fcr, fee, ts, channel, "POSTED", "Transfer fee")
    out.sort(key=lambda r: (r[13], r[0], str(r[1]), r[2]))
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

    balance = L.balances(tx)
    busy = {r[3] for r in L.latest_sides(tx).values() if r[9] == "PENDING" and r[12] != "D"}
    br = evolve_branches(br, day)
    cu = evolve_customers(cu, br, day)
    ac, openings, closing = evolve_accounts(ac, cu, day, balance, busy)
    events = txn_events(tx, ac, day, openings, closing, balance)
    new_balance = L.balances(tx + events)
    for acct in ac:                        # the balance of an account is the sum of its postings
        acct[6] = str(new_balance.get(acct[0], 0))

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
