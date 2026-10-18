-- 32_create_tasks_load_datasets.sql
-- One daily task per RAW feed, each calling the generic procedure OPS.LOAD_DATASET (script 30).
-- The date (yesterday, from DATE_OFFSET_DAYS in OPS.LOAD_JOB_CONFIG) and all other settings come
-- from the config table, so the tasks only carry the job name.
-- Run order: 13 (config + log), 22 (stage + file formats), 30 (procedure), then this script.

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA OPS;

-- 1) Tasks -------------------------------------------------------------------
-- Run 05:00 Vietnam time on DBT_WH (XSMALL, auto-suspend). The procedure raises an error when the
-- marker is missing or the load fails, so the run shows as FAILED in task history. Failed loads are
-- retried by the monitor task (script 33), not by the task itself. Tasks never overwrite data.
CREATE OR REPLACE TASK LOAD_BRANCHES_TASK
    WAREHOUSE = DBT_WH
    SCHEDULE = 'USING CRON 0 5 * * * Asia/Ho_Chi_Minh'
    COMMENT = 'Daily load of RAW.CORE_BANKING.BRANCHES (job LOAD_BRANCHES)'
AS
    CALL OPS.LOAD_DATASET('LOAD_BRANCHES');

CREATE OR REPLACE TASK LOAD_CUSTOMERS_TASK
    WAREHOUSE = DBT_WH
    SCHEDULE = 'USING CRON 0 5 * * * Asia/Ho_Chi_Minh'
    COMMENT = 'Daily load of RAW.CORE_BANKING.CUSTOMERS (job LOAD_CUSTOMERS)'
AS
    CALL OPS.LOAD_DATASET('LOAD_CUSTOMERS');

CREATE OR REPLACE TASK LOAD_ACCOUNTS_TASK
    WAREHOUSE = DBT_WH
    SCHEDULE = 'USING CRON 0 5 * * * Asia/Ho_Chi_Minh'
    COMMENT = 'Daily load of RAW.CORE_BANKING.ACCOUNTS (job LOAD_ACCOUNTS)'
AS
    CALL OPS.LOAD_DATASET('LOAD_ACCOUNTS');

CREATE OR REPLACE TASK LOAD_TRANSACTIONS_TASK
    WAREHOUSE = DBT_WH
    SCHEDULE = 'USING CRON 0 5 * * * Asia/Ho_Chi_Minh'
    COMMENT = 'Daily load of RAW.CORE_BANKING.TRANSACTIONS (job LOAD_TRANSACTIONS)'
AS
    CALL OPS.LOAD_DATASET('LOAD_TRANSACTIONS');

-- 2) One-time privilege (ACCOUNTADMIN) so SYSADMIN can run tasks ------------------
-- Skip if it was already granted when the old LOAD_BRANCHES_TASK was set up.
USE ROLE ACCOUNTADMIN;
GRANT EXECUTE TASK ON ACCOUNT TO ROLE SYSADMIN;
USE ROLE SYSADMIN;

-- 3) Test manually, then switch the schedules on -----------------------------------
-- Initial load of one date (the 2026-10-18 snapshot), per job:
--   CALL OPS.LOAD_DATASET('LOAD_BRANCHES',     '2026-10-18'::DATE);
--   CALL OPS.LOAD_DATASET('LOAD_CUSTOMERS',    '2026-10-18'::DATE);
--   CALL OPS.LOAD_DATASET('LOAD_ACCOUNTS',     '2026-10-18'::DATE);
--   CALL OPS.LOAD_DATASET('LOAD_TRANSACTIONS', '2026-10-18'::DATE);
-- Dry run of a task (loads yesterday relative to now):
--   EXECUTE TASK LOAD_BRANCHES_TASK;
-- Check results:
--   SELECT * FROM OPS.LOAD_LOG ORDER BY LOG_ID DESC;
--   SELECT * FROM TABLE(INFORMATION_SCHEMA.TASK_HISTORY(TASK_NAME => 'LOAD_BRANCHES_TASK')) ORDER BY SCHEDULED_TIME DESC;
-- Enable the daily schedules (tasks are created suspended):
--   ALTER TASK LOAD_BRANCHES_TASK     RESUME;
--   ALTER TASK LOAD_CUSTOMERS_TASK    RESUME;
--   ALTER TASK LOAD_ACCOUNTS_TASK     RESUME;
--   ALTER TASK LOAD_TRANSACTIONS_TASK RESUME;
-- Do not resume the old CORE_BANKING.LOAD_BRANCHES_TASK from script 31 at the same time.
