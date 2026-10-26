-- Daily balance by branch and product group, customer accounts only. A loan (CREDIT) is negative and a deposit
-- positive; the two groups are never added together. branch_code is the CURRENT version of the account
-- (the snapshot's valid_from is the time it saw a change, not a business date), so an account that moves
-- branch moves its whole history (ADR 0006). branch_name is the current name of that branch (dim_branch).
select
    d.balance_date,
    a.branch_code,
    b.branch_name,
    g.product_group,
    count(*)                    as account_count,
    sum(d.closing_balance)      as total_closing_balance,
    sum(d.day_inflow)           as total_inflow,
    sum(d.day_outflow)          as total_outflow
from {{ ref('fact_account_balance_daily') }} d
join {{ ref('dim_account') }} a on a.account_id = d.account_id and a.is_current
join {{ ref('account_product_group') }} g on g.account_type = a.account_type
left join {{ ref('dim_branch') }} b on b.branch_code = a.branch_code and b.is_current
where g.product_group != 'INTERNAL'
group by d.balance_date, a.branch_code, b.branch_name, g.product_group
