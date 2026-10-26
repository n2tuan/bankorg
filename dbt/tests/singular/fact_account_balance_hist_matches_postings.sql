-- The last balance of an account equals sum(CR) - sum(DR) of its POSTED, not deleted postings.
with last_balance as (

    select account_id, balance_after
    from {{ ref('fact_account_balance_hist') }}
    qualify row_number() over (
        partition by account_id order by transaction_ts desc, transaction_id desc, leg_no desc, direction desc
    ) = 1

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
