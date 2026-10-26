{#- Balance history of an account (ADR 0004): one row per POSTED, not deleted posting of fact_transaction,
    with the running balance after it. Balance = sum(CR) - sum(DR), so signed_amount is +amount on CR, -amount on DR.
    `account_filter` is a SQL condition on account_id; the default recomputes every account. -#}
{% macro account_balance_hist(account_filter='true') %}
select
    account_id,
    transaction_id,
    leg_no,
    direction,
    transaction_type,
    transaction_ts,
    transaction_date,
    iff(direction = 'CR', amount, -amount) as signed_amount,
    sum(iff(direction = 'CR', amount, -amount)) over (
        partition by account_id
        order by transaction_ts, transaction_id, leg_no, direction
        rows between unbounded preceding and current row
    )                                      as balance_after,
    loaded_at
from {{ ref('fact_transaction') }}
where transaction_status = 'POSTED'
    and not is_deleted
    and {{ account_filter }}
{% endmacro %}
