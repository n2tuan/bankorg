{#- Fails for every row where the RAW value is filled but the typed staging column is NULL,
    i.e. try_to_date / try_to_number / try_to_timestamp_ntz swallowed a bad value.
    Rows are matched to RAW by file name and row number within the file. -#}
{% test cast_not_lost(model, column_name, source_name, source_table) %}

select
    stg._source_file,
    stg._file_row_number,
    raw.{{ column_name }} as raw_value
from {{ model }} as stg
join {{ source(source_name, source_table) }} as raw
    on raw._source_file = stg._source_file
    and raw._file_row_number = stg._file_row_number
where stg.{{ column_name }} is null
    and nullif(trim(raw.{{ column_name }}), '') is not null

{% endtest %}
