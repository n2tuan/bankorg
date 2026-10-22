"""Generate synthetic customers, accounts and transactions CSVs for the RAW layer.

Columns match snowflake/12-14 source columns (no load-metadata columns).
All data is fake. Deterministic: same SEED -> same files.

Usage: python3 scripts/generate_initial_data.py
"""
import csv
import json
import random
from datetime import date, datetime, timedelta
from pathlib import Path

SEED = 20261018
N_CUSTOMERS = 300
SNAPSHOT_DATE = date(2026, 10, 18)       # initial load is the 2026-10-18 snapshot; history runs up to this day
TXN_START = date(2026, 9, 1)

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
        open_date = rand_date(lo, date(2026, 9, 30))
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
    codes = [b["BRANCH_CODE"] for b in branches]
    rows, n = [], 0
    for c in custs:
        cust_id, status, home, c_open = c[0], c[13], c[10], date.fromisoformat(c[14])
        k = rnd.choices([1, 2, 3], [50, 35, 15])[0]
        types = ["CHECKING"] + rnd.sample(["SAVINGS", "LOAN", "CREDIT_CARD"], k - 1) if k > 1 else \
                [rnd.choice(["CHECKING", "SAVINGS"])]
        for t in types:
            n += 1
            open_d = rand_date(c_open, min(c_open + timedelta(days=400), date(2026, 9, 30)))
            br = home if rnd.random() < 0.8 else rnd.choice(codes)
            cur = "USD" if t in ("CHECKING", "SAVINGS") and rnd.random() < 0.05 else "VND"
            if status == "CLOSED":
                st = "CLOSED"
            else:
                st = rnd.choices(["ACTIVE", "DORMANT", "FROZEN", "CLOSED"], [88, 6, 2, 4])[0]
            close = ""
            if st == "CLOSED":
                close = rand_date(max(open_d, date(2026, 7, 1)), date(2026, 9, 30)).isoformat()
                if date.fromisoformat(close) < open_d:
                    close = open_d.isoformat()
            limit = rate = ""
            if cur == "USD":
                bal = round(rnd.uniform(200, 20000), 2)
            elif t == "CHECKING":
                bal = rnd.randint(500, 150000) * 1000
            elif t == "SAVINGS":
                bal = rnd.randint(5000, 2000000) * 1000
                rate = f"{rnd.choice([0.03, 0.035, 0.045, 0.055, 0.065]):.4f}"
            elif t == "LOAN":
                bal = -rnd.randint(20000, 2000000) * 1000          # outstanding principal
                rate = f"{rnd.uniform(0.08, 0.12):.4f}"
            else:
                limit = rnd.choice([20, 50, 100, 200]) * 1_000_000
                bal = -rnd.randint(0, limit // 1000) * 1000         # amount owed
            if st == "CLOSED":
                bal = 0
            rows.append([
                f"ACC{n:07d}", cust_id, f"{rnd.randint(10**9, 10**10 - 1)}", t, st, cur,
                f"{bal:.2f}" if cur == "USD" else str(bal), limit, rate, br,
                open_d.isoformat(), close,
            ])
    return rows


TXN_BY_TYPE = {
    "CHECKING": [("DEPOSIT", 20), ("WITHDRAWAL", 25), ("TRANSFER_IN", 20), ("TRANSFER_OUT", 25), ("FEE", 10)],
    "SAVINGS": [("DEPOSIT", 45), ("WITHDRAWAL", 20), ("INTEREST", 35)],
    "LOAN": [("DEPOSIT", 80), ("FEE", 20)],            # repayments / fees
    "CREDIT_CARD": [("WITHDRAWAL", 80), ("DEPOSIT", 10), ("FEE", 10)],  # purchases / payment / fee
}
CHANNELS = {
    "DEPOSIT": ["BRANCH", "ATM", "MOBILE", "ONLINE"], "WITHDRAWAL": ["ATM", "BRANCH", "MOBILE", "ONLINE"],
    "TRANSFER_IN": ["MOBILE", "ONLINE"], "TRANSFER_OUT": ["MOBILE", "ONLINE", "BRANCH"],
    "FEE": ["BRANCH"], "INTEREST": ["BRANCH"],
}
DESC = {
    "DEPOSIT": ["Cash deposit", "Salary", "Loan repayment"], "WITHDRAWAL": ["ATM withdrawal", "POS purchase", "Online payment"],
    "TRANSFER_IN": ["Incoming transfer"], "TRANSFER_OUT": ["Outgoing transfer", "Bill payment"],
    "FEE": ["Monthly maintenance fee", "SMS banking fee"], "INTEREST": ["Interest credit"],
}


def amount(ttype, cur):
    base = {"DEPOSIT": (50, 30000), "WITHDRAWAL": (20, 10000), "TRANSFER_IN": (50, 20000),
            "TRANSFER_OUT": (50, 20000), "FEE": (5, 55), "INTEREST": (10, 3000)}[ttype]
    v = rnd.randint(*base)
    return f"{v / 25:.2f}" if cur == "USD" else str(v * 1000)  # USD ~ VND/25000


CREDIT_TYPES = {"DEPOSIT", "TRANSFER_IN", "INTEREST"}   # credit the account; every other type debits it
PAIR_TYPE = {"TRANSFER_OUT": "TRANSFER_IN", "TRANSFER_IN": "TRANSFER_OUT"}


def direction(ttype):
    return "CR" if ttype in CREDIT_TYPES else "DR"


def transactions(accts):
    open_accts = [a for a in accts]
    by_number = {a[2]: a for a in accts}
    rows, tid, seq = [], 0, 0
    for a in open_accts:
        acc_id, a_type, st, cur, open_d, close_d = a[0], a[3], a[4], a[5], date.fromisoformat(a[10]), a[11]
        if st in ("DORMANT", "FROZEN") and rnd.random() < 0.8:
            continue
        lo = max(TXN_START, open_d)
        hi = min(SNAPSHOT_DATE, date.fromisoformat(close_d)) if close_d else SNAPSHOT_DATE
        if lo > hi:
            continue
        for _ in range(rnd.randint(2, 18)):
            ttype = rnd.choices(*zip(*[(t, w) for t, w in TXN_BY_TYPE[a_type]]))[0]
            day = rand_date(lo, hi)
            ts = datetime.combine(day, datetime.min.time()) + timedelta(seconds=rnd.randint(0, 86399))
            tid += 1
            seq += 1
            age = (SNAPSHOT_DATE - day).days
            status = "POSTED" if age > 1 else rnd.choice(["PENDING", "POSTED"])
            if rnd.random() < 0.02:
                status = "FAILED"
            cp = ""
            if ttype in ("TRANSFER_IN", "TRANSFER_OUT"):
                cp = rnd.choice(accts)[2]
            stamp = ts.strftime("%Y-%m-%d %H:%M:%S")
            amt = amount(ttype, cur)           # same order of random draws as before the pair legs existed
            channel, desc = rnd.choice(CHANNELS[ttype]), rnd.choice(DESC[ttype])
            rows.append([
                f"TXN{tid:09d}", 1, direction(ttype), acc_id, ttype, amt, cur, stamp,
                channel, status, cp, desc, "I", stamp, seq,
            ])
            # A transfer between two accounts in the same currency also posts the other side, with the same
            # LEG_NO and the opposite DIRECTION. It is added right after the first side and gets its own seq below.
            other = by_number.get(cp)
            if other and other[0] != acc_id and other[5] == cur:
                rows.append([
                    f"TXN{tid:09d}", 1, direction(PAIR_TYPE[ttype]), other[0], PAIR_TYPE[ttype], amt, cur, stamp,
                    channel, status, a[2], desc, "I", stamp, seq,
                ])
    rows.sort(key=lambda r: (r[13], r[14]))     # stable: a pair stays right after its first side
    for i, r in enumerate(rows, 1):        # renumber CHANGE_SEQ in change order
        r[14] = i
    return rows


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
    write_csv(ROOT / "customers" / f"customers_original_{len(cu)}.csv", CUST_H, cu)
    write_csv(ROOT / "accounts" / f"accounts_original_{len(ac)}.csv", ACC_H, ac)
    write_csv(ROOT / "transactions" / f"transactions_original_{len(tx)}.csv", TXN_H, tx)

    # per-dataset readiness marker next to each CSV (same content that is uploaded to GCS)
    counts = {"branches": total, "customers": len(cu), "accounts": len(ac), "transactions": len(tx)}
    for name, n in counts.items():
        (ROOT / name / "_SUCCESS.json").write_text(json.dumps(
            {"dataset": name, "snapshot_date": str(SNAPSHOT_DATE), "based_on": None,
             "file": f"{name}_original_{n}.csv", "rows": n}, indent=2) + "\n")

