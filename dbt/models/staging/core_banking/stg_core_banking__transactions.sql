-- Change events of transactions (CDC), typed and cleaned. One row per event of one side of a posting leg:
-- a transaction can have several legs (leg_no 1, 2, ...), e.g. the principal and a fee, and a leg has a
-- debit side (DR) and a credit side (CR) that share its leg_no (ADR 0003).
-- The full history is kept and the latest event of each side is flagged with is_latest_event.
-- Idempotent: an event delivered twice (same transaction_id, leg_no, direction, change_ts, change_seq)
-- keeps one row, the latest load wins with a deterministic tie-break.
with source as (

    select * from {{ source('core_banking', 'TRANSACTIONS') }}

),

cleaned as (

    select
        upper(trim(transaction_id))                 as transaction_id,
        iff(nullif(trim(leg_no), '') is null, 1, try_to_number(trim(leg_no))) as leg_no,
        -- rows loaded before DIRECTION existed have it empty: credit types are CR, every other type DR
        coalesce(
            nullif(upper(trim(direction)), ''),
            iff(upper(trim(transaction_type)) in ('DEPOSIT', 'TRANSFER_IN', 'INTEREST'), 'CR', 'DR')
        )                                           as direction,
        upper(trim(account_id))                     as account_id,
        upper(trim(transaction_type))               as transaction_type,
        try_to_number(trim(amount), 18, 2)          as amount,
        upper(trim(currency))                       as currency,
        try_to_timestamp_ntz(trim(transaction_ts))  as transaction_ts,
        upper(trim(channel))                        as channel,
        upper(trim(transaction_status))             as transaction_status,
        trim(counterparty_account)                  as counterparty_account,
        trim(description)                           as description,
        upper(trim(change_type))                    as change_type,
        try_to_timestamp_ntz(trim(change_ts))       as change_ts,
        try_to_number(trim(change_seq))             as change_seq,
        _snapshot_date                              as snapshot_date,
        _source_file,
        _file_row_number,
        _loaded_at,
        _batch_id
    from source

),

deduped as (

    select *
    from cleaned
    qualify row_number() over (
        partition by transaction_id, leg_no, direction, change_ts, change_seq
        order by _loaded_at desc, _batch_id desc, _source_file desc, _file_row_number desc
    ) = 1

),

flagged as (

    select
        *,
        row_number() over (
            partition by transaction_id, leg_no, direction
            order by change_ts desc, change_seq desc
        ) = 1 as is_latest_event
    from deduped

)

select * from flagged
