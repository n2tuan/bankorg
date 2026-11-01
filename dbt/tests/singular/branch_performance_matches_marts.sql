-- Per day, the branch mart adds up to the two other gold marts: balances to daily_account_balance, posted
-- amount and counts to daily_transaction_summary. Catches a branch dropped or counted twice by the full join.
with branch as (

    select
        report_date,
        sum(deposit_balance)    as deposit_balance,
        sum(loan_balance)       as loan_balance,
        sum(posted_count)       as posted_count,
        sum(failed_count)       as failed_count,
        sum(posted_amount)      as posted_amount
    from {{ ref('branch_performance') }}
    group by report_date

),

balance as (

    select
        balance_date,
        sum(iff(product_group = 'DEPOSIT', total_closing_balance, 0))   as deposit_balance,
        sum(iff(product_group = 'CREDIT', total_closing_balance, 0))    as loan_balance
    from {{ ref('daily_account_balance') }}
    group by balance_date

),

activity as (

    select
        transaction_date,
        sum(posted_count)       as posted_count,
        sum(failed_count)       as failed_count,
        sum(posted_amount)      as posted_amount
    from {{ ref('daily_transaction_summary') }}
    group by transaction_date

)

select b.report_date
from branch b
left join balance bal on bal.balance_date = b.report_date
left join activity act on act.transaction_date = b.report_date
where b.deposit_balance != coalesce(bal.deposit_balance, 0)
    or b.loan_balance != coalesce(bal.loan_balance, 0)
    or b.posted_count != coalesce(act.posted_count, 0)
    or b.failed_count != coalesce(act.failed_count, 0)
    or b.posted_amount != coalesce(act.posted_amount, 0)
