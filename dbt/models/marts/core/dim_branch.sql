-- Branch dimension, SCD Type 2: one row per version of a branch (from snp_branches).
select
    dbt_scd_id          as branch_key,
    branch_code,
    branch_name,
    region,
    city,
    province,
    address_line,
    branch_type,
    branch_status,
    open_date,
    close_date,
    dbt_valid_from      as valid_from,
    dbt_valid_to        as valid_to,
    dbt_valid_to is null as is_current
from {{ ref('snp_branches') }}
