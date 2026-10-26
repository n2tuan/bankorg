{{
    config(
        materialized='incremental',
        incremental_strategy='delete+insert',
        unique_key=['account_id', 'balance_date'],
        on_schema_change='append_new_columns'
    )
}}

-- depends_on: {{ ref('fact_transaction') }}
-- End-of-day balance: one row per account and day, from the day of the first posting to the snapshot date
-- (a closed account stops on its close date). A day without postings carries the previous balance.
-- Incremental (ADR 0005), two independent things per run, both read from fact_account_balance_hist:
--   1. the new days (after the last day in the table) for every account;
--   2. the whole history of the affected accounts, chosen like in fact_account_balance_hist.
-- The full spine is built in the query and filtered at the end; the data is small.
-- The snapshot date is the variable snapshot_date (YYYY-MM-DD), default yesterday in Vietnam time.
{% if var('snapshot_date', none) %}
    {% set snapshot_date = "to_date('" ~ var('snapshot_date') ~ "')" %}
{% else %}
    {% set snapshot_date = "dateadd(day, -1, convert_timezone('Asia/Ho_Chi_Minh', current_timestamp)::date)" %}
{% endif %}

with day_close as (

    select account_id, transaction_date as balance_date, balance_after as day_close
    from {{ ref('fact_account_balance_hist') }}
    qualify row_number() over (
        partition by account_id, transaction_date
        order by transaction_ts desc, transaction_id desc, leg_no desc, direction desc
    ) = 1

),

day_sums as (

    select
        account_id,
        transaction_date                                as balance_date,
        sum(iff(signed_amount > 0, signed_amount, 0))   as day_inflow,
        sum(iff(signed_amount < 0, -signed_amount, 0))  as day_outflow
    from {{ ref('fact_account_balance_hist') }}
    group by account_id, transaction_date

),

movements as (

    select s.account_id, s.balance_date, s.day_inflow, s.day_outflow, c.day_close
    from day_sums s
    join day_close c on c.account_id = s.account_id and c.balance_date = s.balance_date

),

bounds as (

    select
        m.account_id,
        min(m.balance_date)                                                              as first_date,
        least(coalesce(any_value(a.close_date), {{ snapshot_date }}), {{ snapshot_date }}) as last_date
    from movements m
    left join {{ ref('dim_account') }} a on a.account_id = m.account_id and a.is_current
    group by m.account_id

),

spine as (

    select b.account_id, dateadd(day, g.n, b.first_date) as balance_date
    from bounds b
    join (
        select row_number() over (order by seq4()) - 1 as n
        from table(generator(rowcount => 20000))  -- about 54 years; accounts open since 2008, a shorter spine cut their history
    ) g on dateadd(day, g.n, b.first_date) <= b.last_date

),

filled as (

    select
        s.account_id,
        s.balance_date,
        last_value(m.day_close ignore nulls) over (
            partition by s.account_id order by s.balance_date rows between unbounded preceding and current row
        )                                   as closing_balance,
        coalesce(m.day_inflow, 0)           as day_inflow,
        coalesce(m.day_outflow, 0)          as day_outflow
    from spine s
    left join movements m on m.account_id = s.account_id and m.balance_date = s.balance_date

)

select account_id, balance_date, closing_balance, day_inflow, day_outflow
from filled
{% if is_incremental() %}
where balance_date > (select max(balance_date) from {{ this }})
    or account_id in (
        select distinct account_id
        from {{ ref('fact_transaction') }}
        where loaded_at >= (
            select dateadd(hour, -{{ var('transaction_lookback_hours', 24) }}, max(loaded_at))
            from {{ ref('fact_account_balance_hist') }}
        )
    )
{% endif %}
