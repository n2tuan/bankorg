-- Customer dimension, SCD Type 2: one row per version of a customer (from snp_customers).
-- The PII columns carry the PII tag, so they are masked for roles other than DBT_ROLE and PII_READER_ROLE.
select
    dbt_scd_id          as customer_key,
    customer_id,
    first_name,
    last_name,
    date_of_birth,
    national_id,
    email,
    phone,
    address_line,
    city,
    province,
    branch_code,
    segment,
    kyc_status,
    customer_status,
    open_date,
    dbt_valid_from      as valid_from,
    dbt_valid_to        as valid_to,
    dbt_valid_to is null as is_current
from {{ ref('snp_customers') }}
