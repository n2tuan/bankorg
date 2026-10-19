-- Staging must hold one row per account of the latest RAW snapshot; fails when the counts differ.
with raw_keys as (

    select count(distinct upper(trim(account_id))) as n
    from {{ source('core_banking', 'ACCOUNTS') }}
    where _snapshot_date = (select max(_snapshot_date) from {{ source('core_banking', 'ACCOUNTS') }})

),

staged as (

    select count(*) as n from {{ ref('stg_core_banking__accounts') }}

)

select raw_keys.n as raw_rows, staged.n as staging_rows
from raw_keys
cross join staged
where raw_keys.n <> staged.n
