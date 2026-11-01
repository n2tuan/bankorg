-- On the latest day, the customer mart adds up to daily_account_balance: balances and account counts per product group.
with customer as (

    select
        sum(deposit_balance)        as deposit_balance,
        sum(loan_balance)           as loan_balance,
        sum(deposit_account_count)  as deposit_account_count,
        sum(loan_account_count)     as loan_account_count,
        max(as_of_date)             as as_of_date
    from {{ ref('customer_360') }}

),

balance as (

    select
        sum(iff(product_group = 'DEPOSIT', total_closing_balance, 0))   as deposit_balance,
        sum(iff(product_group = 'CREDIT', total_closing_balance, 0))    as loan_balance,
        sum(iff(product_group = 'DEPOSIT', account_count, 0))           as deposit_account_count,
        sum(iff(product_group = 'CREDIT', account_count, 0))            as loan_account_count
    from {{ ref('daily_account_balance') }}
    where balance_date = (select max(balance_date) from {{ ref('daily_account_balance') }})

)

select c.as_of_date
from customer c
cross join balance b
where c.deposit_balance != b.deposit_balance
    or c.loan_balance != b.loan_balance
    or c.deposit_account_count != b.deposit_account_count
    or c.loan_account_count != b.loan_account_count
