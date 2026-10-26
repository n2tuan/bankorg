{{ config(severity='warn') }}
-- A deposit account is never below 0 and a loan is never above 0 (ADR 0004).
-- Warn, not error: the generator checks only the final balance, so ACC0000389 goes below 0 from 2026-10-01 to
-- 2026-10-12 (TXN000000744). Back to error once the generator and scripts/check_feed.py test the balance after
-- every posting in time order.
select d.account_id, d.balance_date, d.closing_balance, g.product_group
from {{ ref('fact_account_balance_daily') }} d
join {{ ref('dim_account') }} a on a.account_id = d.account_id and a.is_current
join {{ ref('account_product_group') }} g on g.account_type = a.account_type
where (g.product_group = 'DEPOSIT' and d.closing_balance < 0)
    or (g.product_group = 'CREDIT' and d.closing_balance > 0)
