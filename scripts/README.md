# Synthetic data generation

Two Python scripts (standard library only, no install needed) that produce fake core-banking CSV feeds for the RAW layer. All data is synthetic.

| Script | Purpose |
|---|---|
| `generate_sample_data.py` | One-off: builds the **initial load** (snapshot 2026-10-18) into `data/initial/core_banking/` |
| `generate_daily_data.py` | Daily: builds **one day** of the 4 datasets into `data/generated/` |

## 1. Initial data

```bash
python3 scripts/generate_sample_data.py
```

Writes `customers_original_300.csv`, `accounts_original_494.csv` and `transactions_original_4410.csv` under `data/initial/core_banking/<dataset>/`. The branches file (`branches_original_50.csv`) is maintained by hand and is only read.

- Transactions cover 2026-09-01 to 2026-10-18, all `CHANGE_TYPE = I`.
- Customers and accounts link to the 50 branches; accounts link to customers.
- Deterministic: the same seed gives the same files. The seed and `SNAPSHOT_DATE` are at the top of the script.

## 2. Daily data

```bash
python3 scripts/generate_daily_data.py --date 2026-10-19
```

| Option | Default | Meaning |
|---|---|---|
| `--date` | required | Business date, `YYYY-MM-DD` |
| `--out` | `data/generated` | Output root |
| `--state` | `<out>/_state` | Where the generator keeps its state |
| `--seed` | `20261018` | Base seed; each date derives its own |

Run several days in order:

```bash
for d in 2026-10-19 2026-10-20 2026-10-21; do python3 scripts/generate_daily_data.py --date $d; done
```

### What a day contains

- **branches, customers, accounts**: full snapshot of the day, evolved from the previous day (new customers and accounts, attribute and status changes, balances moved by posted transactions).
- **transactions**: CDC delta only, with I/U/D events: new inserts, PENDING rows becoming POSTED or FAILED, a few REVERSED, an occasional delete.

### Output layout

Mirrors the bucket layout in `snowflake/02_create_gcs_integration.sql`:

```
data/generated/
  core_banking/
    <dataset>/snapshot_date=YYYY-MM-DD/<dataset>_YYYYMMDD.csv
    _READY/snapshot_date=YYYY-MM-DD/_SUCCESS.json     <- readiness marker, written last
  _state/dt=YYYY-MM-DD/<dataset>.csv                   <- generator memory, not part of the feed
```

`_SUCCESS.json` lists the files and row counts. The processing job should wait for it.

### How state works

- Day D evolves the latest saved state **before** D. The first run starts from the files in `data/initial/`.
- Rerunning a date gives identical files (idempotent) and overwrites that date's state.
- Skipping days is allowed; the next run builds on the latest earlier day, so the skipped changes show up squashed into one snapshot.
- Run the first daily date **after 2026-10-18**, otherwise new transactions overlap the initial history.
- `transactions.csv` in `_state/` is the full event history; it grows every day and is only for the generator.
- Deleting `_state/` makes the next run restart from the initial files and breaks continuity with feeds already generated.

`data/generated/` is git-ignored.
