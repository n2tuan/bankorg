-- 13_create_raw_ops_job_config_and_log.sql
-- Operational tables in PRD_RAW.OPS (not source data):
--   1) LOAD_JOB_CONFIG: one row per load job, read by the load procedure and the monitor
--   2) MONITOR_LOG: one row per monitor run, written by the monitor procedure
--   3) LOAD_LOG: one row per job run, written by the load procedure (created last: it points to the two tables above)
--   4) IS_SESSION_ALIVE: tells the load procedure and the monitor whether a logged run is still executing

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA OPS;

-- 1) Job configuration -------------------------------------------------------
-- IF NOT EXISTS + MERGE below: re-running this script never overwrites values edited in the table.
CREATE TABLE IF NOT EXISTS LOAD_JOB_CONFIG (
    JOB_ID                NUMBER        AUTOINCREMENT COMMENT 'Surrogate key, generated on insert',
    JOB_NAME              VARCHAR       NOT NULL COMMENT 'Job name, e.g. LOAD_BRANCHES. To change a job: disable the row (ENABLED = FALSE) and insert a new one',
    DATASET               VARCHAR       NOT NULL COMMENT 'Feed name, written to LOAD_LOG.DATASET',
    ENABLED               BOOLEAN       DEFAULT TRUE COMMENT 'FALSE = job and monitor ignore it',

    -- source (Cloudflare R2)
    SOURCE_STAGE          VARCHAR       COMMENT 'External stage holding the feeds',
    SOURCE_FOLDER         VARCHAR       COMMENT 'Dataset folder; files live in <folder>/snapshot_date=YYYY-MM-DD/',
    FILE_FORMAT           VARCHAR       COMMENT 'File format used by COPY INTO',
    FILE_PATTERN          VARCHAR       COMMENT 'Regex (not a glob) of the data files, matched against the file path, e.g. .*branches[^/]*[.]csv; keeps the marker and stray files out',
    MARKER_FILE           VARCHAR       COMMENT 'Readiness marker file name in the date folder',

    -- target
    TARGET_DATABASE       VARCHAR       COMMENT 'Database of the RAW table loaded by COPY INTO',
    TARGET_SCHEMA         VARCHAR       COMMENT 'Schema of the RAW table',
    TARGET_TABLE          VARCHAR       COMMENT 'Name of the RAW table',
    EXCLUDE_COLUMNS       VARCHAR       COMMENT 'Comma separated target columns the load must not fill from the CSV, e.g. COL_A, COL_B. NULL = none. Columns starting with _ are always excluded (load metadata)',

    -- run rules
    ALLOW_OVERWRITE       BOOLEAN       DEFAULT FALSE COMMENT 'TRUE = a manual CALL with overwrite may delete and reload a date',
    STALE_AFTER_MINUTES   NUMBER        DEFAULT 60 COMMENT 'A PENDING / RUNNING log row older than this is treated as dead, unless its session still has a running query',

    -- monitor / retry rules
    MAX_RETRIES           NUMBER        DEFAULT 5 COMMENT 'Attempts per date before the monitor gives up and alerts',
    RETRY_BACKOFF_MINUTES NUMBER        DEFAULT 30 COMMENT 'Minimum wait after a failed attempt before the monitor retries',
    RETRY_WINDOW_DAYS     NUMBER        DEFAULT 7 COMMENT 'Monitor looks at the last N dates only',
    ALERT_ENABLED         BOOLEAN       DEFAULT TRUE COMMENT 'TRUE = send an alert when the job gives up or fails permanently',

    NOTES                 VARCHAR,
    CREATED_AT            TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),
    UPDATED_AT            TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(),
    -- the key is informational only, Snowflake does not enforce it
    CONSTRAINT PK_LOAD_JOB_CONFIG PRIMARY KEY (JOB_ID)
)
COMMENT = 'Load job configuration, one row per job';

-- Seed: the 4 core banking jobs. transactions is a CDC feed, so overwrite is not allowed.
MERGE INTO LOAD_JOB_CONFIG t
USING (
    SELECT * FROM VALUES
        ('LOAD_BRANCHES',     'branches',     '@PRD_RAW.CORE_BANKING.R2_CORE_BANKING_STG', 'branches',     'PRD_RAW', 'CORE_BANKING', 'BRANCHES', '.*branches[^/]*[.]csv',     TRUE,  60,  'Reference snapshot'),
        ('LOAD_CUSTOMERS',    'customers',    '@PRD_RAW.CORE_BANKING.R2_CORE_BANKING_STG', 'customers',    'PRD_RAW', 'CORE_BANKING', 'CUSTOMERS', '.*customers[^/]*[.]csv',    TRUE,  60,  'Daily full snapshot'),
        ('LOAD_ACCOUNTS',     'accounts',     '@PRD_RAW.CORE_BANKING.R2_CORE_BANKING_STG', 'accounts',     'PRD_RAW', 'CORE_BANKING', 'ACCOUNTS', '.*accounts[^/]*[.]csv',     TRUE,  60,  'Daily full snapshot'),
        ('LOAD_TRANSACTIONS', 'transactions', '@PRD_RAW.CORE_BANKING.R2_CORE_BANKING_STG', 'transactions', 'PRD_RAW', 'CORE_BANKING', 'TRANSACTIONS', '.*transactions[^/]*[.]csv', FALSE, 120, 'Daily CDC delta, append-only, no overwrite')
        AS v (JOB_NAME, DATASET, SOURCE_STAGE, SOURCE_FOLDER, TARGET_DATABASE, TARGET_SCHEMA, TARGET_TABLE, FILE_PATTERN, ALLOW_OVERWRITE, STALE_AFTER_MINUTES, NOTES)
) s
ON t.JOB_NAME = s.JOB_NAME
WHEN NOT MATCHED THEN INSERT (
    JOB_NAME, DATASET, SOURCE_STAGE, SOURCE_FOLDER, FILE_FORMAT, FILE_PATTERN, MARKER_FILE,
    TARGET_DATABASE, TARGET_SCHEMA, TARGET_TABLE,
    ALLOW_OVERWRITE, STALE_AFTER_MINUTES, NOTES
) VALUES (
    s.JOB_NAME, s.DATASET, s.SOURCE_STAGE, s.SOURCE_FOLDER, 'PRD_RAW.CORE_BANKING.CSV_FF', s.FILE_PATTERN, '_SUCCESS.json',
    s.TARGET_DATABASE, s.TARGET_SCHEMA, s.TARGET_TABLE,
    s.ALLOW_OVERWRITE, s.STALE_AFTER_MINUTES, s.NOTES
);

-- 2) Monitor run log ---------------------------------------------------------
-- One row per run of the monitor procedure (OPS.MONITOR_LOAD_JOBS): what it checked, retried and alerted.
-- IF NOT EXISTS: running this script again must keep the log (a replaced log would make the loader load a
-- date a second time and duplicate its RAW rows).
CREATE TABLE IF NOT EXISTS MONITOR_LOG (
    RUN_ID            NUMBER AUTOINCREMENT COMMENT 'Monitor run number',
    STARTED_AT        TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP() COMMENT 'When the monitor run started',
    FINISHED_AT       TIMESTAMP_LTZ COMMENT 'When the run ended, NULL while running or if it crashed',
    STATUS            VARCHAR        COMMENT 'RUNNING / OK / ERROR (ERROR = the monitor itself failed, see MESSAGE)',
    ABANDONED_CLOSED  NUMBER         COMMENT 'PENDING / RUNNING log rows closed as abandoned',
    DATES_CHECKED     NUMBER         COMMENT 'Job + date pairs examined',
    RETRY_CANDIDATES  NUMBER         COMMENT 'Pairs in state RETRY at the start of the run',
    RETRIED           NUMBER         COMMENT 'LOAD_DATASET calls made',
    RETRIED_OK        NUMBER         COMMENT 'Retries that ended OK',
    RETRIED_FAILED    NUMBER         COMMENT 'Retries that raised an error',
    ALERTS            NUMBER         COMMENT 'Dates alerted in this run (permanent error or gave up)',
    EMAIL_STATUS      VARCHAR        COMMENT 'sent / no alerts / not configured / FAILED: <error>',
    STOPPED_EARLY     BOOLEAN        COMMENT 'TRUE = stopped retrying (failures in a row or per-run cap)',
    MESSAGE           VARCHAR        COMMENT 'Summary text or the error message',
    CONSTRAINT PK_MONITOR_LOG PRIMARY KEY (RUN_ID)  -- informational only, Snowflake does not enforce it
)
COMMENT = 'Monitor run log, one row per run of MONITOR_LOAD_JOBS';

-- 3) Run log -----------------------------------------------------------------
-- One row per load procedure run (also for SKIPPED and ERROR runs). The procedure inserts the row as
-- PENDING when it starts, sets RUNNING when it begins loading, then updates it to OK / SKIPPED / ERROR.
-- IF NOT EXISTS for the same reason as MONITOR_LOG: LOAD_LOG is what stops a date from being loaded twice.
CREATE TABLE IF NOT EXISTS LOAD_LOG (
    LOG_ID          NUMBER AUTOINCREMENT,
    JOB_ID          NUMBER NOT NULL COMMENT 'Job that produced this run, FK to LOAD_JOB_CONFIG.JOB_ID',
    MONITOR_RUN_ID  NUMBER         COMMENT 'Monitor run that started this attempt, FK to MONITOR_LOG.RUN_ID; NULL = started by the load task or by hand',
    DATASET         VARCHAR        COMMENT 'Feed name, e.g. branches / customers / accounts / transactions',
    SNAPSHOT_DATE   DATE           COMMENT 'Business date that was loaded',
    ATTEMPT_NO      NUMBER         COMMENT 'Attempt number for this DATASET + SNAPSHOT_DATE: 1 = first run, 2+ = later runs (retries, manual reruns)',
    STATUS          VARCHAR        COMMENT 'PENDING (started) / RUNNING (loading) / OK / SKIPPED / ERROR',
    ROWS_LOADED     NUMBER         COMMENT 'Rows loaded by COPY INTO, 0 when skipped or failed',
    MESSAGE         VARCHAR        COMMENT 'Result text or error message',
    ERROR_CODE      NUMBER         COMMENT 'SQLCODE of the failure, NULL when OK or SKIPPED',
    IS_RETRYABLE    BOOLEAN        COMMENT 'TRUE = the monitor may retry (missing marker, transient error); FALSE = needs a fix first; NULL when OK',
    BATCH_ID        VARCHAR        COMMENT 'Same value as RAW _BATCH_ID, NULL when nothing was loaded',
    LOGGED_AT       TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP() COMMENT 'When the attempt started (row inserted)',
    FINISHED_AT     TIMESTAMP_LTZ COMMENT 'When the attempt ended, NULL while PENDING / RUNNING',
    SQL_TEXT        VARCHAR        COMMENT 'Generated DELETE (overwrite only) and COPY INTO statements of this attempt',
    ALERTED_AT      TIMESTAMP_LTZ COMMENT 'Set by the monitor when it alerted about this row (permanent error or gave up), so it alerts once',
    SESSION_ID      NUMBER         COMMENT 'Snowflake session that runs the attempt (CURRENT_SESSION()); a PENDING / RUNNING row whose session still has a running query is alive, however old it is',
    -- keys are informational only, Snowflake does not enforce them
    CONSTRAINT PK_LOAD_LOG PRIMARY KEY (LOG_ID),
    CONSTRAINT FK_LOAD_LOG_JOB FOREIGN KEY (JOB_ID) REFERENCES LOAD_JOB_CONFIG (JOB_ID),
    CONSTRAINT FK_LOAD_LOG_MONITOR FOREIGN KEY (MONITOR_RUN_ID) REFERENCES MONITOR_LOG (RUN_ID)
)
COMMENT = 'Load job run log, one row per procedure run, status updated as the run progresses';

-- 4) Is a logged run still executing? -------------------------------------------
-- A run's own CALL stays RUNNING in its session until the procedure ends, so "the session has a running
-- query" means the run is alive. The query id of that CALL is not available inside the procedure,
-- which is why LOAD_LOG keeps the session id. FALSE for NULL (rows written before SESSION_ID existed),
-- for the current session (an earlier call of this session has already ended) and when the history
-- cannot be read: the caller then falls back to the age rule (STALE_AFTER_MINUTES).
CREATE OR REPLACE PROCEDURE IS_SESSION_ALIVE(P_SESSION_ID NUMBER)
RETURNS BOOLEAN
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
    v_running NUMBER DEFAULT 0;
BEGIN
    IF (P_SESSION_ID IS NULL OR P_SESSION_ID = CURRENT_SESSION()::NUMBER) THEN
        RETURN FALSE;
    END IF;
    SELECT COUNT(*) INTO :v_running
        FROM TABLE(PRD_RAW.INFORMATION_SCHEMA.QUERY_HISTORY_BY_SESSION(SESSION_ID => :P_SESSION_ID, RESULT_LIMIT => 10000))
        WHERE EXECUTION_STATUS IN ('RUNNING', 'QUEUED', 'BLOCKED', 'RESUMING_WAREHOUSE');
    RETURN v_running > 0;
EXCEPTION
    WHEN OTHER THEN
        RETURN FALSE;
END;
$$;

-- Check by hand (session id of a PENDING / RUNNING row):
--   SELECT LOG_ID, SESSION_ID, STATUS, LOGGED_AT FROM OPS.LOAD_LOG WHERE STATUS IN ('PENDING', 'RUNNING');
--   CALL OPS.IS_SESSION_ALIVE(<session id>);
