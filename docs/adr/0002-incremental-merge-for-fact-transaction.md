# 0002. Build `fact_transaction` as an incremental merge on the event load time

- Status: Accepted, key amended by [0003](0003-fact-transaction-grain-is-the-posting-leg.md) (grain is the posting leg, `unique_key = [transaction_id, leg_no]`)
- Date: 2026-10-20

## Context

Transactions arrive as CDC change events (insert, update, delete), several events per transaction, in daily loads. The silver fact must hold one row per transaction in its latest state and must stay correct when events arrive late or out of order. The pipeline is idempotent: a repeated run must not change the result.

A full rebuild is correct but reads and rewrites every transaction on every run, which does not scale with the event volume.

## Decision

`fact_transaction` is a dbt incremental model with the `merge` strategy and `unique_key = transaction_id`.

- The latest event of each transaction is ranked in staging over all its events by `change_ts` and `change_seq` (`is_latest_event`). An event that arrives late but is older than the stored one is not the latest and is never selected, so it cannot overwrite newer data.
- The incremental filter is the load time of the event, `_loaded_at`, kept in the fact as `loaded_at` (the watermark). It is the ingestion time, which only grows, unlike the business time `change_ts`, which can be back-dated.
- The filter re-reads a lookback window before the watermark (`transaction_lookback_hours`, default 24). The merge is keyed on `transaction_id`, so re-reading rows already merged changes nothing.
- A full refresh rebuilds the table from every event.

## Consequences

- Each run merges only the transactions that have a new latest event; unchanged transactions are not rewritten.
- A rerun of the same day is a no-op, and a late older event is ignored, both covered by unit tests.
- Delete events are kept and flagged (`is_deleted`), not removed from the fact.
- The watermark is the fact's own `max(loaded_at)`: the fact must not be edited by hand, and a change to the logic needs a full refresh.
- The staging view is still scanned in full to rank events; making staging incremental would be a separate decision.
