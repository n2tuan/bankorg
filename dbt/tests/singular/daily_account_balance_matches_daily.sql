-- Per day, the gold total equals the sum of the silver daily balances of the customer accounts.
with gold as (

    select balance_date, sum(total_closing_balance) as total
    from {{ ref('daily_account_balance') }}
    group by balance_date

),

silver as (

    select d.balance_date, sum(d.closing_balance) as total
    from {{ ref('fact_account_balance_daily') }} d
    join {{ ref('dim_account') }} a on a.account_id = d.account_id and a.is_current
    where not a.is_internal
    group by d.balance_date

)

select coalesce(g.balance_date, s.balance_date) as balance_date, g.total as gold_total, s.total as silver_total
from gold g
full join silver s on g.balance_date = s.balance_date
where g.total is distinct from s.total
