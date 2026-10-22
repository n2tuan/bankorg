-- Staging must hold one row per distinct change event in RAW (transaction_id, leg_no, direction, change_ts, change_seq);
-- an empty LEG_NO counts as leg 1, an empty DIRECTION is derived from TRANSACTION_TYPE as in staging. Fails when the counts differ.
with raw_events as (

    select count(distinct
        upper(trim(transaction_id)),
        iff(nullif(trim(leg_no), '') is null, 1, try_to_number(trim(leg_no))),
        coalesce(
            nullif(upper(trim(direction)), ''),
            iff(upper(trim(transaction_type)) in ('DEPOSIT', 'TRANSFER_IN', 'INTEREST'), 'CR', 'DR')
        ),
        trim(change_ts),
        trim(change_seq)
    ) as n
    from {{ source('core_banking', 'TRANSACTIONS') }}

),

staged as (

    select count(*) as n from {{ ref('stg_core_banking__transactions') }}

)

select raw_events.n as raw_rows, staged.n as staging_rows
from raw_events
cross join staged
where raw_events.n <> staged.n
