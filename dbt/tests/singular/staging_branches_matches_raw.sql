-- Staging must hold one row per branch of the latest RAW snapshot; fails when the counts differ.
with raw_keys as (

    select count(distinct upper(trim(branch_code))) as n
    from {{ source('core_banking', 'BRANCHES') }}
    where _snapshot_date = (select max(_snapshot_date) from {{ source('core_banking', 'BRANCHES') }})

),

staged as (

    select count(*) as n from {{ ref('stg_core_banking__branches') }}

)

select raw_keys.n as raw_rows, staged.n as staging_rows
from raw_keys
cross join staged
where raw_keys.n <> staged.n
