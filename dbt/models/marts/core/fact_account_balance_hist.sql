{{
    config(
        materialized='incremental',
        incremental_strategy='delete+insert',
        unique_key='account_id',
        on_schema_change='append_new_columns'
    )
}}

-- Balance history: one row per POSTED, not deleted posting of an account, with the balance after it.
-- Incremental per affected account (ADR 0005): an account with a fact_transaction row loaded at or after the
-- watermark (minus `transaction_lookback_hours`, default 24, like fact_transaction) is recomputed from its first
-- posting and its old rows are replaced, because a late, changed or deleted posting moves every later balance.
-- A full refresh rebuilds all accounts.
{% if is_incremental() %}
    {% set affected %}
        account_id in (
            select distinct account_id
            from {{ ref('fact_transaction') }}
            where loaded_at >= (
                select dateadd(hour, -{{ var('transaction_lookback_hours', 24) }}, max(loaded_at))
                from {{ this }}
            )
        )
    {% endset %}
    {{ account_balance_hist(affected) }}
{% else %}
    {{ account_balance_hist() }}
{% endif %}
