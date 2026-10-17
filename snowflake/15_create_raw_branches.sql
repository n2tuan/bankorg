-- 05_create_raw_branches.sql
-- Landing table for the branches reference snapshot (CSV in GCS).
-- Append-only; all source columns are VARCHAR so a bad value never fails the load.
-- Used for the branch_code relationship test and the row access policy mapping.

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA CORE_BANKING;

CREATE TABLE IF NOT EXISTS BRANCHES (
    -- source columns (as delivered in the CSV)
    BRANCH_CODE        VARCHAR,
    BRANCH_NAME        VARCHAR,
    REGION             VARCHAR        COMMENT 'e.g. NORTH / CENTRAL / SOUTH',
    CITY               VARCHAR,
    PROVINCE           VARCHAR,
    ADDRESS_LINE       VARCHAR,
    BRANCH_TYPE        VARCHAR        COMMENT 'e.g. HEAD_OFFICE / FULL_SERVICE / SATELLITE',
    BRANCH_STATUS      VARCHAR        COMMENT 'e.g. ACTIVE / CLOSED',
    OPEN_DATE          VARCHAR,
    CLOSE_DATE         VARCHAR,

    -- load metadata
    _SNAPSHOT_DATE     DATE           COMMENT 'Business date of the feed',
    _SOURCE_FILE       VARCHAR        COMMENT 'METADATA$FILENAME',
    _FILE_ROW_NUMBER   NUMBER         COMMENT 'METADATA$FILE_ROW_NUMBER',
    _LOADED_AT         TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP() COMMENT 'Load time',
    _BATCH_ID          VARCHAR        COMMENT 'Run identifier, used for idempotency checks'
)
COMMENT = 'RAW branches reference snapshot, append-only, one full snapshot per _SNAPSHOT_DATE';

-- Time Travel retention for backfill / restore demo (stateful merger pattern)
ALTER TABLE BRANCHES SET DATA_RETENTION_TIME_IN_DAYS = 7;