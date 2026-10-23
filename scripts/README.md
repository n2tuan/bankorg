# Synthetic data generation

Two Python scripts (standard library only, no install needed) that produce fake core-banking CSV feeds for the RAW layer. All data is synthetic.

| Script | Purpose |
|---|---|
| `generate_initial_data.py` | One-off: builds the **initial load** (snapshot 2026-10-01) into `data/initial/core_banking/` |
| `generate_daily_data.py` | Daily: builds **one day** of the 4 datasets into `data/generated/` |
| `run_daily.sh [date]` | What the daily workflow runs: pulls the generator state from GCS, generates the date, uploads it, pushes the state back. A state saved before a column change (an outdated transactions header) is ignored and the generator starts again from `data/initial`. |

## 1. Initial data

```bash
python3 scripts/generate_initial_data.py
```

Writes `customers_original_300.csv`, `accounts_original_494.csv` and `transactions_original_5074.csv` under `data/initial/core_banking/<dataset>/`, plus a `_SUCCESS.json` marker in each of the four dataset folders (branches included). The branches file (`branches_original_50.csv`) is maintained by hand and is only read.

- Transactions cover 2026-09-01 to 2026-10-01, all `CHANGE_TYPE = I`.
- Customers and accounts link to the 50 branches; accounts link to customers.
- Deterministic: the same seed gives the same files. The seed and `SNAPSHOT_DATE` are at the top of the script.

## 2. Daily data

```bash
python3 scripts/generate_daily_data.py --date 2026-10-02
```

| Option | Default | Meaning |
|---|---|---|
| `--date` | required | Business date, `YYYY-MM-DD` |
| `--out` | `data/generated` | Output root |
| `--state` | `<out>/_state` | Where the generator keeps its state |
| `--seed` | `20261018` | Base seed; each date derives its own |

Run several days in order:

```bash
for d in 2026-10-02 2026-10-03 2026-10-04; do python3 scripts/generate_daily_data.py --date $d; done
```

### What a day contains

- **branches, customers, accounts**: full snapshot of the day, evolved from the previous day (new customers and accounts, attribute and status changes, balances moved by posted transactions).
- **transactions**: CDC delta only, with I/U/D events: new inserts, PENDING rows becoming POSTED or FAILED, a few REVERSED, an occasional delete.

### Output layout

Mirrors the bucket layout in `snowflake/14_create_gcs_integration.sql`:

```
data/generated/
  core_banking/
    <dataset>/snapshot_date=YYYY-MM-DD/<dataset>_YYYYMMDD.csv
    <dataset>/snapshot_date=YYYY-MM-DD/_SUCCESS.json  <- per-dataset readiness marker
  _state/dt=YYYY-MM-DD/<dataset>.csv                   <- generator memory, not part of the feed
```

Each dataset has its own `_SUCCESS.json` (dataset, snapshot date, file name, row count) next to its CSV, so datasets can be uploaded and loaded independently. Upload the CSV first and the marker last. The Snowflake load task for a dataset waits for that dataset's marker; a job that needs all four (dbt) checks that all four markers exist. The loader's `COPY INTO` uses `PATTERN = '.*[.]csv'` so the marker is never read as data.

### How state works

- Day D evolves the latest saved state **before** D. The first run starts from the files in `data/initial/`.
- Rerunning a date gives identical files (idempotent) and overwrites that date's state.
- Skipping days is allowed; the next run builds on the latest earlier day, so the skipped changes show up squashed into one snapshot.
- Run the first daily date **after 2026-10-01**, otherwise new transactions overlap the initial history.
- `transactions.csv` in `_state/` is the full event history; it grows every day and is only for the generator.
- Deleting `_state/` makes the next run restart from the initial files and breaks continuity with feeds already generated.

`data/generated/` is git-ignored.

## 3. Upload to GCS

```bash
scripts/upload_to_gcs.sh --date 2026-10-02                          # all 4 datasets from data/generated
scripts/upload_to_gcs.sh --date 2026-10-02 --datasets customers,accounts  # only some datasets
scripts/upload_to_gcs.sh --date 2026-10-01 --source initial        # initial load (uses the markers in data/initial)
scripts/upload_to_gcs.sh --date 2026-10-02 --dry-run               # validate only, upload nothing
```

Per dataset it first validates locally (CSV exists, header matches the RAW table, row count matches the marker), then uploads the CSV and the `_SUCCESS.json` marker last. Needs `gcloud` logged in; the bucket defaults to `gs://bankorg-prd-raw-landing/core_banking` (override with `BUCKET`).

Re-upload of a published day is controlled by `--overwrite Y|N` (default `N`). With `N` the script skips a dataset whose marker is already in the bucket and says so. With `Y` it removes the old marker and any other CSV in that date folder, uploads the CSV again and the marker last. If Snowflake already loaded that date, delete its RAW rows before reloading changed files.
