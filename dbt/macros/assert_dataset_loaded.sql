{#- Gate for the scheduled run: fails (non-zero exit) unless RAW has an OK load of the dataset for the date.
    Usage: dbt run-operation assert_dataset_loaded --args '{dataset: branches, snapshot_date: 2026-10-18}'
    PRD_RAW.OPS.LOAD_LOG is written by the load procedure (snowflake/15_create_proc_load_dataset.sql). -#}
{% macro assert_dataset_loaded(dataset, snapshot_date) %}

    {% set check_sql %}
        select count(*)
        from PRD_RAW.OPS.LOAD_LOG
        where dataset = '{{ dataset }}'
          and snapshot_date = '{{ snapshot_date }}'::date
          and status = 'OK'
    {% endset %}

    {% if execute %}
        {% set ok_runs = run_query(check_sql).columns[0].values()[0] | int %}
        {% if ok_runs == 0 %}
            {{ exceptions.raise_compiler_error("RAW '" ~ dataset ~ "' is not loaded for " ~ snapshot_date ~ " yet (no OK row in OPS.LOAD_LOG)") }}
        {% endif %}
        {{ log("RAW '" ~ dataset ~ "' is loaded for " ~ snapshot_date, info=True) }}
    {% endif %}

{% endmacro %}
