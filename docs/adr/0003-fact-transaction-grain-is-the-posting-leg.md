# 0003. The grain of `fact_transaction` is one side (DR or CR) of a posting leg

- Status: Accepted
- Date: 2026-10-22
- Amends: [0002](0002-incremental-merge-for-fact-transaction.md) (the key of the merge)
- Amended by: [0004](0004-double-entry-with-internal-accounts.md) (the bank's own accounts are modelled, so every leg has both sides)

## Context

ADR 0002 built `fact_transaction` with one row per `transaction_id`. A business transaction can post to several accounts: a foreign-currency transfer posts the principal to the customer account and a fee to another account, and a transfer debits the sender and credits the receiver. With one row per `transaction_id`, only one of these postings survived the latest-event ranking, and the others were dropped without any test failing.

Users still see one transaction. The storage grain and the presentation grain are different questions: a merged row cannot be split back into its postings, and an account balance is the sum of the postings on that account.

## Decision

A transaction has one or more **legs** (`leg_no` 1, 2, ...). A leg has a **debit side (`DR`)** and a **credit side (`CR`)** that share its `leg_no`. The grain of the fact is one side of one leg: `(transaction_id, leg_no, direction)`.

```
TXN100  leg 1  DR  A  TRANSFER_OUT  100      principal, sender
TXN100  leg 1  CR  B  TRANSFER_IN   100      principal, receiver
TXN100  leg 2  DR  A  FEE            10      fee
```

- RAW `TRANSACTIONS` carries two new source columns right after `TRANSACTION_ID`: `LEG_NO` (1, 2, ...) and `DIRECTION` (`DR` / `CR`). `AMOUNT` stays positive; the direction says whether the posting adds to or subtracts from the account, which also depends on the account type (a credit adds to a deposit account and reduces a loan balance).
- `LEG_NO` empty is read as 1. `DIRECTION` empty is derived from `TRANSACTION_TYPE` (`DEPOSIT`, `TRANSFER_IN` and `INTEREST` are `CR`, every other type `DR`), so rows loaded before the columns existed keep working. A non-numeric `LEG_NO` becomes NULL and fails the `not_null` test instead of being silently read as leg 1.
- Staging dedups an event on `(transaction_id, leg_no, direction, change_ts, change_seq)` and ranks `is_latest_event` per `(transaction_id, leg_no, direction)`, so the sides and legs of a transaction never hide each other.
- `fact_transaction` merges on `unique_key = [transaction_id, leg_no, direction]` and tests `unique_combination_of_columns` on the same three columns. `direction` is `not_null` and limited to `DR` / `CR`.
- The watermark (`loaded_at`), the lookback and the delete flag (`is_deleted`) are unchanged.

A one-row-per-transaction view for users is a later mart over this fact (principal and fee side by side). It is not part of this decision.

## Consequences

- A transaction with N postings has several rows sharing a `transaction_id`. A query that sums `amount` over a `transaction_id` adds the DR and CR sides together, which is wrong; sum by `direction`, or use a signed amount derived from `direction` and the account type.
- Each side joins to its own account, so `relationships` to `dim_account` is checked per side.
- The key assumes one DR and one CR per `leg_no`. A posting with several accounts on the same side (A pays B and D in one leg) must be split into several legs. The `direction` of a side must not change between its events: a side corrected from DR to CR would be read as a different row, so a correction is a delete (`D`) and a new side.
- The merge key changed, so the existing table must be rebuilt once: `dbt run --full-refresh -s fact_transaction`. This is safe because staging keeps every event.
- The existing RAW table was migrated by hand once (Snowflake cannot insert a column in the middle, so the table was rebuilt in the new column order, copied by column name, swapped in, and the stream recreated). A fresh setup gets the layout from `snowflake/12`. The CSV feeds must carry `LEG_NO` and `DIRECTION` as the 2nd and 3rd columns (the loader maps columns by position, in table order).
- When this ADR was written the generators wrote both sides only for a transfer between two accounts; a deposit, a withdrawal, an interest posting and a fee had one side because the bank's own accounts were not modelled. [ADR 0004](0004-double-entry-with-internal-accounts.md) added those accounts, so every leg now has a DR and a CR side and `sum(DR) = sum(CR)` per leg is tested.
- `generate_daily_data.py` adds a fee leg (`leg_no` 2, a `FEE` debit, usually on the sending account and sometimes on another deposit account of the same customer, credited to the bank's `FEE_INCOME`) to some posted outgoing transfers. The initial files only have `leg_no` 1.
- The source must give the same `transaction_id` to all legs of a transaction and a stable `leg_no` per leg. If it numbers legs differently between events of the same leg, the events are read as different legs.
- An alternative was a parent / child layout with a `transaction_id` per posting and a `parent_transaction_id`. It keeps the key of ADR 0002 but has nothing that pairs a debit with its credit, so it was not chosen.
