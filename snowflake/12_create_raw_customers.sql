-- 01_create_raw_customers.sql
-- Landing table for the daily customers snapshot feed (CSV in GCS).
-- Append-only; all source columns are VARCHAR so a bad value never fails the load.
-- Typing, dedup and row_hash happen in dbt staging.

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA CORE_BANKING;

CREATE TABLE IF NOT EXISTS CUSTOMERS (
    -- source columns (as delivered in the CSV)
    CUSTOMER_ID        VARCHAR,
    FIRST_NAME         VARCHAR,
    LAST_NAME          VARCHAR,
    DATE_OF_BIRTH      VARCHAR,
    NATIONAL_ID        VARCHAR,
    EMAIL              VARCHAR,
    PHONE              VARCHAR,
    ADDRESS_LINE       VARCHAR,
    CITY               VARCHAR,
    PROVINCE           VARCHAR,
    BRANCH_CODE        VARCHAR,
    SEGMENT            VARCHAR,
    KYC_STATUS         VARCHAR,
    CUSTOMER_STATUS    VARCHAR,
    OPEN_DATE          VARCHAR,

    -- load metadata
    _SNAPSHOT_DATE     DATE           COMMENT 'Business date of the feed',
    _SOURCE_FILE       VARCHAR        COMMENT 'METADATA$FILENAME',
    _FILE_ROW_NUMBER   NUMBER         COMMENT 'METADATA$FILE_ROW_NUMBER',
    _LOADED_AT         TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP() COMMENT 'Load time',
    _BATCH_ID          VARCHAR        COMMENT 'Run identifier, used for idempotency checks'
)
COMMENT = 'RAW customers snapshot feed, append-only, one full snapshot per _SNAPSHOT_DATE';

-- Time Travel retention for backfill / restore demo (stateful merger pattern)
ALTER TABLE CUSTOMERS SET DATA_RETENTION_TIME_IN_DAYS = 7;