-- Staging must hold one row per distinct change event in RAW (transaction_id, change_ts, change_seq);
-- fails when the counts differ.
with raw_events as (

    select count(distinct upper(trim(transaction_id)), trim(change_ts), trim(change_seq)) as n
    from {{ source('core_banking', 'TRANSACTIONS') }}

),

staged as (

    select count(*) as n from {{ ref('stg_core_banking__transactions') }}

)

select raw_events.n as raw_rows, staged.n as staging_rows
from raw_events
cross join staged
where raw_events.n <> staged.n
