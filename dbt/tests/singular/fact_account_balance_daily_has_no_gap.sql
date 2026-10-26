-- One row per day between the first and the last day of an account.
select
    account_id,
    count(*) as days,
    datediff(day, min(balance_date), max(balance_date)) + 1 as expected_days
from {{ ref('fact_account_balance_daily') }}
group by account_id
having count(*) != datediff(day, min(balance_date), max(balance_date)) + 1
