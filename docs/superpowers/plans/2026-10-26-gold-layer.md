# Gold layer (MVP) Implementation Plan

> Spec: [2026-10-26-gold-layer-design.md](../specs/2026-10-26-gold-layer-design.md). Write the code in the order below; each task ends with a check and, when Tuan says so, a commit.
> Rules from the project: no credentials in the repo, numbered SQL, small steps, and the agent never runs a destructive script or a dbt run against Snowflake itself: steps marked **Tuan runs** are handed over as a command.

**Goal:** add `fact_account_balance_hist` and `fact_account_balance_daily` to `PRD_SILVER.CORE`, and the marts `PRD_GOLD.ACCOUNT.daily_account_balance` and `PRD_GOLD.TRANSACTION.daily_transaction_summary`.

**Tech:** dbt (Snowflake adapter, `dbt_utils` already in `packages.yml`), Snowflake SQL, GitHub Actions.

**Assumptions to check while implementing** (found in the code, 2026-10-26):
- `fact_transaction` has `transaction_status`, `is_deleted`, `loaded_at`, `transaction_date`, `amount` (always positive), `direction`.
- `dim_account` has `is_current`, `branch_code`, `account_type`, `is_internal`.
- `stg_core_banking__accounts` has `current_balance` and `close_date` (latest feed snapshot, one row per account).
- `snowflake_deploy.py` runs the numbered files below 90 in order, so `41_*.sql` is picked up without a change.

---

## Task 1: Snowflake objects for PRD_GOLD

**Files:** create `snowflake/41_create_gold_db.sql`; modify `snowflake/90_reset_data.sql`, `snowflake/99_drop_all.sql`, `scripts/snowflake_deploy.py` (line 43), `scripts/tests/test_snowflake_deploy.py` if it lists the databases.

- [ ] Create `snowflake/41_create_gold_db.sql`:

```sql
-- 41_create_gold_db.sql
-- Gold database: business marts built from the silver facts and dimensions, one schema per business domain
-- (same rule as PRD_SILVER.CORE: named after the domain, not a source). Names match dbt_project.yml exactly.
--   ACCOUNT     : daily_account_balance
--   TRANSACTION : daily_transaction_summary
-- Run after 02 (DBT_ROLE) and 31 (silver db).

USE ROLE SYSADMIN;

CREATE DATABASE IF NOT EXISTS PRD_GOLD;
CREATE SCHEMA IF NOT EXISTS PRD_GOLD.ACCOUNT;
CREATE SCHEMA IF NOT EXISTS PRD_GOLD.TRANSACTION;

-- dbt builds the marts as tables (and views, if a model is ever materialized as one) and owns what it creates.
GRANT USAGE ON DATABASE PRD_GOLD TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA PRD_GOLD.ACCOUNT TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA PRD_GOLD.TRANSACTION TO ROLE DBT_ROLE;

-- Check: should list ACCOUNT and TRANSACTION
SHOW SCHEMAS IN DATABASE PRD_GOLD;
```

- [ ] `snowflake/90_reset_data.sql`: next to the other dbt schema drops add `DROP SCHEMA IF EXISTS PRD_GOLD.ACCOUNT;` and `DROP SCHEMA IF EXISTS PRD_GOLD.TRANSACTION;`, and add `PRD_GOLD.ACCOUNT` / `PRD_GOLD.TRANSACTION` to the header comment list.
- [ ] `snowflake/99_drop_all.sql`: add `DROP DATABASE IF EXISTS PRD_GOLD;` after the `PRD_SILVER` line.
- [ ] `scripts/snowflake_deploy.py`: add `"PRD_GOLD"` to `PROJECT_DATABASES` after `"PRD_SILVER"`.
- [ ] Check: `cd /Users/tuannn/Documents/BankOrg && python -m pytest scripts/tests -q` passes. Fix any test that hard-codes the database list.
- [ ] **Tuan runs:** the deploy (`python scripts/snowflake_deploy.py`) so `PRD_GOLD` exists before the first dbt run.

## Task 2: dbt project config and the seed

**Files:** modify `dbt/dbt_project.yml`; create `dbt/seeds/account_product_group.csv`, `dbt/seeds/_seeds.yml`; move nothing.

- [ ] `dbt_project.yml`: under `models: bankorg: marts:` add, after `core`:

```yaml
      account:
        +materialized: table
        +database: PRD_GOLD
        +schema: ACCOUNT
      transaction:
        +materialized: table
        +database: PRD_GOLD
        +schema: TRANSACTION
```

  and a new top-level block (the seed is read by silver and gold, so it lives in CORE):

```yaml
seeds:
  bankorg:
    +database: PRD_SILVER
    +schema: CORE
```

  Gold has no PII column, so no `apply_pii_masking` post-hook.
- [ ] Create `dbt/seeds/account_product_group.csv`:

```csv
account_type,product_group
SAVINGS,DEPOSIT
CHECKING,DEPOSIT
LOAN,CREDIT
CASH,INTERNAL
INTEREST_EXPENSE,INTERNAL
FEE_INCOME,INTERNAL
```

- [ ] Create `dbt/seeds/_seeds.yml`:

```yaml
version: 2

seeds:
  - name: account_product_group
    description: Maps an account type to its product group, so a loan (CREDIT) never nets against a deposit (DEPOSIT). INTERNAL is the bank's own accounts.
    columns:
      - name: account_type
        data_tests:
          - unique
          - not_null
          - relationships:
              arguments:
                to: ref('dim_account')
                field: account_type
      - name: product_group
        data_tests:
          - not_null
          - accepted_values:
              arguments:
                values: ["DEPOSIT", "CREDIT", "INTERNAL"]
```

  If `relationships` from a seed to a column that is not unique in `dim_account` is rejected, drop that one test: the unique and accepted_values tests are enough.
- [ ] Check: `cd dbt && dbt parse --target prod` shows no config error (**Tuan runs**, needs the profile).

## Task 3: `fact_account_balance_hist`

**Files:** create `dbt/macros/account_balance_hist.sql`, `dbt/models/marts/core/fact_account_balance_hist.sql`, `dbt/tests/singular/fact_account_balance_hist_matches_full_rebuild.sql`, `dbt/tests/singular/fact_account_balance_hist_matches_postings.sql`, `dbt/tests/singular/fact_account_balance_hist_matches_feed.sql`; modify `dbt/models/marts/core/_core__models.yml`.

- [ ] Macro `dbt/macros/account_balance_hist.sql` (the calculation, shared by the model and the full-rebuild test):

```sql
{#- Balance history of an account (ADR 0004): one row per POSTED, not deleted posting of fact_transaction,
    with the running balance after it. Balance = sum(CR) - sum(DR), so signed_amount is +amount on CR, -amount on DR.
    `account_filter` is a SQL condition on account_id; the default recomputes every account. -#}
{% macro account_balance_hist(account_filter='true') %}
select
    account_id,
    transaction_id,
    leg_no,
    direction,
    transaction_type,
    transaction_ts,
    transaction_date,
    iff(direction = 'CR', amount, -amount) as signed_amount,
    sum(iff(direction = 'CR', amount, -amount)) over (
        partition by account_id
        order by transaction_ts, transaction_id, leg_no, direction
        rows between unbounded preceding and current row
    )                                      as balance_after,
    loaded_at
from {{ ref('fact_transaction') }}
where transaction_status = 'POSTED'
    and not is_deleted
    and {{ account_filter }}
{% endmacro %}
```

- [ ] Model `fact_account_balance_hist.sql`:

```sql
{{
    config(
        materialized='incremental',
        incremental_strategy='delete+insert',
        unique_key='account_id',
        on_schema_change='append_new_columns'
    )
}}

-- Balance history: one row per POSTED, not deleted posting of an account, with the balance after it.
-- Incremental per affected account (ADR 0005): an account with a fact_transaction row loaded at or after the
-- watermark (minus `transaction_lookback_hours`, default 24, like fact_transaction) is recomputed from its first
-- posting and its old rows are replaced, because a late, changed or deleted posting moves every later balance.
-- A full refresh rebuilds all accounts.
{% if is_incremental() %}
    {% set affected %}
        account_id in (
            select distinct account_id
            from {{ ref('fact_transaction') }}
            where loaded_at >= (
                select dateadd(hour, -{{ var('transaction_lookback_hours', 24) }}, max(loaded_at))
                from {{ this }}
            )
        )
    {% endset %}
    {{ account_balance_hist(affected) }}
{% else %}
    {{ account_balance_hist() }}
{% endif %}
```

  Known edge, to record in ADR 0005: an account whose last remaining posting becomes deleted or failed has no new row, so `delete+insert` does not remove its old row; the full-rebuild test catches it.
- [ ] Singular test `fact_account_balance_hist_matches_full_rebuild.sql` (incremental result must equal a from-scratch calculation):

```sql
-- The incremental table must equal a full recomputation; fails with the rows that differ (either side).
with rebuilt as ({{ account_balance_hist() }}),

stored as (select * from {{ ref('fact_account_balance_hist') }})

select 'missing_in_table' as problem, * from (select * from rebuilt except select * from stored)
union all
select 'extra_in_table' as problem, * from (select * from stored except select * from rebuilt)
```

  Column order of `stored` must match the macro (create the model from the macro so it does).
- [ ] Singular test `fact_account_balance_hist_matches_postings.sql`:

```sql
-- The last balance of an account equals sum(CR) - sum(DR) of its POSTED, not deleted postings.
with last_balance as (
    select account_id, balance_after
    from {{ ref('fact_account_balance_hist') }}
    qualify row_number() over (partition by account_id order by transaction_ts desc, transaction_id desc, leg_no desc, direction desc) = 1
),

expected as (
    select account_id, sum(iff(direction = 'CR', amount, -amount)) as balance
    from {{ ref('fact_transaction') }}
    where transaction_status = 'POSTED' and not is_deleted
    group by account_id
)

select e.account_id, e.balance, l.balance_after
from expected e
left join last_balance l using (account_id)
where l.balance_after is distinct from e.balance
```

- [ ] Singular test `fact_account_balance_hist_matches_feed.sql` (control value of ADR 0004; if it fails on real data because the feed and the transactions are one day apart, set `{{ config(severity='warn') }}` and note it in the ADR):

```sql
-- The last balance from the postings equals CURRENT_BALANCE of the latest accounts feed (control value, ADR 0004).
with last_balance as (
    select account_id, balance_after
    from {{ ref('fact_account_balance_hist') }}
    qualify row_number() over (partition by account_id order by transaction_ts desc, transaction_id desc, leg_no desc, direction desc) = 1
)

select a.account_id, a.current_balance as feed_balance, l.balance_after as postings_balance
from {{ ref('stg_core_banking__accounts') }} a
left join last_balance l using (account_id)
where coalesce(l.balance_after, 0) != a.current_balance
```

- [ ] Add to `_core__models.yml` (model entry after `fact_transaction`, unit tests at the end of `unit_tests:`):

```yaml
  - name: fact_account_balance_hist
    description: >
      One row per POSTED, not deleted posting of an account, with the balance after it (balance = sum(CR) - sum(DR),
      ADR 0004). Incremental per affected account (ADR 0005).
    data_tests:
      - dbt_utils.unique_combination_of_columns:
          arguments:
            combination_of_columns: [transaction_id, leg_no, direction]
    columns:
      - name: account_id
        description: Account the posting belongs to.
        data_tests:
          - not_null
          - relationships:
              arguments:
                to: ref('dim_account')
                field: account_id
      - name: signed_amount
        description: Amount with the sign of the account's balance: positive on CR, negative on DR.
        data_tests:
          - not_null
      - name: balance_after
        description: Balance of the account right after this posting.
        data_tests:
          - not_null
      - name: loaded_at
        description: Load time of the change event this posting comes from; the watermark of the incremental run.
        data_tests:
          - not_null
```

```yaml
  - name: fact_account_balance_hist_first_run_runs_the_balance
    description: A first run adds each posting to the balance of its account, in time order; a failed or deleted posting is left out.
    model: fact_account_balance_hist
    overrides:
      macros:
        is_incremental: false
    given:
      - input: ref('fact_transaction')
        rows:
          - {transaction_id: T1, leg_no: 1, direction: CR, account_id: A1, transaction_type: OPENING_BALANCE, amount: 100, transaction_status: POSTED, is_deleted: false, transaction_ts: 2026-10-01 00:00:00, transaction_date: 2026-10-01, loaded_at: 2026-10-02 05:00:00}
          - {transaction_id: T2, leg_no: 1, direction: DR, account_id: A1, transaction_type: WITHDRAWAL, amount: 30, transaction_status: POSTED, is_deleted: false, transaction_ts: 2026-10-02 09:00:00, transaction_date: 2026-10-02, loaded_at: 2026-10-03 05:00:00}
          - {transaction_id: T3, leg_no: 1, direction: DR, account_id: A1, transaction_type: WITHDRAWAL, amount: 500, transaction_status: FAILED, is_deleted: false, transaction_ts: 2026-10-02 10:00:00, transaction_date: 2026-10-02, loaded_at: 2026-10-03 05:00:00}
          - {transaction_id: T4, leg_no: 1, direction: DR, account_id: A1, transaction_type: WITHDRAWAL, amount: 7, transaction_status: POSTED, is_deleted: true, transaction_ts: 2026-10-02 11:00:00, transaction_date: 2026-10-02, loaded_at: 2026-10-03 05:00:00}
    expect:
      rows:
        - {transaction_id: T1, signed_amount: 100, balance_after: 100}
        - {transaction_id: T2, signed_amount: -30, balance_after: 70}

  - name: fact_account_balance_hist_late_posting_moves_later_balances
    description: A posting that arrives late but happened earlier changes balance_after of every posting after it, for its account only.
    model: fact_account_balance_hist
    overrides:
      macros:
        is_incremental: true
      vars:
        transaction_lookback_hours: 0
    given:
      - input: ref('fact_transaction')
        rows:
          - {transaction_id: T1, leg_no: 1, direction: CR, account_id: A1, transaction_type: OPENING_BALANCE, amount: 100, transaction_status: POSTED, is_deleted: false, transaction_ts: 2026-10-01 00:00:00, transaction_date: 2026-10-01, loaded_at: 2026-10-02 05:00:00}
          - {transaction_id: T2, leg_no: 1, direction: DR, account_id: A1, transaction_type: WITHDRAWAL, amount: 30, transaction_status: POSTED, is_deleted: false, transaction_ts: 2026-10-03 09:00:00, transaction_date: 2026-10-03, loaded_at: 2026-10-04 05:00:00}
          - {transaction_id: T5, leg_no: 1, direction: CR, account_id: A1, transaction_type: DEPOSIT, amount: 50, transaction_status: POSTED, is_deleted: false, transaction_ts: 2026-10-02 09:00:00, transaction_date: 2026-10-02, loaded_at: 2026-10-05 05:00:00}
          - {transaction_id: T6, leg_no: 1, direction: CR, account_id: A2, transaction_type: OPENING_BALANCE, amount: 10, transaction_status: POSTED, is_deleted: false, transaction_ts: 2026-10-01 00:00:00, transaction_date: 2026-10-01, loaded_at: 2026-10-02 05:00:00}
      - input: this
        rows:
          - {account_id: A1, transaction_id: T2, loaded_at: 2026-10-04 05:00:00}
          - {account_id: A2, transaction_id: T6, loaded_at: 2026-10-02 05:00:00}
    expect:
      rows:
        - {account_id: A1, transaction_id: T1, balance_after: 100}
        - {account_id: A1, transaction_id: T5, balance_after: 150}
        - {account_id: A1, transaction_id: T2, balance_after: 120}
```

  (A2 is not in the expected rows: its postings were loaded before the watermark, so it is not recomputed.)
- [ ] Check (**Tuan runs**): `cd dbt && dbt build --target prod --select fact_account_balance_hist account_product_group` then, after a second run, `dbt test --select fact_account_balance_hist` (the full-rebuild test must pass on the incremental run too).

## Task 4: `fact_account_balance_daily`

**Files:** create `dbt/models/marts/core/fact_account_balance_daily.sql`, `dbt/tests/singular/fact_account_balance_daily_has_no_gap.sql`, `dbt/tests/singular/fact_account_balance_daily_matches_hist.sql`, `dbt/tests/singular/fact_account_balance_daily_sign_by_product_group.sql`; modify `_core__models.yml`.

- [ ] Model:

```sql
{{
    config(
        materialized='incremental',
        incremental_strategy='delete+insert',
        unique_key=['account_id', 'balance_date'],
        on_schema_change='append_new_columns'
    )
}}

-- End-of-day balance: one row per account and day, from the day of the first posting to the snapshot date
-- (a closed account stops on its close date). A day without postings carries the previous balance.
-- Incremental (ADR 0005), two independent things per run, both read from fact_account_balance_hist:
--   1. the new days (after the last day in the table) for every account;
--   2. the whole history of the affected accounts, chosen like in fact_account_balance_hist.
-- The full spine is rebuilt in the query and filtered at the end; the data is small.
{% set snapshot_date = var('snapshot_date', "dateadd(day, -1, convert_timezone('Asia/Ho_Chi_Minh', current_timestamp)::date)") %}

with movements as (

    select
        account_id,
        transaction_date                                   as balance_date,
        sum(iff(signed_amount > 0, signed_amount, 0))      as day_inflow,
        sum(iff(signed_amount < 0, -signed_amount, 0))     as day_outflow,
        max_by(balance_after, array_construct(transaction_ts, transaction_id, leg_no, direction)) as day_close
    from {{ ref('fact_account_balance_hist') }}
    group by account_id, transaction_date

),

bounds as (

    select
        m.account_id,
        min(m.balance_date)                                          as first_date,
        least(coalesce(any_value(a.close_date), {{ snapshot_date }}), {{ snapshot_date }}) as last_date
    from movements m
    left join {{ ref('dim_account') }} a on a.account_id = m.account_id and a.is_current
    group by m.account_id

),

spine as (

    select b.account_id, dateadd(day, g.n, b.first_date) as balance_date
    from bounds b
    join (select row_number() over (order by seq4()) - 1 as n from table(generator(rowcount => 5000))) g
        on dateadd(day, g.n, b.first_date) <= b.last_date

),

filled as (

    select
        s.account_id,
        s.balance_date,
        last_value(m.day_close ignore nulls) over (
            partition by s.account_id order by s.balance_date rows between unbounded preceding and current row
        )                                  as closing_balance,
        coalesce(m.day_inflow, 0)          as day_inflow,
        coalesce(m.day_outflow, 0)         as day_outflow
    from spine s
    left join movements m on m.account_id = s.account_id and m.balance_date = s.balance_date

)

select account_id, balance_date, closing_balance, day_inflow, day_outflow
from filled
{% if is_incremental() %}
where balance_date > (select max(balance_date) from {{ this }})
    or account_id in (
        select distinct account_id
        from {{ ref('fact_transaction') }}
        where loaded_at >= (
            select dateadd(hour, -{{ var('transaction_lookback_hours', 24) }}, max(loaded_at))
            from {{ ref('fact_account_balance_hist') }}
        )
    )
{% endif %}
```

  Notes for the implementer: `max_by` with an array key may not be accepted in the order you expect; if it fails, replace it with a `qualify row_number() ... = 1` subquery on `fact_account_balance_hist`. The watermark is read from `fact_account_balance_hist` because it was just updated in the same run; if `hist` and `daily` ever pick different accounts, the full-rebuild test below finds it. Do not pass `snapshot_date` as a quoted string to `var(...)` in the workflow without a cast: the default is an expression, the workflow value is a date literal (Task 6 casts it).
- [ ] Singular test `fact_account_balance_daily_has_no_gap.sql`:

```sql
-- One row per day between the first and last day of an account.
select account_id, count(*) as days, datediff(day, min(balance_date), max(balance_date)) + 1 as expected_days
from {{ ref('fact_account_balance_daily') }}
group by account_id
having count(*) != datediff(day, min(balance_date), max(balance_date)) + 1
```

- [ ] Singular test `fact_account_balance_daily_matches_hist.sql` (the last day equals the last balance in `hist`; and the incremental table equals a full recomputation is covered by running `dbt run --full-refresh` once and comparing, see Task 8):

```sql
with last_daily as (
    select account_id, closing_balance
    from {{ ref('fact_account_balance_daily') }}
    qualify row_number() over (partition by account_id order by balance_date desc) = 1
),

last_hist as (
    select account_id, balance_after
    from {{ ref('fact_account_balance_hist') }}
    qualify row_number() over (partition by account_id order by transaction_ts desc, transaction_id desc, leg_no desc, direction desc) = 1
)

select d.account_id, d.closing_balance, h.balance_after
from last_daily d
join last_hist h using (account_id)
where d.closing_balance != h.balance_after
```

- [ ] Singular test `fact_account_balance_daily_sign_by_product_group.sql`:

```sql
-- A deposit account is never below 0 and a loan is never above 0 (ADR 0004).
select d.account_id, d.balance_date, d.closing_balance, g.product_group
from {{ ref('fact_account_balance_daily') }} d
join {{ ref('dim_account') }} a on a.account_id = d.account_id and a.is_current
join {{ ref('account_product_group') }} g on g.account_type = a.account_type
where (g.product_group = 'DEPOSIT' and d.closing_balance < 0)
    or (g.product_group = 'CREDIT' and d.closing_balance > 0)
```

- [ ] `_core__models.yml`: model entry `fact_account_balance_daily` (description from the model header; `unique_combination_of_columns [account_id, balance_date]`; `not_null` on `account_id`, `balance_date`, `closing_balance`, `day_inflow`, `day_outflow`; `relationships` of `account_id` to `dim_account`), and this unit test:

```yaml
  - name: fact_account_balance_daily_carries_the_balance_over_quiet_days
    description: A day without postings keeps the previous closing balance with zero inflow and outflow.
    model: fact_account_balance_daily
    overrides:
      macros:
        is_incremental: false
      vars:
        snapshot_date: "2026-10-04"
    given:
      - input: ref('fact_account_balance_hist')
        rows:
          - {account_id: A1, transaction_id: T1, leg_no: 1, direction: CR, transaction_ts: 2026-10-01 00:00:00, transaction_date: 2026-10-01, signed_amount: 100, balance_after: 100}
          - {account_id: A1, transaction_id: T2, leg_no: 1, direction: DR, transaction_ts: 2026-10-03 09:00:00, transaction_date: 2026-10-03, signed_amount: -30, balance_after: 70}
      - input: ref('dim_account')
        rows:
          - {account_id: A1, is_current: true, close_date: null}
    expect:
      rows:
        - {account_id: A1, balance_date: 2026-10-01, closing_balance: 100, day_inflow: 100, day_outflow: 0}
        - {account_id: A1, balance_date: 2026-10-02, closing_balance: 100, day_inflow: 0, day_outflow: 0}
        - {account_id: A1, balance_date: 2026-10-03, closing_balance: 70, day_inflow: 0, day_outflow: 30}
        - {account_id: A1, balance_date: 2026-10-04, closing_balance: 70, day_inflow: 0, day_outflow: 0}
```

  The `snapshot_date` var in the unit test is a string date; in the model use `to_date('{{ ... }}')` when the var is set. Implement it as: `{% set snapshot_date = "to_date('" ~ var('snapshot_date') ~ "')" if var('snapshot_date', none) else "dateadd(...)" %}` and use that in the two places.
- [ ] Check (**Tuan runs**): `dbt build --target prod --select fact_account_balance_hist fact_account_balance_daily`, run it a second time (no new data: row counts must not change), then `dbt run --full-refresh --select fact_account_balance_hist fact_account_balance_daily` and `dbt test` again: results must be identical.

## Task 5: the gold marts

**Files:** create `dbt/models/marts/account/daily_account_balance.sql`, `dbt/models/marts/account/_account__models.yml`, `dbt/models/marts/transaction/daily_transaction_summary.sql`, `dbt/models/marts/transaction/_transaction__models.yml`, `dbt/tests/singular/daily_account_balance_matches_daily.sql`.

- [ ] `daily_account_balance.sql`:

```sql
-- Daily balance by branch and product group, customer accounts only. A loan (CREDIT) is negative and a deposit
-- positive; the two groups are never added together. branch_code is the CURRENT version of the account
-- (the snapshot's valid_from is the time it saw a change, not a business date), so an account that moves
-- branch moves its whole history (ADR 0006).
select
    d.balance_date,
    a.branch_code,
    g.product_group,
    count(*)                    as account_count,
    sum(d.closing_balance)      as total_closing_balance,
    sum(d.day_inflow)           as total_inflow,
    sum(d.day_outflow)          as total_outflow
from {{ ref('fact_account_balance_daily') }} d
join {{ ref('dim_account') }} a on a.account_id = d.account_id and a.is_current
join {{ ref('account_product_group') }} g on g.account_type = a.account_type
where g.product_group != 'INTERNAL'
group by d.balance_date, a.branch_code, g.product_group
```

- [ ] `_account__models.yml`: description; `unique_combination_of_columns [balance_date, branch_code, product_group]`; `not_null` on every key and measure; `accepted_values` for `product_group` (`DEPOSIT`, `CREDIT`); `relationships` of `branch_code` to `dim_branch`.
- [ ] `daily_transaction_summary.sql`:

```sql
-- Daily transaction activity by branch, product group and type, customer accounts only. One row of
-- fact_transaction is one side of a posting leg, so a transfer between two customers counts once as
-- TRANSFER_OUT (sender's branch) and once as TRANSFER_IN (receiver's branch). Deleted postings are left out.
-- branch_code is the current version of the account (ADR 0006).
select
    f.transaction_date,
    a.branch_code,
    g.product_group,
    f.transaction_type,
    count_if(f.transaction_status = 'POSTED')                   as posted_count,
    count_if(f.transaction_status = 'FAILED')                   as failed_count,
    sum(iff(f.transaction_status = 'POSTED', f.amount, 0))      as posted_amount
from {{ ref('fact_transaction') }} f
join {{ ref('dim_account') }} a on a.account_id = f.account_id and a.is_current
join {{ ref('account_product_group') }} g on g.account_type = a.account_type
where not f.is_deleted
    and g.product_group != 'INTERNAL'
group by f.transaction_date, a.branch_code, g.product_group, f.transaction_type
```

- [ ] `_transaction__models.yml`: description; `unique_combination_of_columns [transaction_date, branch_code, product_group, transaction_type]`; `not_null` on keys and measures; `accepted_values` for `product_group` and `transaction_type` (the 7 types of `fact_transaction`); `relationships` of `branch_code` to `dim_branch`.
- [ ] Singular test `daily_account_balance_matches_daily.sql`:

```sql
-- Per day, the gold total equals the sum of the silver daily balances of the customer accounts.
with gold as (
    select balance_date, sum(total_closing_balance) as total from {{ ref('daily_account_balance') }} group by balance_date
),

silver as (
    select d.balance_date, sum(d.closing_balance) as total
    from {{ ref('fact_account_balance_daily') }} d
    join {{ ref('dim_account') }} a on a.account_id = d.account_id and a.is_current
    where not a.is_internal
    group by d.balance_date
)

select coalesce(g.balance_date, s.balance_date) as balance_date, g.total as gold_total, s.total as silver_total
from gold g
full join silver s on g.balance_date = s.balance_date
where g.total is distinct from s.total
```

- [ ] Check (**Tuan runs**): `dbt build --target prod --select path:models/marts`.

## Task 6: workflow

**Files:** modify `.github/workflows/daily-dbt-staging.yml` (job `snapshots-and-marts`).

- [ ] Add a step before `Build snapshots and marts`, with the same date rule as the staging job:

```yaml
      - name: Snapshot date
        env:
          INPUT_DATE: ${{ inputs.date }}
        run: echo "SNAPSHOT_DATE=${INPUT_DATE:-$(TZ=Asia/Ho_Chi_Minh date -d yesterday +%F)}" >> "$GITHUB_ENV"
```

- [ ] Change the build step to include the seed and pass the date:

```yaml
      # seed and SCD2 snapshots first (dbt orders by dependency), then dim_*, fact_* and the gold marts
      - name: Build snapshots, silver and gold
        run: >
          dbt build --target prod
          --select "path:snapshots path:seeds path:models/marts"
          --vars "{snapshot_date: '$SNAPSHOT_DATE'}"
          --exclude-resource-type unit_test
```

- [ ] Update the header comment of the file: the last job now builds the snapshots, the silver facts and the gold marts.
- [ ] Check: `python -c "import yaml,sys; yaml.safe_load(open('.github/workflows/daily-dbt-staging.yml'))"` loads; the first scheduled run after the merge is the real test (**Tuan runs** `workflow_dispatch` once).

## Task 7: ADRs and docs

**Files:** create `docs/adr/0005-balance-facts-recomputed-per-affected-account.md`, `docs/adr/0006-gold-layer-structure.md`; modify `README.md`, `docs/superpowers/specs/2026-10-26-gold-layer-design.md` (status line).

- [ ] ADR 0005 (same headings as 0004: Status, Date, Context, Decision, Consequences, Alternatives): the balance is a running sum, so one late, changed or deleted posting moves every later balance of its account and no other; recompute only the affected accounts (`delete+insert` on `account_id`), choose them with `loaded_at` and the lookback; `daily` appends new days for every account independently of corrections. Consequences: a posting later than the lookback needs `--full-refresh`; an account whose last posting becomes deleted keeps a stale row until a full refresh (caught by the full-rebuild test). Alternatives not chosen: full rebuild every run (simplest, but hides the pattern), a sparse daily table (no daily append, needs a date spine in gold).
- [ ] ADR 0006: facts in silver and aggregated marts in gold; `PRD_GOLD` with a schema per business domain (and the schema rule of 2026-10-22: source system in staging, business domain in marts and gold); `branch_code` from the current version and its consequence; naming `fact_` and singular for facts and dims, gold marts named for what a row summarises; no intraday balance, no backfill; `branch_performance` and `customer_360` later.
- [ ] `README.md`: add `PRD_GOLD` to the layer overview, the two marts, and `41_create_gold_db.sql` to the Snowflake script list.
- [ ] Spec status line: change to "Approved by Tuan on 2026-10-26; implemented in the repo, not yet run against Snowflake" once Tasks 1 to 6 are done.

## Task 8: first run on Snowflake (Tuan runs)

Hand these over one at a time, after Tuan has run the deploy (Task 1):

```bash
cd /Users/tuannn/Documents/BankOrg/dbt && dbt deps && dbt seed --target prod
```

```bash
cd /Users/tuannn/Documents/BankOrg/dbt && dbt build --target prod --select "path:models/marts" --vars "{snapshot_date: '2026-10-25'}"
```

- [ ] Both balance facts exist; `dbt test` is green, including the three reconciliation tests and the full-rebuild test.
- [ ] A second identical `dbt build` leaves every row count unchanged (idempotent rerun).
- [ ] `dbt run --full-refresh --select fact_account_balance_hist fact_account_balance_daily` then `dbt test` gives the same result.
- [ ] Inject one late posting in a copy of the feed (or update one `loaded_at` and `amount` in RAW on a dev schema), run the build, and check that only the affected account changed.

## Not in this plan

`branch_performance`, `customer_360`, the branch row access policy, intraday balances, backfill, and the documentation page on tuannn.com (a separate repo, written after Task 8 passes, from what was actually run).
