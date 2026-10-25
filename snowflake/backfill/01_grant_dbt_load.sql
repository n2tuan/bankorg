-- 01_grant_dbt_load.sql
-- Temporary: lets DBT_ROLE load RAW for the backfill (.github/workflows/backfill.yml), which calls OPS.LOAD_DATASET.
-- Run by an admin (SYSADMIN owns these objects) BEFORE the backfill workflow. Revoke with 02_revoke_dbt_load.sql
-- when the backfill is done. The procedures run EXECUTE AS CALLER, so DBT_ROLE needs the rights they use:
--   * call LOAD_DATASET and IS_SESSION_ALIVE;
--   * write LOAD_LOG (one row per attempt, status updates);
--   * insert into the 4 RAW landing tables (COPY INTO);
--   * read the external stage and the file formats.
-- Reading RAW and OPS, and using DBT_WH, DBT_ROLE already has (script 11 and 01).

USE ROLE SYSADMIN;

GRANT USAGE ON PROCEDURE PRD_RAW.OPS.LOAD_DATASET(VARCHAR, DATE, BOOLEAN, NUMBER) TO ROLE DBT_ROLE;
GRANT USAGE ON PROCEDURE PRD_RAW.OPS.IS_SESSION_ALIVE(NUMBER) TO ROLE DBT_ROLE;

GRANT INSERT, UPDATE ON TABLE PRD_RAW.OPS.LOAD_LOG TO ROLE DBT_ROLE;

GRANT INSERT ON TABLE PRD_RAW.CORE_BANKING.BRANCHES     TO ROLE DBT_ROLE;
GRANT INSERT ON TABLE PRD_RAW.CORE_BANKING.CUSTOMERS    TO ROLE DBT_ROLE;
GRANT INSERT ON TABLE PRD_RAW.CORE_BANKING.ACCOUNTS     TO ROLE DBT_ROLE;
GRANT INSERT ON TABLE PRD_RAW.CORE_BANKING.TRANSACTIONS TO ROLE DBT_ROLE;

GRANT USAGE ON STAGE PRD_RAW.CORE_BANKING.GCS_CORE_BANKING_STG TO ROLE DBT_ROLE;
GRANT USAGE ON FILE FORMAT PRD_RAW.CORE_BANKING.CSV_FF  TO ROLE DBT_ROLE;
GRANT USAGE ON FILE FORMAT PRD_RAW.CORE_BANKING.JSON_FF TO ROLE DBT_ROLE;

-- Check: the grants listed for DBT_ROLE should now include the objects above
SHOW GRANTS TO ROLE DBT_ROLE;
