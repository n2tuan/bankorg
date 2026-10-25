# Double-entry foundation, reset and Snowflake deploy: design

- Date: 2026-10-24
- Status: Approved by Tuan on 2026-10-24; implemented in the repo (code and docs). Not yet run against Snowflake, GCS or dbt.
- Scope: everything before the gold layer. The gold layer (marts, balance history) is **pending** and has its own spec later; section 6 only records what it needs from this work.

## 1. Goal

1. Make the synthetic core-banking data **correct as double-entry**: every posting leg has a debit side and a credit side in the same currency, and an account balance equals its opening balance plus its postings.
2. Be able to **wipe everything and rebuild** from zero without manual SQL, and run the Snowflake setup **repeatedly with no error and no duplicate data**.

## 2. Scope decisions (settled with Tuan)

| Decision | Detail |
|---|---|
| VND only | No USD accounts or transactions. The generators drop the USD branches. |
| No cards | `CREDIT_CARD` is removed in this phase (later phase). |
| Loan kept | `LOAN` stays. A repayment (`DEPOSIT`) is one lump that reduces the outstanding amount; principal and interest are not split (later phase). |
| Balance convention | `balance = sum(CR) - sum(DR)` for every account, seen from the account itself. A loan therefore holds a negative number (the debt), `CASH` is negative, `FEE_INCOME` is positive. No `normal_side` column. |
| Balance source | Computed from `fact_transaction`. RAW `ACCOUNTS.current_balance` is only a check. |
| No backfill | After the reset only the initial load (2026-10-01) is loaded; the daily cycle continues from the next day. |
| Credentials | Every secret and key comes from an environment variable, never from the repo. |

## 3. Data model changes

### 3.1 Internal accounts

Three VND accounts of the bank, in the `accounts` feed, branch `HEAD_OFFICE`, `customer_id` empty:

| Account | Role |
|---|---|
| `CASH` | counter side of deposits, withdrawals, repayments and opening balances |
| `INTEREST_EXPENSE` | debit side of `INTEREST` credited to a savings account |
| `FEE_INCOME` | credit side of every `FEE` |

### 3.2 Postings per transaction type

| Type | DR | CR |
|---|---|---|
| `OPENING_BALANCE` (positive) | `CASH` | customer account |
| `OPENING_BALANCE` (loan, negative) | loan account | `CASH` |
| `DEPOSIT` | `CASH` | customer account (a loan repayment included) |
| `WITHDRAWAL` | customer account | `CASH` |
| `INTEREST` | `INTEREST_EXPENSE` | customer account |
| `FEE` | customer account | `FEE_INCOME` |
| `TRANSFER_OUT` / `TRANSFER_IN` | sender | receiver |

`OPENING_BALANCE` is a new `transaction_type`: leg 1, `POSTED`, `change_type I`, at `open_date 00:00:00`. All amounts stay positive; the direction carries the sign.

### 3.3 Generator rules

- `generate_initial_data.py`: VND only, no `CREDIT_CARD`, internal accounts, the opposite side of every posting, `OPENING_BALANCE` per account, `CURRENT_BALANCE` = opening + posted movements of the initial file, a closing withdrawal for every `CLOSED` account.
- `generate_daily_data.py`: `apply_balance` recomputes from the current state of the transactions, so a reversal or a delete gives the balance back; closing an account posts a withdrawal instead of setting the balance to 0; a loan repayment never exceeds the outstanding amount.
- Every transaction of an account is dated after its `open_date` (to be verified in the generator before the plan is written).

### 3.4 Feed gate: `scripts/check_feed.py`

Run by `run_daily.sh` before the upload; a failure stops the upload. Checks: each leg balances (sum DR = sum CR); `CURRENT_BALANCE` equals opening plus posted movements; `transaction_ts` is after `open_date`; currency is VND; loan balance is `<= 0`.

## 4. dbt changes

- `dim_account.is_internal` (customer id empty).
- `accepted_values` on `currency` (VND), `account_type` and `transaction_type` (with `OPENING_BALANCE`).
- Generic test `legs_balance`: per `(transaction_id, leg_no)` the DR and CR totals are equal.
- `relationships` from `dim_account.customer_id` to `dim_customer` excludes internal accounts; `not_null` on `customer_id` likewise.
- Unit tests updated for the new types.
- Docs: new ADR 0004 (double-entry, internal accounts, `OPENING_BALANCE`, VND only, cards and principal/interest split deferred); ADR 0003 loses the sentence saying there is no balance test; README and `scripts/README.md` updated.
- No change to the RAW layout: the new type is a value of a VARCHAR column and the internal accounts are rows.

## 5. Snowflake deploy and teardown

### 5.1 Idempotency fixes in the existing scripts

| File | Problem on rerun | Fix |
|---|---|---|
| `13` | `CREATE OR REPLACE TABLE` on `LOAD_LOG`, `MONITOR_LOG` erases the logs; the loader then loads a date again and **duplicates RAW rows** | `CREATE TABLE IF NOT EXISTS` |
| `17` | `CREATE OR REPLACE TASK` leaves the tasks suspended | keep `OR REPLACE`, end with `ALTER TASK ... RESUME` |
| `00` | `CREATE OR REPLACE SECRET` overwrites the token with the placeholder | token from `{{ GITHUB_TOKEN }}`, `CREATE SECRET IF NOT EXISTS` then `ALTER SECRET ... SET PASSWORD` |
| `02` | an existing user keeps its old key; placeholder text in the file | key from `{{ DBT_USER_PUBLIC_KEY }}`, `ALTER USER ... SET RSA_PUBLIC_KEY` after the create |
| `03` | `ALTER TAG ... SET MASKING POLICY` may fail on the second run (not verified) | test on the account; wrap with `UNSET` first if it fails |

The scripts `01`, `11`, `12`, `14`, `21`, `31` already use `IF NOT EXISTS`.

### 5.2 Runner: `scripts/snowflake_deploy.py`

- Library: `snowflake-connector-python` (already installed with `dbt-snowflake`).
- Runs `snowflake/NN_*.sql` in numeric order, each file through `execute_stream` (handles `$$` blocks). `masking_test/` is never run; `web_monitor/` only with `--with web`.
- Placeholders `{{ VAR }}` in the SQL are replaced from environment variables.
- **One input phase, before anything runs.** The runner first works out every value the chosen options need (variables, the confirmation for a destructive flag), then collects all of them in a single pass, before it connects and before it runs any SQL. Nothing is asked later, during the run.
  - A variable already set in the environment is not asked for a value. The runner asks once whether to replace it: `SNOWFLAKE_ACCOUNT is already set. Re-enter it? [y/N]`. Enter or `N` keeps the current value; `y` treats it as unset, so it joins the numbered questions below. These y/N questions come first, one per preset variable, before the numbered list. A preset secret is never printed (the prompt shows only that it is set), and a non-secret is shown so the user can judge whether to keep it.
  - After the y/N round the runner prints how many values it will ask, e.g. `Need 5 values (2 kept from the environment).`, then numbers each question `[1/5]`, `[2/5]`, ... with the variable name and what it is. The total counts the unset variables plus those the user chose to re-enter, so the user knows up front how many answers are needed.
  - A missing one is asked once, in order; secrets (passphrase, token) are read without echo (`getpass`); an empty answer is rejected and asked again.
  - Answers live in memory only. They are never written to a file, never printed and never put in a log; the plan that is printed shows secrets as `****`.
  - Without a terminal (CI, a pipe) nothing can be asked: preset variables are kept as they are (no y/N), and if any is missing the runner prints the full list of missing names and exits with code 2 without connecting.
  - After the input phase the runner prints the plan (files, order, flags, account name) and starts at once. There is no second prompt.
  - There is no silent skipping; a step is left out only when asked with `--skip <NN>`.
- Stops at the first error and prints the file and statement.
- `--dry-run`: prints the plan and the variable check, never connects.
- `--selftest`: deploy twice, then compare the RAW row counts, the `LOAD_LOG` count and the object list; any difference fails.

### 5.3 Variables

Each value can be preset in the environment (so a run needs no questions) or is asked once in the input phase of 5.2. The names below are the environment variable names.

| Variable | Needed for |
|---|---|
| `SNOWFLAKE_ACCOUNT` | every run |
| `SNOWFLAKE_ADMIN_USER` | every run |
| `SNOWFLAKE_ADMIN_PRIVATE_KEY_PATH` | every run |
| `SNOWFLAKE_ADMIN_PRIVATE_KEY_PASSPHRASE` | every run |
| `DBT_USER_PUBLIC_KEY` | `--deploy` (script `02`) |
| `GITHUB_TOKEN` | `--deploy` (script `00`), unless `--skip 00` |
| `WEB_USER_PUBLIC_KEY` | only `--with web` |

The admin user must be able to use `ACCOUNTADMIN`, `SECURITYADMIN` and `SYSADMIN`. The runner runs on Tuan's machine only, never in GitHub Actions.

### 5.4 Teardown

| Flag | Effect |
|---|---|
| `--reset-data` | `TRUNCATE` the 4 RAW tables, `LOAD_LOG`, `MONITOR_LOG` (keeps `LOAD_JOB_CONFIG`); recreate `TRANSACTIONS_STREAM`; `DROP SCHEMA` of staging and silver (the deploy recreates them with their grants) |
| `--drop-all` | drop the databases `PRD_RAW`, `PRD_STAGING`, `PRD_SILVER`, `PRD_GOVERNANCE`, `PRD_PLATFORM`, the warehouses `DBT_WH`, `LOAD_WH`, `WEB_WH`, and the project roles and users |

- The object lists are written out in `snowflake/90_reset_data.sql` and `snowflake/99_drop_all.sql`. Numbers from 90 up are never picked by the plain deploy.
- `GCS_RAW_INT` is never dropped: recreating it gives Snowflake a new GCP service account and the IAM binding (script `14`, step 3) would have to be redone.
- Both flags need the account name typed as a confirmation. It is part of the input phase of 5.2 (`--confirm <account name>` presets it, otherwise it is asked there, once). A wrong or empty answer aborts before any connection; with `--dry-run` the runner only prints what it would delete.

### 5.5 `--load-initial <date>`

Calls `OPS.LOAD_DATASET` for the four jobs, after the deploy, for the given date. Fails if the marker of a dataset is not in GCS.

## 6. Reset flow

```
scripts/reset_environment.sh --confirm      # GCS (core_banking, _generator_state) + data/generated, regenerate initial, upload
python scripts/snowflake_deploy.py --reset-data --deploy --load-initial 2026-10-01 --confirm <account>
GitHub Actions: daily-dbt with date = 2026-10-01
```

`reset_environment.sh` also deletes the old `data/initial/**` files first (their names carry the row count). Neither command is run by Claude unless Tuan asks.

## 7. What the gold layer will need from this work (gold itself is pending)

- `fact_transaction` complete and balanced, with the opening balance as a posting, so a balance history can be computed from it alone.
- `dim_account.is_internal` to keep bank accounts out of customer marts.
- Gold marts will tell deposit products from credit products with a seed `account_product_group` (`CHECKING`, `SAVINGS` to `DEPOSIT`; `LOAN` to `CREDIT`).

## 8. Out of scope

Gold marts; cards; principal and interest split on loans; intraday balance; backfill of 2026-10-02 onward; multi-currency.

## 9. Not verified yet

- Whether `ALTER TAG ... SET MASKING POLICY` fails on a second run. Script `03` now attaches a policy only when `POLICY_REFERENCES` does not list it, which has not been run on the account.
- Whether dropping `PRD_PLATFORM` before `GITHUB_API_INT` in `99_drop_all.sql` is accepted by Snowflake (the integration references the secret).
- The result of `--selftest` on the real account (needs Tuan's credentials).
- The dbt changes (`is_internal`, `legs_balance`, the new accepted values) have not been run: dbt is not available on this machine. The YAML parses.

Settled during implementation: every generated posting is inside the life of its account (checked by `check_feed.py` on 30 generated days); nothing consumes `TRANSACTIONS_STREAM`, so recreating it in `90_reset_data.sql` is harmless.
