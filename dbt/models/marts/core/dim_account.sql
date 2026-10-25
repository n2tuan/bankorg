-- Account dimension, SCD Type 2: one row per version of an account (from snp_accounts).
-- current_balance is left out: the snapshot does not track it, so a version would hold a stale balance.
-- The bank's own accounts (CASH, INTEREST_EXPENSE, FEE_INCOME) are in here too, flagged with is_internal and
-- without a customer: they are the other side of deposits, withdrawals, interest, fees and opening balances.
select
    dbt_scd_id          as account_key,
    account_id,
    customer_id,
    account_number,
    account_type,
    account_type in ('CASH', 'INTEREST_EXPENSE', 'FEE_INCOME') as is_internal,
    account_status,
    currency,
    credit_limit,
    interest_rate,
    branch_code,
    open_date,
    close_date,
    dbt_valid_from      as valid_from,
    dbt_valid_to        as valid_to,
    dbt_valid_to is null as is_current
from {{ ref('snp_accounts') }}
