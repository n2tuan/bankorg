-- A deposit account is never below 0 and a loan is never above 0 (ADR 0004).
-- The generator and scripts/check_feed.py replay every posting in time order, so this holds at the end of
-- every day too.
select d.account_id, d.balance_date, d.closing_balance, g.product_group
from {{ ref('fact_account_balance_daily') }} d
join {{ ref('dim_account') }} a on a.account_id = d.account_id and a.is_current
join {{ ref('account_product_group') }} g on g.account_type = a.account_type
where (g.product_group = 'DEPOSIT' and d.closing_balance < 0)
    or (g.product_group = 'CREDIT' and d.closing_balance > 0)
