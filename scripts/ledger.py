"""Double-entry helpers shared by the generators and check_feed.py (standard library only).

Convention (ADR 0004): the balance of an account is sum(CR) - sum(DR) of its POSTED, not deleted postings.
A loan therefore holds a negative number (the debt), the bank's CASH account is negative, FEE_INCOME positive.
Every leg (transaction_id, leg_no) has one DR side and one CR side with the same amount, both VND.
The latest event of a side (by CHANGE_TS, CHANGE_SEQ) is its current state.

Row layouts are the CSV layouts of generate_initial_data.py (ACC_H / TXN_H).
"""
from datetime import datetime, timedelta

CASH_ID = "ACC0000001"
INTEREST_EXPENSE_ID = "ACC0000002"
FEE_INCOME_ID = "ACC0000003"
HEAD_OFFICE = "BR001"
BANK_OPEN_DATE = "2004-06-01"

# (account_id, account_number, account_type); account numbers start with 0 so they never collide with the
# 10-digit random numbers of customer accounts
INTERNAL_ACCOUNTS = [
    (CASH_ID, "0000000001", "CASH"),
    (INTEREST_EXPENSE_ID, "0000000002", "INTEREST_EXPENSE"),
    (FEE_INCOME_ID, "0000000003", "FEE_INCOME"),
]
INTERNAL_TYPES = ("CASH", "INTEREST_EXPENSE", "FEE_INCOME")
DEPOSIT_TYPES = ("CHECKING", "SAVINGS")
CUSTOMER_TYPES = DEPOSIT_TYPES + ("LOAN",)
ACCOUNT_TYPES = CUSTOMER_TYPES + INTERNAL_TYPES
TXN_TYPES = ("OPENING_BALANCE", "DEPOSIT", "WITHDRAWAL", "TRANSFER_IN", "TRANSFER_OUT", "FEE", "INTEREST")

# account row: 0 id, 1 customer, 2 number, 3 type, 4 status, 5 currency, 6 balance, 7 limit, 8 rate, 9 branch,
# 10 open_date, 11 close_date
# transaction row: 0 id, 1 leg_no, 2 direction, 3 account, 4 type, 5 amount, 6 currency, 7 ts, 8 channel,
# 9 status, 10 counterparty, 11 description, 12 change_type, 13 change_ts, 14 change_seq


def internal_account_rows():
    return [[i, "", num, t, "ACTIVE", "VND", "0", "", "", HEAD_OFFICE, BANK_OPEN_DATE, ""]
            for i, num, t in INTERNAL_ACCOUNTS]


def is_internal(account_row):
    return account_row[1] == ""


def latest_sides(txn_rows):
    """Current state of every side: {(transaction_id, leg_no, direction): row}, the latest event wins."""
    best = {}
    for r in txn_rows:
        k = (r[0], str(r[1]), r[2])
        key = (r[13], int(r[14]))
        if k not in best or key >= best[k][0]:
            best[k] = (key, r)
    return {k: v[1] for k, v in best.items()}


def counts(row):
    """A side moves the balance only while it is POSTED and not deleted."""
    return row[9] == "POSTED" and row[12] != "D"


def signed(direction, amount):
    return amount if direction == "CR" else -amount


def balances(txn_rows):
    bal = {}
    for r in latest_sides(txn_rows).values():
        if counts(r):
            bal[r[3]] = bal.get(r[3], 0) + signed(r[2], int(r[5]))
    return bal


def breaks(txn_rows, types, accounts=None):
    """Postings that break the balance rule when the history is replayed in time order.

    Returns one row per account: the first POSTED posting after which a deposit account is below 0 or a
    loan above 0. The order is the one of dbt (transaction_ts, transaction_id, leg_no, direction), so it
    finds what fact_account_balance_hist would show. `accounts` limits the replay to some accounts.
    Looking only at the final balance is not enough: a reversal or a late posting changes the past.
    """
    events = [r for r in latest_sides(txn_rows).values() if counts(r) and (accounts is None or r[3] in accounts)]
    events.sort(key=lambda r: (r[7], r[0], int(r[1]), r[2]))
    bal, found = {}, {}
    for r in events:
        a = r[3]
        bal[a] = bal.get(a, 0) + signed(r[2], int(r[5]))
        t = types.get(a)
        if a not in found and ((t in DEPOSIT_TYPES and bal[a] < 0) or (t == "LOAN" and bal[a] > 0)):
            found[a] = r
    return list(found.values())


def postings(ttype, acct_id, other_id=None, amount=0, acct_number="", other_number=""):
    """Both sides of a leg for a transaction of `ttype` seen from `acct_id`.

    Returns (dr, cr), each (account_id, transaction_type, counterparty_number). The bank side of a
    deposit, withdrawal, interest, fee or opening balance is an internal account; a transfer needs `other_id`.
    For OPENING_BALANCE a negative `amount` (a loan) debits the customer account.
    """
    if ttype == "DEPOSIT":
        return (CASH_ID, ttype, ""), (acct_id, ttype, "")
    if ttype == "WITHDRAWAL":
        return (acct_id, ttype, ""), (CASH_ID, ttype, "")
    if ttype == "INTEREST":
        return (INTEREST_EXPENSE_ID, ttype, ""), (acct_id, ttype, "")
    if ttype == "FEE":
        return (acct_id, ttype, ""), (FEE_INCOME_ID, ttype, "")
    if ttype == "OPENING_BALANCE":
        if amount < 0:
            return (acct_id, ttype, ""), (CASH_ID, ttype, "")
        return (CASH_ID, ttype, ""), (acct_id, ttype, "")
    if ttype == "TRANSFER_OUT":
        return (acct_id, "TRANSFER_OUT", other_number), (other_id, "TRANSFER_IN", acct_number)
    if ttype == "TRANSFER_IN":
        return (other_id, "TRANSFER_OUT", acct_number), (acct_id, "TRANSFER_IN", other_number)
    raise ValueError(f"unknown transaction type {ttype}")


def leg_rows(tid, leg_no, dr, cr, amount, ts, channel, status, desc, change_type="I", change_ts=None, seq=0):
    """The two rows (DR first, then CR) of one leg. `dr`/`cr` come from postings()."""
    amount = abs(int(amount))
    change_ts = change_ts or ts
    return [[tid, leg_no, d, side[0], side[1], str(amount), "VND", ts, channel, status, side[2], desc,
             change_type, change_ts, seq] for d, side in (("DR", dr), ("CR", cr))]


def effect(rows):
    """[(account, direction, amount)] of the rows of a leg."""
    return [(r[3], r[2], int(r[5])) for r in rows]


def flip(sides):
    return [(a, "CR" if d == "DR" else "DR", n) for a, d, n in sides]


def ts_string(day, seconds):
    """'YYYY-MM-DD HH:MM:SS' of `seconds` after midnight of `day`."""
    return (datetime.combine(day, datetime.min.time()) + timedelta(seconds=seconds)).strftime("%Y-%m-%d %H:%M:%S")


class Room:
    """Keeps generated postings from breaking the balance rules.

    A deposit account (CHECKING, SAVINGS) may not go below 0 and a LOAN may not go above 0 (no overpaying).
    `fits` tells whether a leg respects that, `apply` records it. With credits_add=True the balances are
    followed exactly (events processed in time order); with False credits are ignored, so the room only
    shrinks and the result holds whatever the order of the events inside a day.
    """

    def __init__(self, types, balances, credits_add):
        self.types = types
        self.bal = dict(balances)
        self.credits_add = credits_add

    def _limited(self, acct, direction):
        t = self.types.get(acct)
        return (t in DEPOSIT_TYPES and direction == "DR") or (t == "LOAN" and direction == "CR")

    def room(self, acct):
        b = self.bal.get(acct, 0)
        return max(-b, 0) if self.types.get(acct) == "LOAN" else max(b, 0)

    def fits(self, sides):
        need = {}
        for a, d, n in sides:
            if self._limited(a, d):
                need[a] = need.get(a, 0) + n
        return all(self.room(a) >= n for a, n in need.items())

    def apply(self, sides):
        for a, d, n in sides:
            if self.credits_add or self._limited(a, d):
                self.bal[a] = self.bal.get(a, 0) + signed(d, n)

    def credit_now(self, acct, signed_amount):
        """Funds that are certainly there (an opening balance posted today)."""
        self.bal[acct] = self.bal.get(acct, 0) + signed_amount
