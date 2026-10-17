# 0001. Use `dbt snapshot` (check strategy on a row hash) for SCD2

- Status: Accepted
- Date: 2026-10-17

## Context

Customers, accounts and branches arrive as daily full snapshots in RAW. Dimensions need history (SCD Type 2) with valid-from / valid-to ranges. The pipeline runs once a day and must be idempotent: re-running a batch must not create duplicate versions or change history.

## Decision

Use native `dbt snapshot` (defined in YAML, dbt 1.9+) with `strategy: check` over a `row_hash` column computed in staging from the tracked business attributes. Snapshots are written to the `SNAPSHOTS` schema; dimensions in `marts/core` are built from them.

This was chosen over a hand-written incremental MERGE model.

## Consequences

- Less custom code: dbt generates `dbt_valid_from`, `dbt_valid_to` and the close-and-insert logic, and the behaviour is well documented.
- Idempotent by design: an unchanged `row_hash` produces no new version, so a repeated run is a no-op.
- A single `row_hash` keeps the change check cheap and the config short; the list of hashed columns must be maintained deliberately in staging.
- Snapshot tables hold history and cannot be rebuilt from scratch without losing it, so they need protection (no `--full-refresh` equivalent, backups or Time Travel).
- Late-arriving or back-dated data is not handled natively; valid-from reflects when dbt observed the change, not the business effective date.
- Less flexibility than a custom MERGE (e.g. custom effective dating, hard-delete handling), which we accept for now.
