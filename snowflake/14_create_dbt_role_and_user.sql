-- 14_create_dbt_role_and_user.sql
-- Service user for dbt, authenticated with a key pair (no password).
-- Run once as ACCOUNTADMIN, after the RAW database and schemas exist (11_create_raw_db.sql).

USE ROLE ACCOUNTADMIN;

-- Role and warehouse ---------------------------------------------------------
CREATE ROLE IF NOT EXISTS DBT_ROLE;
GRANT ROLE DBT_ROLE TO ROLE SYSADMIN;

CREATE WAREHOUSE IF NOT EXISTS DBT_WH
    WITH WAREHOUSE_SIZE = 'XSMALL'
         AUTO_SUSPEND = 60
         AUTO_RESUME = TRUE
         INITIALLY_SUSPENDED = TRUE;

GRANT USAGE, OPERATE ON WAREHOUSE DBT_WH TO ROLE DBT_ROLE;

-- Read access to RAW ---------------------------------------------------------
GRANT USAGE ON DATABASE PRD_RAW TO ROLE DBT_ROLE;
GRANT USAGE ON SCHEMA PRD_RAW.CORE_BANKING TO ROLE DBT_ROLE;
GRANT SELECT ON ALL TABLES IN SCHEMA PRD_RAW.CORE_BANKING TO ROLE DBT_ROLE;
GRANT SELECT ON FUTURE TABLES IN SCHEMA PRD_RAW.CORE_BANKING TO ROLE DBT_ROLE;

-- Read access to the load log (OPS), e.g. for freshness checks
GRANT USAGE ON SCHEMA PRD_RAW.OPS TO ROLE DBT_ROLE;
GRANT SELECT ON ALL TABLES IN SCHEMA PRD_RAW.OPS TO ROLE DBT_ROLE;
GRANT SELECT ON FUTURE TABLES IN SCHEMA PRD_RAW.OPS TO ROLE DBT_ROLE;

-- Write access to the warehouse databases ------------------------------------
CREATE DATABASE IF NOT EXISTS DEV_DWH;
CREATE DATABASE IF NOT EXISTS PRD_DWH;
GRANT USAGE, CREATE SCHEMA ON DATABASE DEV_DWH TO ROLE DBT_ROLE;
GRANT USAGE, CREATE SCHEMA ON DATABASE PRD_DWH TO ROLE DBT_ROLE;

-- Service user with key-pair authentication ----------------------------------
-- Paste the body of bankorg_dbt.pub between the quotes (no BEGIN/END lines).
CREATE USER IF NOT EXISTS DBT_USER
    TYPE = SERVICE
    DEFAULT_ROLE = DBT_ROLE
    DEFAULT_WAREHOUSE = DBT_WH
    RSA_PUBLIC_KEY = '<paste public key here>';

GRANT ROLE DBT_ROLE TO USER DBT_USER;