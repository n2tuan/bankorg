-- Latest daily snapshot of branches, typed and cleaned.
-- Idempotent: re-running the same batch yields the same result
-- (dedup per branch_code, latest _LOADED_AT wins, deterministic tie-break).
with source as (

    select * from {{ source('core_banking', 'BRANCHES') }}

),

latest_snapshot as (

    select *
    from source
    qualify _snapshot_date = max(_snapshot_date) over ()

),

cleaned as (

    select
        upper(trim(branch_code))            as branch_code,
        trim(branch_name)                   as branch_name,
        upper(trim(region))                 as region,
        trim(city)                          as city,
        trim(province)                      as province,
        trim(address_line)                  as address_line,
        upper(trim(branch_type))            as branch_type,
        upper(trim(branch_status))          as branch_status,
        try_to_date(trim(open_date))        as open_date,
        try_to_date(trim(close_date))       as close_date,
        _snapshot_date                      as snapshot_date,
        _source_file,
        _file_row_number,
        _loaded_at,
        _batch_id
    from latest_snapshot

),

deduped as (

    select *
    from cleaned
    qualify row_number() over (
        partition by branch_code
        order by _loaded_at desc, _batch_id desc, _source_file desc, _file_row_number desc
    ) = 1

)

select * from deduped
