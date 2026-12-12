"""Generate synthetic customers, accounts and transactions CSVs for the RAW layer.

Columns match snowflake/12-14 source columns (no load-metadata columns).
All data is fake. Deterministic: same SEED -> same files.

The data is double-entry (ADR 0004), VND only, no cards:
  * three internal accounts of the bank (CASH, INTEREST_EXPENSE, FEE_INCOME) are the other side of every
    deposit, withdrawal, interest, fee and opening balance;
  * every account starts with an OPENING_BALANCE posting, so a balance is always the sum of its postings;
  * transactions are simulated in time order: a deposit account never goes below 0, a loan is never overpaid,
    a transfer that cannot be paid becomes FAILED, and a CLOSED account ends with a posting that empties it;
  * CURRENT_BALANCE of every account is computed from the POSTED postings (scripts/ledger.py).

Usage: python3 scripts/generate_initial_data.py
"""
import csv
import json
import random
import sys
from datetime import date, datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ledger as L  # noqa: E402

SEED = 20261018
N_CUSTOMERS = 300
SNAPSHOT_DATE = date(2026, 12, 1)        # initial load is the 2026-12-01 snapshot; history runs up to this day
TXN_START = SNAPSHOT_DATE - timedelta(days=49)        # transactions start 49 days before the snapshot
HISTORY_END = SNAPSHOT_DATE - timedelta(days=20)      # customers and accounts open (and close) up to here
CLOSE_FROM = SNAPSHOT_DATE - timedelta(days=111)      # earliest close date of a closed account

ROOT = Path(__file__).resolve().parents[1] / "data" / "initial" / "core_banking"
rnd = random.Random(SEED)

LAST = ["Nguyen", "Tran", "Le", "Pham", "Hoang", "Huynh", "Phan", "Vu", "Vo", "Dang",
        "Bui", "Do", "Ho", "Ngo", "Duong", "Ly"]
MIDDLE_M = ["Van", "Minh", "Quoc", "Duc", "Huu", "Anh"]
MIDDLE_F = ["Thi", "Ngoc", "Thu", "Hong", "Kim", "Thanh"]
FIRST_M = ["Hung", "Nam", "Long", "Khoa", "Tuan", "Dat", "Hai", "Phuc", "Bao", "Thang", "Son", "Kien"]
FIRST_F = ["Lan", "Huong", "Mai", "Linh", "Trang", "Ha", "Thao", "Ngoc", "Yen", "Nhung", "Phuong", "Vy"]
STREETS = ["Le Loi", "Tran Hung Dao", "Hai Ba Trung", "Nguyen Trai", "Pham Van Dong",
           "Ly Thuong Kiet", "Dien Bien Phu", "Hoang Hoa Tham", "Le Duan", "Nguyen Van Cu"]


def read_branches():
    with open(ROOT / "branches" / "branches_original_50.csv", newline="") as f:
        return [r for r in csv.DictReader(f) if r["BRANCH_STATUS"] == "ACTIVE"]


def write_csv(path, header, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(header)
        w.writerows(rows)
    print(f"{path.relative_to(ROOT.parents[2])}: {len(rows)} rows")


def rand_date(lo, hi):
    return lo + timedelta(days=rnd.randint(0, (hi - lo).days))


def customers(branches):
    rows = []
    for i in range(1, N_CUSTOMERS + 1):
        female = rnd.random() < 0.5
        last = rnd.choice(LAST)
        mid = rnd.choice(MIDDLE_F if female else MIDDLE_M)
        first = rnd.choice(FIRST_F if female else FIRST_M)
        dob = rand_date(date(1955, 1, 1), date(2004, 12, 31))
        br = rnd.choice(branches)
        br_open = date.fromisoformat(br["OPEN_DATE"])
        lo = max(br_open, dob.replace(year=dob.year + 18), date(2008, 1, 1))
        open_date = rand_date(lo, HISTORY_END)
        segment = rnd.choices(["RETAIL", "PREMIUM", "SME", "PRIVATE"], [70, 18, 10, 2])[0]
        status = rnd.choices(["ACTIVE", "DORMANT", "CLOSED"], [88, 8, 4])[0]
        kyc = rnd.choices(["VERIFIED", "PENDING", "EXPIRED"], [90, 4, 6])[0]
        rows.append([
            f"CUS{i:06d}", f"{mid} {first}", last, dob.isoformat(),
            f"{rnd.randint(10**11, 10**12 - 1)}",
            f"{first.lower()}.{last.lower()}{rnd.randint(1, 999)}@example.com",
            "09" + "".join(str(rnd.randint(0, 9)) for _ in range(8)),
            f"{rnd.randint(1, 300)} {rnd.choice(STREETS)}",
            br["CITY"], br["PROVINCE"], br["BRANCH_CODE"], segment, kyc, status,
            open_date.isoformat(),
        ])
    return rows


def accounts(custs, branches):
    """Internal accounts first, then the customers' accounts.

    CURRENT_BALANCE of a customer account is its OPENING balance here (signed: a loan is negative);
    main() replaces it with the balance computed from the postings.
    """
    codes = [b["BRANCH_CODE"] for b in branches]
    rows, n = L.internal_account_rows(), len(L.INTERNAL_ACCOUNTS)
    for c in custs:
        cust_id, status, home, c_open = c[0], c[13], c[10], date.fromisoformat(c[14])
        k = rnd.choices([1, 2, 3], [50, 35, 15])[0]
        types = ["CHECKING"] + rnd.sample(["SAVINGS", "LOAN"], k - 1) if k > 1 else \
                [rnd.choice(["CHECKING", "SAVINGS"])]
        for t in types:
            n += 1
            open_d = rand_date(c_open, min(c_open + timedelta(days=400), HISTORY_END))
            br = home if rnd.random() < 0.8 else rnd.choice(codes)
            if status == "CLOSED":
                st = "CLOSED"
            else:
                st = rnd.choices(["ACTIVE", "DORMANT", "FROZEN", "CLOSED"], [88, 6, 2, 4])[0]
            close = ""
            if st == "CLOSED":
                close = rand_date(max(open_d, CLOSE_FROM), HISTORY_END).isoformat()
                if date.fromisoformat(close) < open_d:
                    close = open_d.isoformat()
            rate = ""
            if t == "CHECKING":
                bal = rnd.randint(500, 150000) * 1000
            elif t == "SAVINGS":
                bal = rnd.randint(5000, 2000000) * 1000
                rate = f"{rnd.choice([0.03, 0.035, 0.045, 0.055, 0.065]):.4f}"
            else:
                bal = -rnd.randint(20000, 2000000) * 1000          # outstanding principal
                rate = f"{rnd.uniform(0.08, 0.12):.4f}"
            rows.append([
                f"ACC{n:07d}", cust_id, f"{rnd.randint(10**9, 10**10 - 1)}", t, st, "VND",
                str(bal), "", rate, br, open_d.isoformat(), close,
            ])
    return rows


TXN_BY_TYPE = {
    "CHECKING": [("DEPOSIT", 20), ("WITHDRAWAL", 25), ("TRANSFER_IN", 20), ("TRANSFER_OUT", 25), ("FEE", 10)],
    "SAVINGS": [("DEPOSIT", 45), ("WITHDRAWAL", 20), ("INTEREST", 35)],
    "LOAN": [("DEPOSIT", 80), ("FEE", 20)],            # repayments / fees
}
CHANNELS = {
    "DEPOSIT": ["BRANCH", "ATM", "MOBILE", "ONLINE"], "WITHDRAWAL": ["ATM", "BRANCH", "MOBILE", "ONLINE"],
    "TRANSFER_IN": ["MOBILE", "ONLINE"], "TRANSFER_OUT": ["MOBILE", "ONLINE", "BRANCH"],
    "FEE": ["BRANCH"], "INTEREST": ["BRANCH"], "OPENING_BALANCE": ["BRANCH"],
}
DESC = {
    "DEPOSIT": ["Cash deposit", "Salary", "Loan repayment"], "WITHDRAWAL": ["ATM withdrawal", "POS purchase", "Online payment"],
    "TRANSFER_IN": ["Incoming transfer"], "TRANSFER_OUT": ["Outgoing transfer", "Bill payment"],
    "FEE": ["Monthly maintenance fee", "SMS banking fee"], "INTEREST": ["Interest credit"],
    "OPENING_BALANCE": ["Opening balance"],
}
PAIR_TYPE = {"TRANSFER_OUT": "TRANSFER_IN", "TRANSFER_IN": "TRANSFER_OUT"}


def amount(ttype, cur="VND"):
    base = {"DEPOSIT": (50, 30000), "WITHDRAWAL": (20, 10000), "TRANSFER_IN": (50, 20000),
            "TRANSFER_OUT": (50, 20000), "FEE": (5, 55), "INTEREST": (10, 3000)}[ttype]
    return str(rnd.randint(*base) * 1000)


def transactions(accts):
    """All postings of the initial history: opening balances, simulated activity, closing postings."""
    cust = [a for a in accts if a[1]]
    types = {a[0]: a[3] for a in accts}
    # accounts a transfer can go to: active deposit accounts of customers
    pool = [a for a in cust if a[4] == "ACTIVE" and a[3] in L.DEPOSIT_TYPES]
    rows_by_rank = []        # (change_ts, rank, tid, leg_no, direction, row); rank 0 opening, 1 activity, 2 closing
    tid = 0

    def emit(rank, tid_, leg_rows):
        for r in leg_rows:
            rows_by_rank.append((r[13], rank, tid_, r[1], r[2], r))

    # 1) opening balances, posted at 00:00:00 of the open date
    opening = {}
    for a in cust:
        amt = int(a[6])
        opening[a[0]] = amt
        if amt == 0:
            continue
        tid += 1
        dr, cr = L.postings("OPENING_BALANCE", a[0], amount=amt)
        ts = a[10] + " 00:00:00"
        emit(0, tid, L.leg_rows(f"TXN{tid:09d}", 1, dr, cr, amt, ts, "BRANCH", "POSTED", "Opening balance"))

    # 2) candidate activity
    cands = []
    for a in cust:
        acc_id, a_type, st, open_d, close_d = a[0], a[3], a[4], date.fromisoformat(a[10]), a[11]
        if st in ("DORMANT", "FROZEN") and rnd.random() < 0.8:
            continue
        lo = max(TXN_START, open_d)
        hi = min(SNAPSHOT_DATE, date.fromisoformat(close_d)) if close_d else SNAPSHOT_DATE
        if lo > hi:
            continue
        for _ in range(rnd.randint(2, 18)):
            ttype = rnd.choices(*zip(*[(t, w) for t, w in TXN_BY_TYPE[a_type]]))[0]
            day = rand_date(lo, hi)
            ts = L.ts_string(day, rnd.randint(1, 86398))       # strictly between the opening and closing postings
            tid += 1
            other = None
            if ttype in PAIR_TYPE:
                others = [x for x in pool if x[0] != acc_id and date.fromisoformat(x[10]) <= day]
                if others:
                    other = rnd.choice(others)
                else:
                    ttype = "DEPOSIT"                          # nobody to transfer with: a cash deposit instead
            age = (SNAPSHOT_DATE - day).days
            status = "POSTED" if age > 1 or st == "CLOSED" else rnd.choice(["PENDING", "POSTED"])
            if rnd.random() < 0.02:
                status = "FAILED"
            cands.append({"tid": tid, "ts": ts, "acct": a, "ttype": ttype, "other": other, "status": status,
                          "amt": int(amount(ttype)), "channel": rnd.choice(CHANNELS[ttype]),
                          "desc": rnd.choice(DESC[ttype])})

    # 3) replay in time order so the balance rules hold at every moment
    room = L.Room(types, opening, credits_add=True)
    for c in sorted(cands, key=lambda c: (c["ts"], c["tid"])):
        a, other, ttype, status, amt = c["acct"], c["other"], c["ttype"], c["status"], c["amt"]
        if status == "POSTED" and a[3] == "LOAN" and ttype == "DEPOSIT":
            amt = min(amt, room.room(a[0]))                   # a repayment never exceeds the debt left
            if amt <= 0:
                status, amt = "FAILED", c["amt"]
        dr, cr = L.postings(ttype, a[0], other[0] if other else None, amt, a[2], other[2] if other else "")
        if status == "POSTED":
            sides = [(dr[0], "DR", amt), (cr[0], "CR", amt)]
            if room.fits(sides):
                room.apply(sides)
            else:
                status = "FAILED"                              # insufficient funds
        emit(1, c["tid"], L.leg_rows(f"TXN{c['tid']:09d}", 1, dr, cr, amt, c["ts"], c["channel"], status, c["desc"]))

    # 4) a CLOSED account ends with a posting that empties it, at 23:59:59 of the close date
    for a in cust:
        if a[4] != "CLOSED":
            continue
        bal = room.bal.get(a[0], 0)
        if bal == 0:
            continue
        tid += 1
        ttype = "WITHDRAWAL" if bal > 0 else "DEPOSIT"         # a loan is paid off, a deposit account withdrawn
        dr, cr = L.postings(ttype, a[0])
        ts = a[11] + " 23:59:59"
        emit(2, tid, L.leg_rows(f"TXN{tid:09d}", 1, dr, cr, abs(bal), ts, "BRANCH", "POSTED", "Account closure"))

    rows_by_rank.sort(key=lambda x: x[:5])
    out = [x[5] for x in rows_by_rank]
    for i, r in enumerate(out, 1):        # CHANGE_SEQ in change order
        r[14] = i
    return out


CUST_H = ["CUSTOMER_ID", "FIRST_NAME", "LAST_NAME", "DATE_OF_BIRTH", "NATIONAL_ID", "EMAIL", "PHONE",
          "ADDRESS_LINE", "CITY", "PROVINCE", "BRANCH_CODE", "SEGMENT", "KYC_STATUS", "CUSTOMER_STATUS", "OPEN_DATE"]
ACC_H = ["ACCOUNT_ID", "CUSTOMER_ID", "ACCOUNT_NUMBER", "ACCOUNT_TYPE", "ACCOUNT_STATUS", "CURRENCY",
         "CURRENT_BALANCE", "CREDIT_LIMIT", "INTEREST_RATE", "BRANCH_CODE", "OPEN_DATE", "CLOSE_DATE"]
TXN_H = ["TRANSACTION_ID", "LEG_NO", "DIRECTION", "ACCOUNT_ID", "TRANSACTION_TYPE", "AMOUNT", "CURRENCY",
         "TRANSACTION_TS", "CHANNEL", "TRANSACTION_STATUS", "COUNTERPARTY_ACCOUNT", "DESCRIPTION", "CHANGE_TYPE",
         "CHANGE_TS", "CHANGE_SEQ"]

if __name__ == "__main__":
    br = read_branches()
    total = len(list(csv.DictReader(open(ROOT / "branches" / "branches_original_50.csv", newline=""))))
    print(f"data/initial/core_banking/branches/branches_original_50.csv: {total} rows (read only)")
    cu = customers(br)
    ac = accounts(cu, br)
    tx = transactions(ac)
    bal = L.balances(tx)
    for a in ac:                           # the balance of an account is the sum of its postings
        a[6] = str(bal.get(a[0], 0))
    # file names carry the row count: drop the files of an earlier run
    for name in ("customers", "accounts", "transactions"):
        for old in (ROOT / name).glob(f"{name}_original_*.csv"):
            old.unlink()
    write_csv(ROOT / "customers" / f"customers_original_{len(cu)}.csv", CUST_H, cu)
    write_csv(ROOT / "accounts" / f"accounts_original_{len(ac)}.csv", ACC_H, ac)
    write_csv(ROOT / "transactions" / f"transactions_original_{len(tx)}.csv", TXN_H, tx)

    # per-dataset readiness marker next to each CSV (same content that is uploaded to R2)
    counts = {"branches": total, "customers": len(cu), "accounts": len(ac), "transactions": len(tx)}
    for name, n in counts.items():
        (ROOT / name / "_SUCCESS.json").write_text(json.dumps(
            {"dataset": name, "snapshot_date": str(SNAPSHOT_DATE), "based_on": None,
             "file": f"{name}_original_{n}.csv", "rows": n}, indent=2) + "\n")
