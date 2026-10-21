{#- Fails for every key that has more than one current version in an SCD2 dimension. -#}
{% test one_current_row_per_key(model, column_name) %}

select {{ column_name }}, count(*) as current_versions
from {{ model }}
where is_current
group by {{ column_name }}
having count(*) > 1

{% endtest %}
