-- The last day of an account has the last balance of its balance history.
with last_daily as (

    select account_id, closing_balance
    from {{ ref('fact_account_balance_daily') }}
    qualify row_number() over (partition by account_id order by balance_date desc) = 1

),

last_hist as (

    select account_id, balance_after
    from {{ ref('fact_account_balance_hist') }}
    qualify row_number() over (
        partition by account_id order by transaction_ts desc, transaction_id desc, leg_no desc, direction desc
    ) = 1

)

select d.account_id, d.closing_balance, h.balance_after
from last_daily d
join last_hist h using (account_id)
where d.closing_balance != h.balance_after
