"""Tests of scripts/ledger.py: the balance rule replayed in time order.

Run: python3 -m unittest discover -s scripts/tests -v
"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ledger as L  # noqa: E402

TYPES = {"A1": "CHECKING", "A2": "CHECKING", "L1": "LOAN", "CASH": "CASH"}


def side(tid, direction, acct, amount, ts, status="POSTED", change_type="I", change_ts=None, seq=1, ttype="DEPOSIT"):
    return [tid, "1", direction, acct, ttype, str(amount), "VND", ts, "BRANCH", status, "", "",
            change_type, change_ts or ts, str(seq)]


def leg(tid, dr, cr, amount, ts, **kw):
    return [side(tid, "DR", dr, amount, ts, **kw), side(tid, "CR", cr, amount, ts, **kw)]


class BreaksTest(unittest.TestCase):
    def test_credit_before_debit_is_fine(self):
        rows = leg("T1", "CASH", "A1", 100, "2026-10-01 09:00:00") + leg("T2", "A1", "CASH", 100, "2026-10-01 10:00:00")
        self.assertEqual(L.breaks(rows, TYPES), [])

    def test_debit_before_credit_breaks_even_if_the_end_balance_is_fine(self):
        rows = leg("T1", "A1", "CASH", 100, "2026-10-01 09:00:00") + leg("T2", "CASH", "A1", 100, "2026-10-01 10:00:00")
        self.assertEqual(L.balances(rows)["A1"], 0)
        self.assertEqual([r[0] for r in L.breaks(rows, TYPES)], ["T1"])

    def test_a_reversed_credit_breaks_the_debit_that_relied_on_it(self):
        # ACC0000389: a credit funds a debit the same day, then the credit is reversed days later
        rows = (leg("T0", "CASH", "A1", 50, "2026-10-01 00:00:00")
                + leg("T1", "CASH", "A1", 100, "2026-10-01 19:00:00")
                + leg("T2", "A1", "CASH", 140, "2026-10-01 23:00:00", ttype="WITHDRAWAL"))
        self.assertEqual(L.breaks(rows, TYPES), [])
        reversal = leg("T1", "CASH", "A1", 100, "2026-10-01 19:00:00", status="REVERSED", change_type="U",
                       change_ts="2026-10-21 10:00:00", seq=9)
        self.assertEqual([(r[3], r[0]) for r in L.breaks(rows + reversal, TYPES)], [("A1", "T2")])

    def test_a_loan_above_zero_breaks(self):
        rows = leg("T1", "L1", "CASH", 100, "2026-10-01 00:00:00", ttype="OPENING_BALANCE") \
            + leg("T2", "CASH", "L1", 150, "2026-10-02 09:00:00")
        self.assertEqual([r[0] for r in L.breaks(rows, TYPES) if r[3] == "L1"], ["T2"])

    def test_failed_and_deleted_postings_do_not_count(self):
        rows = leg("T1", "A1", "CASH", 100, "2026-10-01 09:00:00", status="FAILED") \
            + leg("T2", "A1", "CASH", 100, "2026-10-01 10:00:00", change_type="D")
        self.assertEqual(L.breaks(rows, TYPES), [])

    def test_accounts_limits_the_replay(self):
        rows = leg("T1", "A1", "CASH", 100, "2026-10-01 09:00:00") + leg("T2", "A2", "CASH", 100, "2026-10-01 09:00:00")
        self.assertEqual(sorted(r[3] for r in L.breaks(rows, TYPES)), ["A1", "A2"])
        self.assertEqual([r[3] for r in L.breaks(rows, TYPES, {"A2"})], ["A2"])

    def test_one_row_per_account(self):
        rows = leg("T1", "A1", "CASH", 100, "2026-10-01 09:00:00") + leg("T2", "A1", "CASH", 50, "2026-10-01 10:00:00")
        self.assertEqual([r[0] for r in L.breaks(rows, TYPES)], ["T1"])


if __name__ == "__main__":
    unittest.main()
