-- Latest daily snapshot of accounts, typed and cleaned, with a row_hash for the SCD2 snapshot.
-- Idempotent: re-running the same batch yields the same result
-- (dedup per account_id, latest _LOADED_AT wins, deterministic tie-break).
with source as (

    select * from {{ source('core_banking', 'ACCOUNTS') }}

),

latest_snapshot as (

    select *
    from source
    qualify _snapshot_date = max(_snapshot_date) over ()

),

cleaned as (

    select
        upper(trim(account_id))                     as account_id,
        upper(trim(customer_id))                    as customer_id,
        trim(account_number)                        as account_number,
        upper(trim(account_type))                   as account_type,
        upper(trim(account_status))                 as account_status,
        upper(trim(currency))                       as currency,
        try_to_number(trim(current_balance), 18, 2) as current_balance,
        try_to_number(trim(credit_limit), 18, 2)    as credit_limit,
        try_to_number(trim(interest_rate), 9, 4)    as interest_rate,
        upper(trim(branch_code))                    as branch_code,
        try_to_date(trim(open_date))                as open_date,
        try_to_date(trim(close_date))               as close_date,
        _snapshot_date                              as snapshot_date,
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
        partition by account_id
        order by _loaded_at desc, _batch_id desc, _source_file desc, _file_row_number desc
    ) = 1

),

hashed as (

    select
        *,
        -- Tracked attributes for SCD2 (ADR 0001). current_balance is left out on purpose:
        -- it changes every day and would open a new version for every account daily.
        {{ dbt_utils.generate_surrogate_key([
            'customer_id', 'account_number', 'account_type', 'account_status', 'currency',
            'credit_limit', 'interest_rate', 'branch_code', 'open_date', 'close_date'
        ]) }} as row_hash
    from deduped

)

select * from hashed
