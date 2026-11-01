-- One row per customer (current version), no PII column (ADR 0006), with what the customer holds and does as of the
-- latest day of fact_account_balance_daily: open accounts and balances by product group (a loan is negative and is
-- never netted against a deposit) and the posted activity of the last 30 days up to that day. A customer without
-- accounts keeps a row with zeros. branch_name is the current name of the customer's branch (dim_branch).
with as_of as (

    select max(balance_date) as as_of_date from {{ ref('fact_account_balance_daily') }}

),

holdings as (

    select
        a.customer_id,
        count_if(g.product_group = 'DEPOSIT')                           as deposit_account_count,
        sum(iff(g.product_group = 'DEPOSIT', d.closing_balance, 0))     as deposit_balance,
        count_if(g.product_group = 'CREDIT')                            as loan_account_count,
        sum(iff(g.product_group = 'CREDIT', d.closing_balance, 0))      as loan_balance
    from {{ ref('fact_account_balance_daily') }} d
    join as_of on d.balance_date = as_of.as_of_date
    join {{ ref('dim_account') }} a on a.account_id = d.account_id and a.is_current
    join {{ ref('account_product_group') }} g on g.account_type = a.account_type
    where g.product_group != 'INTERNAL'
    group by a.customer_id

),

activity as (

    select
        a.customer_id,
        count_if(f.transaction_status = 'POSTED' and f.transaction_date > dateadd(day, -30, as_of.as_of_date))
                                                                        as posted_count_30d,
        sum(iff(f.transaction_status = 'POSTED' and f.transaction_date > dateadd(day, -30, as_of.as_of_date),
                f.amount, 0))                                           as posted_amount_30d,
        max(iff(f.transaction_status = 'POSTED', f.transaction_date, null))
                                                                        as last_transaction_date
    from {{ ref('fact_transaction') }} f
    cross join as_of
    join {{ ref('dim_account') }} a on a.account_id = f.account_id and a.is_current
    join {{ ref('account_product_group') }} g on g.account_type = a.account_type
    where not f.is_deleted
        and g.product_group != 'INTERNAL'
        and f.transaction_date <= as_of.as_of_date
    group by a.customer_id

)

select
    c.customer_id,
    c.branch_code,
    b.branch_name,
    c.segment,
    c.kyc_status,
    c.customer_status,
    c.city,
    c.province,
    c.open_date,
    as_of.as_of_date,
    coalesce(h.deposit_account_count, 0)    as deposit_account_count,
    coalesce(h.deposit_balance, 0)          as deposit_balance,
    coalesce(h.loan_account_count, 0)       as loan_account_count,
    coalesce(h.loan_balance, 0)             as loan_balance,
    coalesce(t.posted_count_30d, 0)         as posted_count_30d,
    coalesce(t.posted_amount_30d, 0)        as posted_amount_30d,
    t.last_transaction_date
from {{ ref('dim_customer') }} c
cross join as_of
left join {{ ref('dim_branch') }} b on b.branch_code = c.branch_code and b.is_current
left join holdings h on h.customer_id = c.customer_id
left join activity t on t.customer_id = c.customer_id
where c.is_current
