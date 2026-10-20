{#- Tag the PII columns of the current model with PRD_GOVERNANCE.MASKING.PII (snowflake/03).
    A column is PII when the model yml has `config: {meta: {pii: <kind>}}`; the kind becomes the tag
    value and the masking policies linked to the tag (in 03) mask the column.
    Used as a post-hook, because dbt replaces views/tables on every run and the replaced object
    loses its tags. -#}
{% macro apply_pii_masking() -%}
    {%- if execute -%}
        {%- set object_type = 'view' if config.get('materialized') == 'view' else 'table' -%}
        {%- for column in model.columns.values() -%}
            {%- set kind = (column.config.meta or column.meta or {}).get('pii') -%}
            {%- if kind -%}
                alter {{ object_type }} {{ this }} modify column {{ adapter.quote(column.name | upper) }}
                    set tag PRD_GOVERNANCE.MASKING.PII = '{{ kind }}';
            {%- endif -%}
        {%- endfor -%}
    {%- endif -%}
{%- endmacro %}
