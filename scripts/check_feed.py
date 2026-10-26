"""Check that a generated feed is correct double-entry before it is uploaded (standard library only).

What is checked (ADR 0004):
  * headers, VND only, known account and transaction types, the three internal accounts;
  * every leg (transaction_id, leg_no) has exactly one DR and one CR side, same amount, same status, two accounts;
  * the types and accounts of a leg fit its kind (a deposit debits CASH, a fee credits FEE_INCOME, a transfer is
    between two customer deposit accounts, ...);
  * CURRENT_BALANCE of every account equals the sum of its POSTED postings (CR - DR);
  * a CHECKING / SAVINGS balance is never below 0, a LOAN never above 0, a CLOSED account is at 0, and the same
    holds after every posting when the history is replayed in time order (not only at the end);
  * every posting of a customer account is dated inside the life of the account (open date .. close date);
  * CHANGE_SEQ is unique; accounts point to existing customers and branches.

Usage:
  python3 scripts/check_feed.py --initial
  python3 scripts/check_feed.py --date 2026-10-02 [--out data/generated]
Exit code 0 = all good, 1 = a check failed (the failures are listed), 2 = bad arguments or a missing file.
"""
import argparse
import csv
import glob
import sys
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import generate_initial_data as g  # noqa: E402  (headers)
import ledger as L  # noqa: E402

REPO = Path(__file__).resolve().parents[1]
EXAMPLES = 5

# leg kind -> (type of the DR side, type of the CR side, which account kinds may be on the DR / CR side)
# "customer" = CHECKING / SAVINGS / LOAN, "deposit" = CHECKING / SAVINGS
LEG_KINDS = {
    "OPENING_BALANCE+": ("OPENING_BALANCE", "OPENING_BALANCE", "CASH", "customer"),
    "OPENING_BALANCE-": ("OPENING_BALANCE", "OPENING_BALANCE", "customer", "CASH"),
    "DEPOSIT": ("DEPOSIT", "DEPOSIT", "CASH", "customer"),
    "WITHDRAWAL": ("WITHDRAWAL", "WITHDRAWAL", "customer", "CASH"),
    "INTEREST": ("INTEREST", "INTEREST", "INTEREST_EXPENSE", "customer"),
    "FEE": ("FEE", "FEE", "customer", "FEE_INCOME"),
    "TRANSFER": ("TRANSFER_OUT", "TRANSFER_IN", "deposit", "deposit"),
}


def read(path):
    with open(path, newline="") as f:
        return list(csv.reader(f))


def kind_ok(account_type, kind):
    if kind == "customer":
        return account_type in L.CUSTOMER_TYPES
    if kind == "deposit":
        return account_type in L.DEPOSIT_TYPES
    return account_type == kind


class Report:
    def __init__(self):
        self.failures = []

    def fail(self, check, items):
        items = list(items)
        if items:
            self.failures.append((check, len(items), items[:EXAMPLES]))


def check(accounts, txns, customers, branches):
    rep = Report()
    acct = {a[0]: a for a in accounts}
    cust_ids = {c[0] for c in customers}
    branch_codes = {b[0] for b in branches}

    # accounts
    rep.fail("account currency is not VND", [a[0] for a in accounts if a[5] != "VND"])
    rep.fail("unknown account type", [a[0] for a in accounts if a[3] not in L.ACCOUNT_TYPES])
    rep.fail("duplicate account id", [i for i in acct if sum(1 for a in accounts if a[0] == i) > 1][:EXAMPLES])
    internal = {a[0]: a[3] for a in accounts if L.is_internal(a)}
    if internal != {i: t for i, _, t in L.INTERNAL_ACCOUNTS}:
        rep.fail("internal accounts are not exactly CASH, INTEREST_EXPENSE, FEE_INCOME", [str(internal)])
    rep.fail("customer account without a known customer",
             [a[0] for a in accounts if not L.is_internal(a) and a[1] not in cust_ids])
    rep.fail("customer account of an internal type",
             [a[0] for a in accounts if not L.is_internal(a) and a[3] in L.INTERNAL_TYPES])
    rep.fail("account without a known branch", [a[0] for a in accounts if a[9] not in branch_codes])

    # transactions: types, currency, change_seq
    rep.fail("transaction currency is not VND", [r[0] for r in txns if r[6] != "VND"])
    rep.fail("unknown transaction type", [r[0] for r in txns if r[4] not in L.TXN_TYPES])
    rep.fail("direction is not DR or CR", [r[0] for r in txns if r[2] not in ("DR", "CR")])
    rep.fail("transaction on an unknown account", [r[0] for r in txns if r[3] not in acct])
    seqs = [r[14] for r in txns]
    rep.fail("duplicate CHANGE_SEQ", sorted({s for s in seqs if seqs.count(s) > 1})[:EXAMPLES] if len(set(seqs)) != len(seqs) else [])

    # legs: current state of each side
    sides = L.latest_sides(txns)
    legs = {}
    for (tid, leg, d), r in sides.items():
        legs.setdefault((tid, leg), []).append(r)
    bad_shape, bad_kind = [], []
    for key, rs in legs.items():
        dirs = sorted(r[2] for r in rs)
        if dirs != ["CR", "DR"]:
            bad_shape.append(f"{key[0]} leg {key[1]}: sides {dirs}")
            continue
        dr = [r for r in rs if r[2] == "DR"][0]
        cr = [r for r in rs if r[2] == "CR"][0]
        if dr[5] != cr[5] or dr[9] != cr[9] or dr[12] != cr[12] or dr[3] == cr[3]:
            bad_shape.append(f"{key[0]} leg {key[1]}: DR {dr[3]} {dr[5]} {dr[9]} / CR {cr[3]} {cr[5]} {cr[9]}")
            continue
        if dr[3] not in acct or cr[3] not in acct:
            continue
        kinds = [k for k, (td, tc, ad, ac) in LEG_KINDS.items()
                 if dr[4] == td and cr[4] == tc and kind_ok(acct[dr[3]][3], ad) and kind_ok(acct[cr[3]][3], ac)]
        if not kinds:
            bad_kind.append(f"{key[0]} leg {key[1]}: DR {dr[3]} {acct[dr[3]][3]} {dr[4]} / CR {cr[3]} {acct[cr[3]][3]} {cr[4]}")
    rep.fail("leg without exactly one DR and one CR side of equal amount and status", bad_shape)
    rep.fail("leg whose types and accounts do not fit any kind of posting", bad_kind)

    # balances
    bal = L.balances(txns)
    rep.fail("CURRENT_BALANCE differs from the sum of the postings",
             [f"{a[0]}: {a[6]} vs {bal.get(a[0], 0)}" for a in accounts if int(a[6]) != bal.get(a[0], 0)])
    rep.fail("deposit account below 0",
             [f"{a[0]}: {a[6]}" for a in accounts if a[3] in L.DEPOSIT_TYPES and int(a[6]) < 0])
    rep.fail("loan above 0", [f"{a[0]}: {a[6]}" for a in accounts if a[3] == "LOAN" and int(a[6]) > 0])
    # the same rules at every moment: a reversal or a late status change can break the past, not only the end
    rep.fail("deposit account below 0 / loan above 0 right after a posting (replayed in time order)",
             [f"{r[3]} after {r[0]} {r[4]} {r[2]} {r[5]} at {r[7]}" for r in L.breaks(txns, {a[0]: a[3] for a in accounts})])
    rep.fail("CLOSED account not at 0", [f"{a[0]}: {a[6]}" for a in accounts if a[4] == "CLOSED" and int(a[6]) != 0])

    # life of the account
    outside = []
    for r in sides.values():
        a = acct.get(r[3])
        if a is None or L.is_internal(a):
            continue
        if r[7][:10] < a[10] or (a[11] and r[7][:10] > a[11]):
            outside.append(f"{r[0]} on {a[0]} at {r[7]} (open {a[10]}, close {a[11] or '-'})")
    rep.fail("posting outside the life of its account", outside)
    return rep


def paths_for(args):
    if args.initial:
        base = REPO / "data" / "initial" / "core_banking"
        pick = lambda n: sorted(glob.glob(str(base / n / f"{n}_original_*.csv")))
        files = {n: pick(n) for n in ("branches", "customers", "accounts", "transactions")}
        files["transactions_full"] = files["transactions"]
    else:
        out = Path(args.out)
        ymd = args.date.replace("-", "")
        snap = lambda n: [str(out / "core_banking" / n / f"snapshot_date={args.date}" / f"{n}_{ymd}.csv")]
        files = {n: snap(n) for n in ("branches", "customers", "accounts")}
        # the daily transactions file is only the delta; the full history is the generator state of that day
        files["transactions_full"] = [str(out / "_state" / f"dt={args.date}" / "transactions.csv")]
    for n, fs in files.items():
        if not fs or not Path(fs[0]).exists():
            print(f"check_feed: missing file for {n}: {fs[0] if fs else '(none)'}", file=sys.stderr)
            sys.exit(2)
    return {n: fs[0] for n, fs in files.items()}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--initial", action="store_true", help="check the initial files in data/initial")
    ap.add_argument("--date", help="check one generated day, YYYY-MM-DD")
    ap.add_argument("--out", default=str(REPO / "data" / "generated"), help="output root of the generator")
    args = ap.parse_args()
    if bool(args.initial) == bool(args.date):
        ap.error("give exactly one of --initial or --date")
    if args.date:
        date.fromisoformat(args.date)

    p = paths_for(args)
    acc_rows, txn_rows = read(p["accounts"]), read(p["transactions_full"])
    if acc_rows[0] != g.ACC_H:
        print("check_feed: accounts header differs from the RAW table", file=sys.stderr)
        sys.exit(1)
    if txn_rows[0] != g.TXN_H:
        print("check_feed: transactions header differs from the RAW table", file=sys.stderr)
        sys.exit(1)
    rep = check(acc_rows[1:], txn_rows[1:], read(p["customers"])[1:], read(p["branches"])[1:])

    if rep.failures:
        print("check_feed: FAILED")
        for name, n, ex in rep.failures:
            print(f"  - {name}: {n}")
            for e in ex:
                print(f"      {e}")
        sys.exit(1)
    print(f"check_feed: OK ({len(acc_rows) - 1} accounts, {len(txn_rows) - 1} transaction rows)")


if __name__ == "__main__":
    main()
