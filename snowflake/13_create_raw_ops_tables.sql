-- 13_create_raw_ops_tables.sql
-- Operational tables in PRD_RAW.OPS (not source data): job run logs written by the load procedures.

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA OPS;

-- One row per load procedure run (also for SKIPPED and ERROR runs).
CREATE OR REPLACE TABLE LOAD_LOG (
    LOG_ID          NUMBER AUTOINCREMENT,
    DATASET         VARCHAR        COMMENT 'Feed name, e.g. branches / customers / accounts / transactions',
    SNAPSHOT_DATE   DATE           COMMENT 'Business date that was loaded',
    STATUS          VARCHAR        COMMENT 'OK / SKIPPED / ERROR',
    ROWS_LOADED     NUMBER         COMMENT 'Rows loaded by COPY INTO, 0 when skipped or failed',
    MESSAGE         VARCHAR        COMMENT 'Result text or error message',
    ERROR_CODE      NUMBER         COMMENT 'SQLCODE of the failure, NULL when OK or SKIPPED',
    IS_RETRYABLE    BOOLEAN        COMMENT 'TRUE = the monitor may retry (missing marker, transient error); FALSE = needs a fix first; NULL when OK',
    BATCH_ID        VARCHAR        COMMENT 'Same value as RAW _BATCH_ID, NULL when nothing was loaded',
    LOGGED_AT       TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP() COMMENT 'When the row was written'
)
COMMENT = 'Load job run log, append-only, one row per procedure run';
