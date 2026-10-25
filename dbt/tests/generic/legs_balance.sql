{#- Double-entry check (ADR 0004): fails for every leg (transaction_id, leg_no) whose debit total differs from its
    credit total. A leg with only one side fails too, since the missing side counts as 0.
    The model needs the columns transaction_id, leg_no, direction ('DR' / 'CR') and amount. -#}
{% test legs_balance(model) %}

select
    transaction_id,
    leg_no,
    sum(iff(direction = 'DR', amount, 0)) as debit_total,
    sum(iff(direction = 'CR', amount, 0)) as credit_total
from {{ model }}
group by transaction_id, leg_no
having sum(iff(direction = 'DR', amount, 0)) != sum(iff(direction = 'CR', amount, 0))

{% endtest %}
