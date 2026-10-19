-- Staging must hold one row per customer of the latest RAW snapshot; fails when the counts differ.
with raw_keys as (

    select count(distinct upper(trim(customer_id))) as n
    from {{ source('core_banking', 'CUSTOMERS') }}
    where _snapshot_date = (select max(_snapshot_date) from {{ source('core_banking', 'CUSTOMERS') }})

),

staged as (

    select count(*) as n from {{ ref('stg_core_banking__customers') }}

)

select raw_keys.n as raw_rows, staged.n as staging_rows
from raw_keys
cross join staged
where raw_keys.n <> staged.n
