-- 01_create_view_load_status.sql
-- The only object the website can read: one row per dataset and snapshot date for the last 30 days,
-- built from PRD_RAW.OPS.LOAD_LOG. It leaves out MESSAGE, SQL_TEXT, BATCH_ID, ERROR_CODE and the other
-- internal columns, so nothing but status, row count, attempts and duration leaves Snowflake.
-- Run after 13 (LOAD_LOG). SYSADMIN owns PRD_RAW.OPS, so it owns the view too.
--
-- Which row represents a dataset + date: the latest OK row if there is one, otherwise the latest row.
--   STATUS     OK / ERROR / SKIPPED, or RUNNING for a PENDING / RUNNING row still in progress
--   ATTEMPTS   all log rows of that dataset + date (retries and manual reruns included)

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA OPS;

-- SECURE hides the view definition from the grantee. COPY GRANTS keeps the grants to WEB_ROLE (script 03)
-- if this script is run again.
CREATE OR REPLACE SECURE VIEW V_LOAD_STATUS_PUBLIC
    COPY GRANTS
    COMMENT = 'Load status per dataset and date, last 30 days; the only object read by the website'
AS
WITH runs AS (
    SELECT
        DATASET,
        SNAPSHOT_DATE,
        STATUS,
        ROWS_LOADED,
        LOGGED_AT,
        FINISHED_AT,
        COUNT(*) OVER (PARTITION BY DATASET, SNAPSHOT_DATE) AS ATTEMPTS
    FROM PRD_RAW.OPS.LOAD_LOG
    WHERE SNAPSHOT_DATE >= DATEADD(DAY, -30, CURRENT_DATE())
)
SELECT
    SNAPSHOT_DATE,
    DATASET,
    IFF(STATUS IN ('PENDING', 'RUNNING'), 'RUNNING', STATUS) AS STATUS,
    ROWS_LOADED,
    ATTEMPTS,
    DATEDIFF('second', LOGGED_AT, FINISHED_AT)               AS DURATION_SECONDS
FROM runs
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY DATASET, SNAPSHOT_DATE
    ORDER BY IFF(STATUS = 'OK', 0, 1), LOGGED_AT DESC
) = 1;

-- Check: one row per dataset and date, newest first
SELECT * FROM V_LOAD_STATUS_PUBLIC ORDER BY SNAPSHOT_DATE DESC, DATASET LIMIT 20;
