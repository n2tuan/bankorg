# bankorg

AI-Powered Banking Data Platform: a portfolio project on **synthetic data only**. It combines dbt and Snowflake with data engineering design patterns, idempotency first. The pipeline runs once a day; orchestration will be added later.

## Layers

```
RAW (PRD_RAW.CORE_BANKING)  ->  staging (views)  ->  snapshots (SCD2)  ->  marts/dim (tables)
```

| Layer | Location | Notes |
|---|---|---|
| RAW | `PRD_RAW.CORE_BANKING` | `BRANCHES`, `CUSTOMERS`, `ACCOUNTS` (daily full snapshots keyed by `_SNAPSHOT_DATE`) and `TRANSACTIONS` (CDC events). Source columns VARCHAR, `_SNAPSHOT_DATE` DATE, append-only. |
| Staging | `dbt/models/staging/core_banking/` | Views. Latest snapshot, typed, cleaned, deduplicated. |
| Snapshots | `dbt/snapshots/` | SCD2 history in schema `SNAPSHOTS` (see [ADR 0001](docs/adr/0001-dbt-snapshot-for-scd2.md)). |
| Marts | `dbt/models/marts/core/` | Tables (dimensions, facts). |

Sources always read from `PRD_RAW`. Target `dev` writes to `DEV_DWH`, target `prod` writes to `PRD_DWH`. Schemas are named exactly as configured (see `dbt/macros/generate_schema_name.sql`).

Status: only `stg_core_banking__branches` is implemented. The customers, accounts and transactions staging models are placeholders.

## Snowflake DDL

The Snowflake DDL scripts live in [`snowflake/`](snowflake/): the dbt role, warehouse and key-pair service user (`01_create_dbt_role_and_user.sql`) and the RAW tables in `PRD_RAW.CORE_BANKING` (`11`-`15`). The dbt project does not create RAW tables.

## Setup

Requires Python 3.10-3.13 and a Snowflake user with a key pair (no passwords).

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
```

### Environment variables

Nothing is stored in files; credentials come from the environment only.

| Variable | Meaning |
|---|---|
| `SNOWFLAKE_ACCOUNT` | Account identifier |
| `SNOWFLAKE_USER` | Snowflake user |
| `SNOWFLAKE_PRIVATE_KEY_PATH` | Path to the encrypted private key (`.p8`) |
| `SNOWFLAKE_PRIVATE_KEY_PASSPHRASE` | Passphrase of that key |
| `SNOWFLAKE_ROLE` | Role to use (`DBT_ROLE` per the scripts) |
| `SNOWFLAKE_WAREHOUSE` | Warehouse to use (`DBT_WH` per the scripts) |

Keep the values in `dbt/.env` (git-ignored; start from `dbt/.env.example`). The private key itself lives outside the repo, e.g. `~/.snowflake/bankorg_dbt.p8`. Load the variables into your shell before running dbt:

```bash
cp dbt/.env.example dbt/.env                   # then fill it in
cp dbt/profiles.yml.example dbt/profiles.yml   # git-ignored
set -a; source dbt/.env; set +a
```

## Running dbt

```bash
cd dbt
dbt deps                  # install dbt_utils
dbt debug                 # check the connection
dbt build                 # run models + tests (dev target by default)
dbt build --target prod   # build into PRD_DWH
dbt source freshness      # check RAW freshness on _LOADED_AT
```
