# Run one day by hand, end to end (example: snapshot date 2026-12-20)

## Option A: 3 steps, like the real pipeline

### 1. Generate and upload to R2 (Daily feed workflow)

```bash
gh workflow run daily-feed.yml -f date=2026-12-20
```

Wait for it to finish (a few minutes). The workflow calls `scripts/run_daily.sh`: pull the state, generate, `check_feed.py`, upload the CSVs and then the `_SUCCESS.json` markers, push the state back. It stops at R2 and does not touch Snowflake.

### 2. Load R2 into RAW (Snowflake worksheet)

The Snowflake tasks only run at 05:00 and always load "yesterday" (`snowflake/17_create_raw_tasks.sql`), so call the procedure by hand:

```sql
CALL PRD_RAW.OPS.LOAD_DATASET('LOAD_BRANCHES',     '2026-12-20'::DATE);
CALL PRD_RAW.OPS.LOAD_DATASET('LOAD_CUSTOMERS',    '2026-12-20'::DATE);
CALL PRD_RAW.OPS.LOAD_DATASET('LOAD_ACCOUNTS',     '2026-12-20'::DATE);
CALL PRD_RAW.OPS.LOAD_DATASET('LOAD_TRANSACTIONS', '2026-12-20'::DATE);
```

Check: each dataset has an `OK` row in `PRD_RAW.OPS.LOAD_LOG`.

### 3. Build dbt (Daily dbt workflow)

```bash
gh workflow run daily-dbt-staging.yml -f date=2026-12-20
```

The workflow waits for the `OK` row of each dataset (up to about 2 hours, 25 tries x 5 minutes), then runs staging, the relationships tests, source freshness, snapshots, silver and gold with `snapshot_date=2026-12-20`.

Without `gh`: open the Actions tab on GitHub, pick the workflow, click "Run workflow" and enter date `2026-12-20`.
