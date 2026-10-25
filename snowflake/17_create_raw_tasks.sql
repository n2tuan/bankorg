-- 16_create_raw_tasks.sql
-- The tasks of the RAW layer, on their own warehouse LOAD_WH:
--   1) the warehouse
--   2) one daily load task per feed, each calling the generic procedure OPS.LOAD_DATASET (script 15);
--      each task passes the snapshot date to load: yesterday in Vietnam time (today - 1 day, set in the CALL);
--      all other settings come from OPS.LOAD_JOB_CONFIG
--   3) the monitor task, which runs OPS.MONITOR_LOAD_JOBS (script 16): retries failed loads and alerts
-- Run order: 13 (config + log), 14 (stage + file formats), 15 and 16 (procedures), then this script.

USE ROLE SYSADMIN;

-- 1) Warehouse -----------------------------------------------------------------
-- LOAD_WH runs the load tasks and the monitor task. SYSADMIN creates and owns it, so no grant is needed.
CREATE WAREHOUSE IF NOT EXISTS LOAD_WH
    WITH WAREHOUSE_SIZE = 'XSMALL'
         AUTO_SUSPEND = 60
         AUTO_RESUME = TRUE
         INITIALLY_SUSPENDED = TRUE
    COMMENT = 'RAW load tasks and monitor task';

USE DATABASE PRD_RAW;
USE SCHEMA OPS;

-- 2) Load tasks --------------------------------------------------------------
-- Run 05:00 Vietnam time on LOAD_WH (XSMALL, auto-suspend). The procedure raises an error when the
-- marker is missing or the load fails, so the run shows as FAILED in task history. Failed loads are
-- retried by the monitor task (section 3), not by the task itself. Tasks never overwrite data.
CREATE OR REPLACE TASK LOAD_BRANCHES_TASK
    WAREHOUSE = LOAD_WH
    SCHEDULE = 'USING CRON 0 5 * * * Asia/Ho_Chi_Minh'
    COMMENT = 'Daily load of RAW.CORE_BANKING.BRANCHES (job LOAD_BRANCHES)'
AS
    CALL OPS.LOAD_DATASET('LOAD_BRANCHES', DATEADD(day, -1, CONVERT_TIMEZONE('Asia/Ho_Chi_Minh', CURRENT_TIMESTAMP())::DATE));

CREATE OR REPLACE TASK LOAD_CUSTOMERS_TASK
    WAREHOUSE = LOAD_WH
    SCHEDULE = 'USING CRON 0 5 * * * Asia/Ho_Chi_Minh'
    COMMENT = 'Daily load of RAW.CORE_BANKING.CUSTOMERS (job LOAD_CUSTOMERS)'
AS
    CALL OPS.LOAD_DATASET('LOAD_CUSTOMERS', DATEADD(day, -1, CONVERT_TIMEZONE('Asia/Ho_Chi_Minh', CURRENT_TIMESTAMP())::DATE));

CREATE OR REPLACE TASK LOAD_ACCOUNTS_TASK
    WAREHOUSE = LOAD_WH
    SCHEDULE = 'USING CRON 0 5 * * * Asia/Ho_Chi_Minh'
    COMMENT = 'Daily load of RAW.CORE_BANKING.ACCOUNTS (job LOAD_ACCOUNTS)'
AS
    CALL OPS.LOAD_DATASET('LOAD_ACCOUNTS', DATEADD(day, -1, CONVERT_TIMEZONE('Asia/Ho_Chi_Minh', CURRENT_TIMESTAMP())::DATE));

CREATE OR REPLACE TASK LOAD_TRANSACTIONS_TASK
    WAREHOUSE = LOAD_WH
    SCHEDULE = 'USING CRON 0 5 * * * Asia/Ho_Chi_Minh'
    COMMENT = 'Daily load of RAW.CORE_BANKING.TRANSACTIONS (job LOAD_TRANSACTIONS)'
AS
    CALL OPS.LOAD_DATASET('LOAD_TRANSACTIONS', DATEADD(day, -1, CONVERT_TIMEZONE('Asia/Ho_Chi_Minh', CURRENT_TIMESTAMP())::DATE));

-- 3) Monitor task -------------------------------------------------------------------
-- Starts at 06:00 Vietnam time, after the 05:00 load tasks, and repeats every hour until 23:00.
-- Defaults of the procedure are used: at most 10 retries per run, stop after 3 failures in a row, no email.
-- To send the alert digest, add the notification integration and a verified recipient to the CALL, e.g.
--   CALL OPS.MONITOR_LOAD_JOBS(10, 3, '<notification integration>', '<verified email>');
-- (a task body is changed by recreating the task, so keep the address out of the repo and edit it in Snowflake).
-- A task never starts a new run while its previous run is still going (ALLOW_OVERLAPPING_EXECUTION = FALSE).
CREATE OR REPLACE TASK MONITOR_LOAD_JOBS_TASK
    WAREHOUSE = LOAD_WH
    SCHEDULE = 'USING CRON 0 6-23 * * * Asia/Ho_Chi_Minh'
    COMMENT = 'Hourly 06:00-23:00: retry failed RAW loads and alert on permanent errors / exhausted retries'
AS
    CALL OPS.MONITOR_LOAD_JOBS();

-- 4) One-time privilege (ACCOUNTADMIN) so SYSADMIN can run tasks ------------------
-- Skip if it was already granted.
USE ROLE ACCOUNTADMIN;
GRANT EXECUTE TASK ON ACCOUNT TO ROLE SYSADMIN;
USE ROLE SYSADMIN;

-- 5) Switch the schedules on ---------------------------------------------------------
-- CREATE OR REPLACE TASK leaves a task suspended, so every run of this script resumes them again
-- (resuming a task that is already started is harmless).
ALTER TASK LOAD_BRANCHES_TASK     RESUME;
ALTER TASK LOAD_CUSTOMERS_TASK    RESUME;
ALTER TASK LOAD_ACCOUNTS_TASK     RESUME;
ALTER TASK LOAD_TRANSACTIONS_TASK RESUME;
ALTER TASK MONITOR_LOAD_JOBS_TASK RESUME;

-- 6) Test by hand ---------------------------------------------------------------------
-- Initial load of one date (the 2026-10-18 snapshot), per job:
--   CALL OPS.LOAD_DATASET('LOAD_BRANCHES',     '2026-10-18'::DATE);
--   CALL OPS.LOAD_DATASET('LOAD_CUSTOMERS',    '2026-10-18'::DATE);
--   CALL OPS.LOAD_DATASET('LOAD_ACCOUNTS',     '2026-10-18'::DATE);
--   CALL OPS.LOAD_DATASET('LOAD_TRANSACTIONS', '2026-10-18'::DATE);
-- Run a task now (it loads yesterday, relative to now):
--   EXECUTE TASK LOAD_BRANCHES_TASK;
-- Run the monitor once by hand, or its task:
--   CALL OPS.MONITOR_LOAD_JOBS();
--   EXECUTE TASK MONITOR_LOAD_JOBS_TASK;
-- Check results:
--   SELECT * FROM OPS.LOAD_LOG ORDER BY LOG_ID DESC;
--   SELECT * FROM OPS.MONITOR_LOG ORDER BY RUN_ID DESC;
--   SELECT * FROM TABLE(INFORMATION_SCHEMA.TASK_HISTORY(TASK_NAME => 'LOAD_BRANCHES_TASK')) ORDER BY SCHEDULED_TIME DESC;
-- Stop the schedules (e.g. before a reset):
--   ALTER TASK LOAD_BRANCHES_TASK     SUSPEND;   (same for the other four tasks)
