{{
    config(
        materialized='incremental',
        incremental_strategy='merge',
        unique_key=['transaction_id', 'leg_no', 'direction'],
        on_schema_change='append_new_columns'
    )
}}

-- Transaction fact: one row per side (DR or CR) of a posting leg, taken from its latest change event in staging.
-- A transaction can have several legs (leg_no 1, 2, ...), e.g. the principal and a fee, all sharing one
-- transaction_id; a leg has a debit side (DR) and a credit side (CR) sharing its leg_no, so the grain is
-- (transaction_id, leg_no, direction) (ADR 0003).
-- A delete event (change_type D) is kept and flagged with is_deleted, not dropped.
--
-- Incremental on the load time of the event (_loaded_at), merged on (transaction_id, leg_no, direction):
--   * is_latest_event is ranked over all events of a side by change_ts, so an event that arrives late but is
--     older than the one already in the table is not the latest and is never selected;
--   * an event whose _loaded_at is newer than the table's watermark replaces the stored row;
--   * the window re-reads the last `transaction_lookback_hours` (default 24) before the watermark.
--     The merge is keyed, so re-reading rows already merged changes nothing: a rerun is a no-op.
-- A full refresh rebuilds the table from every event.
select
    transaction_id,
    leg_no,
    direction,
    account_id,
    transaction_type,
    amount,
    currency,
    transaction_ts,
    transaction_ts::date    as transaction_date,
    channel,
    transaction_status,
    counterparty_account,
    description,
    change_type,
    change_ts,
    change_type = 'D'       as is_deleted,
    _loaded_at              as loaded_at
from {{ ref('stg_core_banking__transactions') }}
where is_latest_event
{% if is_incremental() %}
    and _loaded_at >= (
        select dateadd(hour, -{{ var('transaction_lookback_hours', 24) }}, max(loaded_at))
        from {{ this }}
    )
{% endif %}
