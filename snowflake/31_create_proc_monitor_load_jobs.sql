-- 31_create_proc_monitor_load_jobs.sql
-- Monitor for all RAW load jobs: OPS.MONITOR_LOAD_JOBS retries failed loads and alerts when a job needs a person.
-- Reads OPS.LOAD_JOB_CONFIG (rules per job) and OPS.LOAD_LOG (history), calls OPS.LOAD_DATASET (script 30).
-- Run order: 13, 22, 30, then this script. The task that runs it is created separately.
--
-- For every enabled job and each of the last RETRY_WINDOW_DAYS expected dates, the state is:
--   NOT_RUN    no log row at all (the load task never ran for this date)  -> ignored, not retried
--   DONE       an OK row exists
--   RUNNING    a PENDING / RUNNING row younger than STALE_AFTER_MINUTES exists
--   PERMANENT  the last attempt failed with IS_RETRYABLE = FALSE      -> alert, no retry
--   GAVE_UP    failed attempts >= MAX_RETRIES                         -> alert, no retry
--   WAIT       the last attempt ended less than RETRY_BACKOFF_MINUTES ago
--   RETRY      none of the above (missing marker, retryable error)        -> call LOAD_DATASET
-- Each PERMANENT / GAVE_UP date is alerted once (LOAD_LOG.ALERTED_AT).

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA OPS;

-- P_MAX_RETRIES_PER_RUN: at most this many retries per monitor run (retries run one after another).
-- P_STOP_AFTER_FAILURES: stop retrying after this many failures in a row (probably a shared cause).
-- P_EMAIL_INTEGRATION / P_EMAIL_TO: notification integration and recipients for the alert digest;
--   NULL = no email, the alerts are still marked in LOAD_LOG and shown in the return value.
CREATE OR REPLACE PROCEDURE MONITOR_LOAD_JOBS(
    P_MAX_RETRIES_PER_RUN NUMBER  DEFAULT 10,
    P_STOP_AFTER_FAILURES NUMBER  DEFAULT 3,
    P_EMAIL_INTEGRATION   VARCHAR DEFAULT NULL,
    P_EMAIL_TO            VARCHAR DEFAULT NULL
)
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
    v_tz        VARCHAR DEFAULT 'Asia/Ho_Chi_Minh';
    v_run_id    NUMBER;
    v_abandoned NUMBER  DEFAULT 0;
    v_checked   NUMBER  DEFAULT 0;
    v_cand      NUMBER  DEFAULT 0;
    v_stopped   BOOLEAN DEFAULT FALSE;
    v_summary   VARCHAR;
    v_alerts    NUMBER  DEFAULT 0;
    v_digest    VARCHAR;
    v_tried     NUMBER  DEFAULT 0;
    v_ok        NUMBER  DEFAULT 0;
    v_failed    NUMBER  DEFAULT 0;
    v_in_a_row  NUMBER  DEFAULT 0;
    v_res       VARCHAR;
    v_mail      VARCHAR DEFAULT 'not configured';
    c_retry CURSOR FOR
        SELECT JOB_NAME, SNAP FROM PRD_RAW.OPS.MONITOR_STATE_TMP WHERE ACTION = 'RETRY' ORDER BY SNAP, N_FAIL, JOB_ID;
BEGIN
    -- 0) Register this monitor run in MONITOR_LOG
    INSERT INTO PRD_RAW.OPS.MONITOR_LOG (STATUS) VALUES ('RUNNING');
    SELECT MAX(RUN_ID) INTO :v_run_id FROM PRD_RAW.OPS.MONITOR_LOG WHERE STATUS = 'RUNNING';

    -- 1) Runs that never finished (killed task, crash) stay PENDING / RUNNING: close them as retryable errors
    UPDATE PRD_RAW.OPS.LOAD_LOG l
        SET STATUS = 'ERROR', IS_RETRYABLE = TRUE, FINISHED_AT = CURRENT_TIMESTAMP(),
            MESSAGE = 'abandoned: no result after ' || c.STALE_AFTER_MINUTES || ' minutes'
        FROM PRD_RAW.OPS.LOAD_JOB_CONFIG c
        WHERE l.JOB_ID = c.JOB_ID
          AND l.STATUS IN ('PENDING', 'RUNNING')
          AND l.LOGGED_AT < DATEADD(minute, -1 * c.STALE_AFTER_MINUTES, CURRENT_TIMESTAMP());
    v_abandoned := SQLROWCOUNT;

    -- 2) State of every enabled job and expected date in its window
    CREATE OR REPLACE TEMPORARY TABLE PRD_RAW.OPS.MONITOR_STATE_TMP AS
    WITH dates AS (
        SELECT c.JOB_ID, c.JOB_NAME, c.MAX_RETRIES, c.RETRY_BACKOFF_MINUTES AS BACKOFF_MIN, c.ALERT_ENABLED,
               DATEADD(day, -1 * (c.DATE_OFFSET_DAYS + f.VALUE::NUMBER),
                       CONVERT_TIMEZONE(:v_tz, CURRENT_TIMESTAMP())::DATE) AS SNAP
        FROM PRD_RAW.OPS.LOAD_JOB_CONFIG c, LATERAL FLATTEN(INPUT => ARRAY_GENERATE_RANGE(0, c.RETRY_WINDOW_DAYS)) f
        WHERE c.ENABLED
    ),
    agg AS (
        SELECT JOB_ID, SNAPSHOT_DATE,
               COUNT_IF(STATUS = 'OK') AS N_OK,
               COUNT_IF(STATUS IN ('SKIPPED', 'ERROR')) AS N_FAIL,
               COUNT_IF(STATUS IN ('PENDING', 'RUNNING')) AS N_ACTIVE
        FROM PRD_RAW.OPS.LOAD_LOG GROUP BY JOB_ID, SNAPSHOT_DATE
    ),
    latest AS (
        SELECT JOB_ID, SNAPSHOT_DATE, LOG_ID, STATUS, IS_RETRYABLE, FINISHED_AT, MESSAGE, ALERTED_AT
        FROM PRD_RAW.OPS.LOAD_LOG
        QUALIFY ROW_NUMBER() OVER (PARTITION BY JOB_ID, SNAPSHOT_DATE ORDER BY LOG_ID DESC) = 1
    )
    SELECT d.JOB_ID, d.JOB_NAME, d.SNAP, d.ALERT_ENABLED,
           COALESCE(a.N_FAIL, 0) AS N_FAIL,
           l.LOG_ID AS LAST_LOG_ID, l.MESSAGE AS LAST_MESSAGE, l.ALERTED_AT AS LAST_ALERTED_AT,
           CASE
               WHEN l.LOG_ID IS NULL THEN 'NOT_RUN'
               WHEN COALESCE(a.N_OK, 0) > 0 THEN 'DONE'
               WHEN COALESCE(a.N_ACTIVE, 0) > 0 THEN 'RUNNING'
               WHEN l.STATUS = 'ERROR' AND NOT COALESCE(l.IS_RETRYABLE, FALSE) THEN 'PERMANENT'
               WHEN COALESCE(a.N_FAIL, 0) >= d.MAX_RETRIES THEN 'GAVE_UP'
               WHEN l.FINISHED_AT > DATEADD(minute, -1 * d.BACKOFF_MIN, CURRENT_TIMESTAMP()) THEN 'WAIT'
               ELSE 'RETRY'
           END AS ACTION
    FROM dates d
    LEFT JOIN agg a    ON a.JOB_ID = d.JOB_ID AND a.SNAPSHOT_DATE = d.SNAP
    LEFT JOIN latest l ON l.JOB_ID = d.JOB_ID AND l.SNAPSHOT_DATE = d.SNAP;

    SELECT COUNT(*), COUNT_IF(ACTION = 'RETRY') INTO :v_checked, :v_cand FROM PRD_RAW.OPS.MONITOR_STATE_TMP;

    -- 3) Alert once for dates that need a person: permanent error, or retries used up
    SELECT COUNT(*),
           LISTAGG(JOB_NAME || ' ' || TO_VARCHAR(SNAP) || ' [' || ACTION || ']: ' || COALESCE(LAST_MESSAGE, 'no log row'),
                   '\n') WITHIN GROUP (ORDER BY SNAP, JOB_NAME)
        INTO :v_alerts, :v_digest
        FROM PRD_RAW.OPS.MONITOR_STATE_TMP
        WHERE ACTION IN ('PERMANENT', 'GAVE_UP') AND ALERT_ENABLED
          AND LAST_LOG_ID IS NOT NULL AND LAST_ALERTED_AT IS NULL;

    IF (v_alerts = 0) THEN
        v_mail := 'no alerts';
    ELSE
        UPDATE PRD_RAW.OPS.LOAD_LOG SET ALERTED_AT = CURRENT_TIMESTAMP()
            WHERE LOG_ID IN (SELECT LAST_LOG_ID FROM PRD_RAW.OPS.MONITOR_STATE_TMP
                             WHERE ACTION IN ('PERMANENT', 'GAVE_UP') AND ALERT_ENABLED
                               AND LAST_LOG_ID IS NOT NULL AND LAST_ALERTED_AT IS NULL);
        IF (P_EMAIL_INTEGRATION IS NOT NULL AND P_EMAIL_TO IS NOT NULL) THEN
            BEGIN
                CALL SYSTEM$SEND_EMAIL(:P_EMAIL_INTEGRATION, :P_EMAIL_TO,
                    'RAW load jobs need attention (' || v_alerts || ')', :v_digest);
                v_mail := 'email sent';
            EXCEPTION
                WHEN OTHER THEN
                    v_mail := 'email FAILED: ' || SQLERRM;
            END;
        END IF;
    END IF;

    -- 4) Retry one date at a time (LOAD_DATASET has its own overlap guard); one failing date never stops
    --    the others, but several failures in a row stop the run
    FOR rec IN c_retry DO
        IF (v_tried >= P_MAX_RETRIES_PER_RUN OR v_in_a_row >= P_STOP_AFTER_FAILURES) THEN
            BREAK;
        END IF;
        v_tried := v_tried + 1;
        BEGIN
            CALL PRD_RAW.OPS.LOAD_DATASET(:rec.JOB_NAME, :rec.SNAP, FALSE) INTO :v_res;
            IF (STARTSWITH(v_res, 'OK')) THEN
                v_ok := v_ok + 1;
                v_in_a_row := 0;
            END IF;
        EXCEPTION
            WHEN OTHER THEN
                v_failed := v_failed + 1;
                v_in_a_row := v_in_a_row + 1;
        END;
    END FOR;

    -- 5) Summary: stopped early = some RETRY dates were left for the next run (failures in a row or per-run cap)
    v_stopped := v_cand > v_tried;
    v_summary := 'abandoned closed: ' || v_abandoned || ', retried: ' || v_tried || ' (ok ' || v_ok || ', failed ' || v_failed
        || '), alerts: ' || v_alerts || ' (' || v_mail || ')'
        || IFF(v_stopped, ', stopped early: ' || (v_cand - v_tried) || ' date(s) left for the next run', '');
    UPDATE PRD_RAW.OPS.MONITOR_LOG
        SET STATUS = 'OK', FINISHED_AT = CURRENT_TIMESTAMP(), ABANDONED_CLOSED = :v_abandoned,
            DATES_CHECKED = :v_checked, RETRY_CANDIDATES = :v_cand, RETRIED = :v_tried, RETRIED_OK = :v_ok,
            RETRIED_FAILED = :v_failed, ALERTS = :v_alerts, EMAIL_STATUS = :v_mail,
            STOPPED_EARLY = :v_stopped, MESSAGE = :v_summary
        WHERE RUN_ID = :v_run_id;
    -- the monitor itself does not fail when a retry fails
    RETURN v_summary;

EXCEPTION
    -- The monitor itself failed (not a retry): record it and fail the task run
    WHEN OTHER THEN
        UPDATE PRD_RAW.OPS.MONITOR_LOG
            SET STATUS = 'ERROR', FINISHED_AT = CURRENT_TIMESTAMP(), MESSAGE = :SQLERRM
            WHERE RUN_ID = :v_run_id;
        RAISE;
END;
$$;

-- Usage (the task is created separately) ---------------------------------------------
--   CALL OPS.MONITOR_LOAD_JOBS();
--   CALL OPS.MONITOR_LOAD_JOBS(10, 3, '<notification integration>', '<verified email>');
--   Monitor history: SELECT * FROM OPS.MONITOR_LOG ORDER BY RUN_ID DESC;
--   What the monitor saw (same session only): SELECT * FROM OPS.MONITOR_STATE_TMP ORDER BY SNAP, JOB_NAME;
