# Gold layer (MVP): design

- Date: 2026-10-26
- Status: Approved by Tuan on 2026-10-26; implemented in the repo (code, tests, workflow, ADRs 0005 and 0006). Run on Snowflake; `branch_performance` and `customer_360` added later (ADR 0006).
- Scope: the first two business marts and the balance facts they need. `branch_performance` and `customer_360` are left for later.
- Builds on: ADR 0001 (SCD2 snapshot), 0002 (incremental merge), 0003 (posting-leg grain), 0004 (double entry, balance = sum(CR) - sum(DR)).

## 1. Goal

1. Give users a daily view of **balances** and of **transaction activity** by day, branch and product group, built only from `PRD_SILVER`.
2. Rebuild a correct **balance history** from `fact_transaction` alone, so a late, changed or deleted transaction fixes every balance after it.
3. Keep the pipeline idempotent: a rerun gives the same tables.

## 2. Decisions (settled with Tuan)

| Decision | Detail |
|---|---|
| MVP marts | `ACCOUNT.daily_account_balance` and `TRANSACTION.daily_transaction_summary`. |
| Where facts live | The two balance facts sit in `PRD_SILVER.CORE`; gold holds only aggregated marts. |
| Gold database | New `PRD_GOLD`, one schema per business domain: `ACCOUNT`, `TRANSACTION`; later `BRANCH`, `CUSTOMER`. |
| Rebuild strategy | Both balance facts are incremental and recompute **only the accounts affected** by a new, changed or deleted posting. |
| Naming | `fact_account_balance_hist` and `fact_account_balance_daily` (prefix `fact_`, singular, like `fact_transaction`). Gold marts keep the names above. |
| No intraday balance | The balance is an end-of-day figure. |
| No backfill | History starts from the initial load; nothing is loaded for earlier dates. |
| Product groups | A dbt seed maps account type to DEPOSIT, CREDIT or INTERNAL, so a loan never nets against a deposit. |

## 3. Data flow

```
stg_core_banking__transactions
        │
        ▼
fact_transaction (existing)
        │  POSTED, not deleted
        ▼
fact_account_balance_hist ──► fact_account_balance_daily ──► PRD_GOLD.ACCOUNT.daily_account_balance
                                                              ▲
dim_account + seed account_product_group ─────────────────────┤
fact_transaction + dim_account + seed ───────────────────────► PRD_GOLD.TRANSACTION.daily_transaction_summary
```

Staging and `fact_transaction` do not change. Gold reads only from silver.

## 4. Models

### 4.1 `fact_account_balance_hist` (silver CORE, incremental)

- Grain: one posting of an account, `(transaction_id, leg_no, direction)`. Only `POSTED` postings that are not deleted.
- Columns: `account_id`, `transaction_id`, `leg_no`, `direction`, `transaction_type`, `transaction_ts`, `transaction_date`, `signed_amount` (CR positive, DR negative), `balance_after`, `loaded_at`.
- `balance_after` = running sum of `signed_amount` per account, ordered by `transaction_ts`, `transaction_id`, `leg_no`, `direction`.
- Incremental: strategy `delete+insert`, `unique_key = account_id`. The affected accounts are those with a `fact_transaction` row whose `loaded_at` is at or after the watermark minus `transaction_lookback_hours` (same variable and default of 24 as `fact_transaction`). Their whole history is recomputed. Deleted and failed postings are left out, so an account whose only change is a delete is still selected and loses the row.
- The calculation lives in a macro, shared with the full-rebuild test (section 6).

### 4.2 `fact_account_balance_daily` (silver CORE, incremental)

- Grain: `(account_id, balance_date)`. One row per day from the date of the first posting (the opening balance) to the snapshot date (variable, default yesterday in Vietnam time, as in the workflow). A closed account stops on its close date, with balance 0.
- Columns: `account_id`, `balance_date`, `closing_balance`, `day_inflow` (sum of CR), `day_outflow` (sum of DR).
- A day without postings carries the previous `closing_balance`, with inflow and outflow 0.
- Incremental, strategy `delete+insert`, `unique_key = (account_id, balance_date)`. Each run does two independent things from `fact_account_balance_hist`:
  1. append the new dates for every open account;
  2. rewrite the full history of the affected accounts, chosen with the same rule as in 4.1 (a `fact_transaction` row with `loaded_at` at or after the watermark minus the lookback), so both facts always pick the same accounts.

### 4.3 Seed `account_product_group`

Columns `account_type`, `product_group`: SAVINGS and CHECKING → DEPOSIT; LOAN → CREDIT; CASH, INTEREST_EXPENSE, FEE_INCOME → INTERNAL. Built into `PRD_SILVER.CORE`.

### 4.4 `ACCOUNT.daily_account_balance` (gold, table)

- Grain: `(balance_date, branch_code, product_group)`.
- Columns: `account_count`, `total_closing_balance`, `total_inflow`, `total_outflow`.
- Internal accounts are left out. CREDIT is negative (outstanding debt), DEPOSIT positive; the two groups are never added together.
- `branch_code` comes from the **current** version of `dim_account`. `valid_from` of the snapshot is the time the snapshot saw a change, not a business date, so a point-in-time join would be wrong. Consequence: if an account changes branch, its whole history moves to the new branch. Recorded in ADR 0006.

### 4.5 `TRANSACTION.daily_transaction_summary` (gold, table)

- Grain: `(transaction_date, branch_code, product_group, transaction_type)`.
- Columns: `posted_count`, `failed_count`, `posted_amount`.
- Each side that posts to a customer account counts once; a transfer between two customers is one `TRANSFER_OUT` row on the sender's side and one `TRANSFER_IN` row on the receiver's. Internal accounts and deleted postings are left out.
- Same current-version `branch_code` rule as 4.4.

## 5. Infrastructure and project changes

- `snowflake/41_create_gold_db.sql`: `PRD_GOLD`, schemas `ACCOUNT` and `TRANSACTION`, grants to `DBT_ROLE` like `31_create_silver_db.sql`.
- `dbt_project.yml`: `marts.account` → `PRD_GOLD.ACCOUNT` and `marts.transaction` → `PRD_GOLD.TRANSACTION`, materialized as table. Gold has no PII column, so the masking post-hook is not applied. A branch-based row access policy is part of the later security work.
- `snowflake/99_drop_all.sql`, `snowflake/90_reset_data.sql` (drop the gold schemas) and `PROJECT_DATABASES` in `scripts/snowflake_deploy.py` are updated to include `PRD_GOLD`.
- `daily-dbt-staging.yml`, job `snapshots-and-marts`: `path:models/marts` already selects the gold folders and dbt orders models by `ref()`. Only `path:seeds` is added to the selector.

## 6. Tests

- Both balance facts: `unique_combination_of_columns`, `not_null`, `relationships` to `dim_account`.
- **Balance reconciliation:** the last `balance_after` of an account equals `sum(CR) - sum(DR)` of its POSTED, not deleted postings in `fact_transaction`, and equals `current_balance` of the accounts feed (the control value of ADR 0004).
- **Incremental equals full rebuild:** a singular test recomputes `hist` from scratch with the shared macro and compares it to the table with `EXCEPT` in both directions.
- **Daily:** no missing day between the first posting and the end date; the last day equals the last `balance_after` in `hist`; DEPOSIT never below 0 and CREDIT never above 0.
- **Unit tests:** a late transaction changes `balance_after` of the postings after it; a deleted posting is left out; an incremental run selects only affected accounts; a day without postings carries the previous balance.
- **Gold:** `total_closing_balance` per day equals the sum of `fact_account_balance_daily` over customer accounts; `product_group` accepts only DEPOSIT and CREDIT.

## 7. Errors and limits

- `delete+insert` per account is idempotent: a rerun changes nothing. If `hist` fails, dbt skips `daily` and the marts.
- A transaction that arrives later than the lookback window does not select its account. A `dbt run --full-refresh` of the two balance facts repairs it. Recorded as a known limit in ADR 0005.
- The balance of an account that has no posting at all (not even an opening balance) does not exist; the feed checks (ADR 0004) already forbid this.

## 8. ADRs to write with the implementation

- **0005**: balance facts recomputed per affected account (pattern, lookback limit, full-refresh repair).
- **0006**: gold structure: facts in silver, aggregated marts in gold, schema per domain, current-version `branch_code`, `fact_` naming. It also takes over the naming and schema rules still pending from 2026-10-22.

## 9. Out of scope

`branch_performance`, `customer_360`, intraday balances, backfill, the branch row access policy, loan interest accrual, a BI or web layer.
