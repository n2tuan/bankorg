-- The last balance from the postings equals CURRENT_BALANCE of the latest accounts feed (control value, ADR 0004).
-- An account with no posting counts as 0.
with last_balance as (

    select account_id, balance_after
    from {{ ref('fact_account_balance_hist') }}
    qualify row_number() over (
        partition by account_id order by transaction_ts desc, transaction_id desc, leg_no desc, direction desc
    ) = 1

)

select a.account_id, a.current_balance as feed_balance, l.balance_after as postings_balance
from {{ ref('stg_core_banking__accounts') }} a
left join last_balance l using (account_id)
where coalesce(l.balance_after, 0) != a.current_balance
