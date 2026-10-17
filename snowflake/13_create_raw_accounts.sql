-- 02_create_raw_accounts.sql
-- Landing table for the daily accounts snapshot feed (CSV in GCS).
-- Append-only; all source columns are VARCHAR so a bad value never fails the load.
-- Typing, dedup and row_hash happen in dbt staging.

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA CORE_BANKING;

CREATE TABLE IF NOT EXISTS ACCOUNTS (
    -- source columns (as delivered in the CSV)
    ACCOUNT_ID         VARCHAR,
    CUSTOMER_ID        VARCHAR        COMMENT 'Links to CUSTOMERS.CUSTOMER_ID',
    ACCOUNT_NUMBER     VARCHAR,
    ACCOUNT_TYPE       VARCHAR        COMMENT 'e.g. SAVINGS / CHECKING / LOAN / CREDIT_CARD',
    ACCOUNT_STATUS     VARCHAR        COMMENT 'e.g. ACTIVE / DORMANT / FROZEN / CLOSED',
    CURRENCY           VARCHAR,
    CURRENT_BALANCE    VARCHAR,
    CREDIT_LIMIT       VARCHAR,
    INTEREST_RATE      VARCHAR,
    BRANCH_CODE        VARCHAR        COMMENT 'Drives the row access policy',
    OPEN_DATE          VARCHAR,
    CLOSE_DATE         VARCHAR,

    -- load metadata
    _SNAPSHOT_DATE     DATE           COMMENT 'Business date of the feed',
    _SOURCE_FILE       VARCHAR        COMMENT 'METADATA$FILENAME',
    _FILE_ROW_NUMBER   NUMBER         COMMENT 'METADATA$FILE_ROW_NUMBER',
    _LOADED_AT         TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP() COMMENT 'Load time',
    _BATCH_ID          VARCHAR        COMMENT 'Run identifier, used for idempotency checks'
)
COMMENT = 'RAW accounts snapshot feed, append-only, one full snapshot per _SNAPSHOT_DATE';

-- Time Travel retention for backfill / restore demo (stateful merger pattern)
ALTER TABLE ACCOUNTS SET DATA_RETENTION_TIME_IN_DAYS = 7;