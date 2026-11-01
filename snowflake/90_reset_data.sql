-- 90_reset_data.sql
-- DESTRUCTIVE. Empties the data of the project and keeps the objects:
--   * RAW: the 4 landing tables, the load log and the monitor log are truncated (OPS.LOAD_JOB_CONFIG stays)
--   * the TRANSACTIONS stream is created again, so it starts from the now empty table
--   * the dbt schemas PRD_STAGING.CORE_BANKING, PRD_SILVER.SNAPSHOTS, PRD_SILVER.CORE, PRD_GOLD.ACCOUNT,
--     PRD_GOLD.TRANSACTION, PRD_GOLD.BRANCH and PRD_GOLD.CUSTOMER are dropped
--     (everything dbt built); running the deploy again creates them with their grants
-- Never run by the plain deploy (numbers from 90 up are left out): scripts/snowflake_deploy.py runs it for
-- --reset-data, and only after the account name is confirmed.
-- Snowflake Time Travel (7 days on the RAW tables and the SNAPSHOTS schema) is the way back from a mistake.
-- @tolerate-missing

USE ROLE SYSADMIN;

-- Stop the daily tasks so that none starts while the data is being removed
-- (the deploy resumes them: script 17)
ALTER TASK IF EXISTS PRD_RAW.OPS.LOAD_BRANCHES_TASK     SUSPEND;
ALTER TASK IF EXISTS PRD_RAW.OPS.LOAD_CUSTOMERS_TASK    SUSPEND;
ALTER TASK IF EXISTS PRD_RAW.OPS.LOAD_ACCOUNTS_TASK     SUSPEND;
ALTER TASK IF EXISTS PRD_RAW.OPS.LOAD_TRANSACTIONS_TASK SUSPEND;
ALTER TASK IF EXISTS PRD_RAW.OPS.MONITOR_LOAD_JOBS_TASK SUSPEND;

-- RAW data and the logs that say which dates were loaded (the two must go together:
-- an empty table with a full log would make the loader skip every date)
TRUNCATE TABLE IF EXISTS PRD_RAW.CORE_BANKING.BRANCHES;
TRUNCATE TABLE IF EXISTS PRD_RAW.CORE_BANKING.CUSTOMERS;
TRUNCATE TABLE IF EXISTS PRD_RAW.CORE_BANKING.ACCOUNTS;
TRUNCATE TABLE IF EXISTS PRD_RAW.CORE_BANKING.TRANSACTIONS;
TRUNCATE TABLE IF EXISTS PRD_RAW.OPS.LOAD_LOG;
TRUNCATE TABLE IF EXISTS PRD_RAW.OPS.MONITOR_LOG;

CREATE OR REPLACE STREAM PRD_RAW.CORE_BANKING.TRANSACTIONS_STREAM
    ON TABLE PRD_RAW.CORE_BANKING.TRANSACTIONS
    APPEND_ONLY = TRUE
    COMMENT = 'Change stream over RAW.TRANSACTIONS, consumed by the CDC task';

-- Everything dbt built
DROP SCHEMA IF EXISTS PRD_STAGING.CORE_BANKING;
DROP SCHEMA IF EXISTS PRD_SILVER.SNAPSHOTS;
DROP SCHEMA IF EXISTS PRD_SILVER.CORE;
DROP SCHEMA IF EXISTS PRD_GOLD.ACCOUNT;
DROP SCHEMA IF EXISTS PRD_GOLD.TRANSACTION;
DROP SCHEMA IF EXISTS PRD_GOLD.BRANCH;
DROP SCHEMA IF EXISTS PRD_GOLD.CUSTOMER;
