# 0005. Recompute the balance facts per affected account

- Status: Accepted
- Date: 2026-10-26
- Builds on: [0002](0002-incremental-merge-for-fact-transaction.md), [0004](0004-double-entry-with-internal-accounts.md)

## Context

[0004](0004-double-entry-with-internal-accounts.md) makes the balance of an account `sum(CR) - sum(DR)` of its POSTED, not deleted postings, so a balance history can be built from `fact_transaction` alone. A balance is a running sum: a posting that arrives late, changes or is deleted moves the balance after every later posting of **its own account** and of no other account. A merge keyed on the posting (as in [0002](0002-incremental-merge-for-fact-transaction.md)) cannot fix that, because the rows to fix are not the rows that changed.

## Decision

1. **Two facts in `PRD_SILVER.CORE`.** `fact_account_balance_hist` has one row per POSTED, not deleted posting with `balance_after`. `fact_account_balance_daily` has one row per account and day with the end-of-day balance, carried over days without postings, from the first posting to the snapshot date (a closed account stops on its close date).
2. **Incremental per affected account.** An account is affected when `fact_transaction` holds a row for it with `loaded_at` at or after the watermark minus `transaction_lookback_hours` (default 24, the same variable as `fact_transaction`). `fact_account_balance_hist` is `delete+insert` on `account_id`: the whole history of an affected account is recomputed and replaces its old rows.
3. **The daily fact does two independent things.** It appends the new days for every account, which has nothing to do with corrections, and it rewrites the full history of the affected accounts, chosen with the same rule as the history fact. `delete+insert` is keyed on `(account_id, balance_date)`.
4. **One calculation, two uses.** The history calculation is the macro `account_balance_hist`. The model uses it with the affected-account filter; the singular test `fact_account_balance_hist_matches_full_rebuild` uses it without a filter and compares the result to the table with `EXCEPT` in both directions. The incremental result must always equal a full rebuild.
5. **Checks against the postings and the feed.** The last balance of an account equals `sum(CR) - sum(DR)` in `fact_transaction` and `CURRENT_BALANCE` of the accounts feed (the control value of 0004). The daily fact has no missing day, ends on the history's last balance, and keeps a deposit at 0 or above and a loan at 0 or below.

## Consequences

- A rerun on the same data changes nothing (`delete+insert` of the same rows): the pipeline stays idempotent.
- A posting loaded later than the lookback window does not select its account. `dbt run --full-refresh` on the two balance facts repairs it.
- An account whose last remaining posting becomes deleted or failed produces no new row, so `delete+insert` does not remove its old row. The full-rebuild test finds it; a full refresh repairs it. The generators do not produce this case (every account keeps its opening balance).
- The daily fact builds the whole date spine in the query and filters it at the end. That is fine for a few hundred accounts; for a large bank the spine would be limited to the affected accounts and the new days.

## Alternatives not chosen

- **Full rebuild on every run.** Always correct and the least code, but it hides the pattern and rewrites everything for one late posting.
- **A sparse daily table** (only days with postings). Nothing to append on a quiet day, but every user of the balance would need a date spine and a "latest balance up to this date" join. That cost moves to the gold marts instead of disappearing.
- **Incremental from the earliest affected date.** Rewrites fewer rows than a whole account, but needs the earliest affected date per account and a correct starting balance for it. More code and more room for error for a small gain.
