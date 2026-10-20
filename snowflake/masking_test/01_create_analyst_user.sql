-- 01_create_analyst_user.sql
-- Throwaway role and user to check the PII masking policies (see 03_create_masking_policies.sql).
-- ANALYST_ROLE can read every table and view in PRD_RAW and PRD_STAGING, but it is not PII_READER_ROLE
-- and does not inherit it, so every PII column must come back masked. Log in as ANALYST_USER and query.
-- The user has no secondary roles: your own user has many roles, and IS_ROLE_IN_SESSION counts them,
-- so a test from your own user shows clear data.
-- Run after 03 and, for the staging part, after the first dbt staging build.
-- Drop everything with 02_drop_analyst_user.sql when the test is done.

-- Role -----------------------------------------------------------------------
USE ROLE SECURITYADMIN;

CREATE ROLE IF NOT EXISTS ANALYST_ROLE;
GRANT ROLE ANALYST_ROLE TO ROLE SYSADMIN;

-- Read access to every table and view, including ones created later -----------------
USE ROLE SYSADMIN;

GRANT USAGE ON WAREHOUSE DBT_WH TO ROLE ANALYST_ROLE;

GRANT USAGE ON DATABASE PRD_RAW TO ROLE ANALYST_ROLE;
GRANT USAGE ON ALL SCHEMAS IN DATABASE PRD_RAW TO ROLE ANALYST_ROLE;
GRANT SELECT ON ALL TABLES IN DATABASE PRD_RAW TO ROLE ANALYST_ROLE;
GRANT SELECT ON ALL VIEWS IN DATABASE PRD_RAW TO ROLE ANALYST_ROLE;
GRANT SELECT ON FUTURE TABLES IN DATABASE PRD_RAW TO ROLE ANALYST_ROLE;
GRANT SELECT ON FUTURE VIEWS IN DATABASE PRD_RAW TO ROLE ANALYST_ROLE;

GRANT USAGE ON DATABASE PRD_STAGING TO ROLE ANALYST_ROLE;
GRANT USAGE ON ALL SCHEMAS IN DATABASE PRD_STAGING TO ROLE ANALYST_ROLE;
GRANT SELECT ON ALL TABLES IN DATABASE PRD_STAGING TO ROLE ANALYST_ROLE;
GRANT SELECT ON ALL VIEWS IN DATABASE PRD_STAGING TO ROLE ANALYST_ROLE;
GRANT SELECT ON FUTURE TABLES IN DATABASE PRD_STAGING TO ROLE ANALYST_ROLE;
GRANT SELECT ON FUTURE VIEWS IN DATABASE PRD_STAGING TO ROLE ANALYST_ROLE;

-- Test user ------------------------------------------------------------------
USE ROLE SECURITYADMIN;

-- Type a temporary password between the quotes when you run this; do not save it in this file or commit it.
-- Snowflake asks for a new one at the first login. If the account enforces MFA for password users,
-- enroll it at the first login, or test from your own user with the role instead:
--   USE ROLE ANALYST_ROLE; USE SECONDARY ROLES NONE; USE WAREHOUSE DBT_WH;
CREATE USER IF NOT EXISTS ANALYST_USER
    PASSWORD = '<type a temporary password here>'
    MUST_CHANGE_PASSWORD = TRUE
    DEFAULT_ROLE = ANALYST_ROLE
    DEFAULT_WAREHOUSE = DBT_WH
    DEFAULT_SECONDARY_ROLES = ();

GRANT ROLE ANALYST_ROLE TO USER ANALYST_USER;

-- Check: should list only ANALYST_ROLE
SHOW GRANTS TO USER ANALYST_USER;
