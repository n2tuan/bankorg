-- Daily transaction activity by branch, product group and type, customer accounts only. One row of
-- fact_transaction is one side of a posting leg, so a transfer between two customers counts once as
-- TRANSFER_OUT (sender's branch) and once as TRANSFER_IN (receiver's branch). Deleted postings are left out.
-- branch_code is the current version of the account (ADR 0006) and branch_name the current name of that branch (dim_branch).
select
    f.transaction_date,
    a.branch_code,
    b.branch_name,
    g.product_group,
    f.transaction_type,
    count_if(f.transaction_status = 'POSTED')                   as posted_count,
    count_if(f.transaction_status = 'FAILED')                   as failed_count,
    sum(iff(f.transaction_status = 'POSTED', f.amount, 0))      as posted_amount
from {{ ref('fact_transaction') }} f
join {{ ref('dim_account') }} a on a.account_id = f.account_id and a.is_current
join {{ ref('account_product_group') }} g on g.account_type = a.account_type
left join {{ ref('dim_branch') }} b on b.branch_code = a.branch_code and b.is_current
where not f.is_deleted
    and g.product_group != 'INTERNAL'
group by f.transaction_date, a.branch_code, b.branch_name, g.product_group, f.transaction_type
