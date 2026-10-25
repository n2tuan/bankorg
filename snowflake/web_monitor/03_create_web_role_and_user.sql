-- 03_create_web_role_and_user.sql
-- Role and service user for the website, authenticated with a key pair (no password).
-- WEB_ROLE can read exactly one object, PRD_RAW.OPS.V_LOAD_STATUS_PUBLIC, and use WEB_WH. It has no grant
-- on LOAD_LOG or any other table: the secure view runs with its owner's rights, so the role does not need them.
-- Run after 01 (the view) and 02 (WEB_WH). Use a key pair made only for the website, not the dbt key.

-- Role -----------------------------------------------------------------------
USE ROLE SECURITYADMIN;

CREATE ROLE IF NOT EXISTS WEB_ROLE;
GRANT ROLE WEB_ROLE TO ROLE SYSADMIN;

-- Access ---------------------------------------------------------------------
USE ROLE SYSADMIN;

GRANT USAGE ON WAREHOUSE WEB_WH TO ROLE WEB_ROLE;
GRANT USAGE ON DATABASE PRD_RAW TO ROLE WEB_ROLE;
GRANT USAGE ON SCHEMA PRD_RAW.OPS TO ROLE WEB_ROLE;
GRANT SELECT ON VIEW PRD_RAW.OPS.V_LOAD_STATUS_PUBLIC TO ROLE WEB_ROLE;

-- Service user with key-pair authentication ----------------------------------
USE ROLE SECURITYADMIN;

-- {{ WEB_USER_PUBLIC_KEY }} is the body of the web public key (no BEGIN/END lines); scripts/snowflake_deploy.py
-- (--with web) replaces it with the value you give it when it runs.
-- The private key goes only into the Vercel environment variables, never into the repo.
CREATE USER IF NOT EXISTS WEB_USER
    TYPE = SERVICE
    DEFAULT_ROLE = WEB_ROLE
    DEFAULT_WAREHOUSE = WEB_WH
    RSA_PUBLIC_KEY = '{{ WEB_USER_PUBLIC_KEY }}';
ALTER USER WEB_USER SET RSA_PUBLIC_KEY = '{{ WEB_USER_PUBLIC_KEY }}';

GRANT ROLE WEB_ROLE TO USER WEB_USER;

-- Check: WEB_ROLE must hold only the 4 grants above (USAGE x3, SELECT on the view) and nothing on tables
SHOW GRANTS TO ROLE WEB_ROLE;
