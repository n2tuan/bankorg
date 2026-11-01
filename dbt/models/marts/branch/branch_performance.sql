-- One row per branch and day: the end-of-day balance by product group next to the day's transaction activity,
-- customer accounts only. A loan (CREDIT) is negative and a deposit positive; they stay in separate columns and
-- are never netted (ADR 0006). branch_code is the current version of the account, branch_name the current name
-- of that branch (dim_branch). Built from silver, not from the other gold marts.
with balance as (

    select
        d.balance_date                                                  as report_date,
        a.branch_code,
        count_if(g.product_group = 'DEPOSIT')                           as deposit_account_count,
        sum(iff(g.product_group = 'DEPOSIT', d.closing_balance, 0))     as deposit_balance,
        count_if(g.product_group = 'CREDIT')                            as loan_account_count,
        sum(iff(g.product_group = 'CREDIT', d.closing_balance, 0))      as loan_balance
    from {{ ref('fact_account_balance_daily') }} d
    join {{ ref('dim_account') }} a on a.account_id = d.account_id and a.is_current
    join {{ ref('account_product_group') }} g on g.account_type = a.account_type
    where g.product_group != 'INTERNAL'
    group by d.balance_date, a.branch_code

),

activity as (

    select
        f.transaction_date                                              as report_date,
        a.branch_code,
        count_if(f.transaction_status = 'POSTED')                       as posted_count,
        count_if(f.transaction_status = 'FAILED')                       as failed_count,
        sum(iff(f.transaction_status = 'POSTED', f.amount, 0))          as posted_amount
    from {{ ref('fact_transaction') }} f
    join {{ ref('dim_account') }} a on a.account_id = f.account_id and a.is_current
    join {{ ref('account_product_group') }} g on g.account_type = a.account_type
    where not f.is_deleted
        and g.product_group != 'INTERNAL'
    group by f.transaction_date, a.branch_code

)

select
    coalesce(b.report_date, t.report_date)              as report_date,
    coalesce(b.branch_code, t.branch_code)              as branch_code,
    br.branch_name,
    coalesce(b.deposit_account_count, 0)                as deposit_account_count,
    coalesce(b.deposit_balance, 0)                      as deposit_balance,
    coalesce(b.loan_account_count, 0)                   as loan_account_count,
    coalesce(b.loan_balance, 0)                         as loan_balance,
    coalesce(t.posted_count, 0)                         as posted_count,
    coalesce(t.failed_count, 0)                         as failed_count,
    coalesce(t.posted_amount, 0)                        as posted_amount
from balance b
full join activity t on t.report_date = b.report_date and t.branch_code = b.branch_code
left join {{ ref('dim_branch') }} br
    on br.branch_code = coalesce(b.branch_code, t.branch_code) and br.is_current
