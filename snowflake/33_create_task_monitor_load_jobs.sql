-- 33_create_task_monitor_load_jobs.sql
-- Task that runs the monitor procedure OPS.MONITOR_LOAD_JOBS (script 31): retries failed loads and alerts.
-- Starts at 06:00 Vietnam time, after the 05:00 load tasks (script 32), and repeats every hour until 23:00.
-- Run order: 13, 22, 30, 31, 32 (it creates LOAD_WH), then this script.

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA OPS;

-- 1) Task ---------------------------------------------------------------------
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

-- 2) One-time privilege (ACCOUNTADMIN) so SYSADMIN can run tasks ------------------
-- Skip if it was already granted for the load tasks (script 32).
USE ROLE ACCOUNTADMIN;
GRANT EXECUTE TASK ON ACCOUNT TO ROLE SYSADMIN;
USE ROLE SYSADMIN;

-- 3) Test manually, then switch the schedule on -----------------------------------
-- Run the monitor once by hand:
--   CALL OPS.MONITOR_LOAD_JOBS();
-- Or run the task itself:
--   EXECUTE TASK MONITOR_LOAD_JOBS_TASK;
-- Check results:
--   SELECT * FROM OPS.MONITOR_LOG ORDER BY RUN_ID DESC;
--   SELECT * FROM OPS.LOAD_LOG ORDER BY LOG_ID DESC;
--   SELECT * FROM TABLE(INFORMATION_SCHEMA.TASK_HISTORY(TASK_NAME => 'MONITOR_LOAD_JOBS_TASK')) ORDER BY SCHEDULED_TIME DESC;
-- Enable the hourly schedule (tasks are created suspended):
--   ALTER TASK MONITOR_LOAD_JOBS_TASK RESUME;
