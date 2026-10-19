-- Latest daily snapshot of customers, typed and cleaned, with a row_hash for the SCD2 snapshot.
-- Idempotent: re-running the same batch yields the same result
-- (dedup per customer_id, latest _LOADED_AT wins, deterministic tie-break).
with source as (

    select * from {{ source('core_banking', 'CUSTOMERS') }}

),

latest_snapshot as (

    select *
    from source
    qualify _snapshot_date = max(_snapshot_date) over ()

),

cleaned as (

    select
        upper(trim(customer_id))            as customer_id,
        trim(first_name)                    as first_name,
        trim(last_name)                     as last_name,
        try_to_date(trim(date_of_birth))    as date_of_birth,
        trim(national_id)                   as national_id,
        lower(trim(email))                  as email,
        trim(phone)                         as phone,
        trim(address_line)                  as address_line,
        trim(city)                          as city,
        trim(province)                      as province,
        upper(trim(branch_code))            as branch_code,
        upper(trim(segment))                as segment,
        upper(trim(kyc_status))             as kyc_status,
        upper(trim(customer_status))        as customer_status,
        try_to_date(trim(open_date))        as open_date,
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
        partition by customer_id
        order by _loaded_at desc, _batch_id desc, _source_file desc, _file_row_number desc
    ) = 1

),

hashed as (

    select
        *,
        -- Tracked attributes for SCD2 (ADR 0001); a change in any of them opens a new version
        {{ dbt_utils.generate_surrogate_key([
            'first_name', 'last_name', 'date_of_birth', 'national_id', 'email', 'phone',
            'address_line', 'city', 'province', 'branch_code', 'segment', 'kyc_status',
            'customer_status', 'open_date'
        ]) }} as row_hash
    from deduped

)

select * from hashed
