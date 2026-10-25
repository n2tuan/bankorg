-- 02_create_role_and_user.sql
-- Role and service user for dbt, authenticated with a key pair (no password).
-- Roles and users are created by SECURITYADMIN; ACCOUNTADMIN is not needed.
-- Run once, after 01_create_warehouse.sql and before 11_create_raw_db.sql (which grants DBT_ROLE read access to RAW).

-- Role -----------------------------------------------------------------------
USE ROLE SECURITYADMIN;

CREATE ROLE IF NOT EXISTS DBT_ROLE;
GRANT ROLE DBT_ROLE TO ROLE SYSADMIN;

-- Warehouse access (DBT_WH is created in 01_create_warehouse.sql) ---------------
USE ROLE SYSADMIN;

GRANT USAGE, OPERATE ON WAREHOUSE DBT_WH TO ROLE DBT_ROLE;

-- Service user with key-pair authentication ----------------------------------
USE ROLE SECURITYADMIN;

-- {{ DBT_USER_PUBLIC_KEY }} is the body of bankorg_dbt.pub (no BEGIN/END lines); scripts/snowflake_deploy.py
-- replaces it with the value you give it when it runs. The key is set again on every run, so a rotated key
-- is picked up and a user that already exists keeps no stale key.
CREATE USER IF NOT EXISTS DBT_USER
    TYPE = SERVICE
    DEFAULT_ROLE = DBT_ROLE
    DEFAULT_WAREHOUSE = DBT_WH
    RSA_PUBLIC_KEY = '{{ DBT_USER_PUBLIC_KEY }}';
ALTER USER DBT_USER SET RSA_PUBLIC_KEY = '{{ DBT_USER_PUBLIC_KEY }}';

GRANT ROLE DBT_ROLE TO USER DBT_USER;
