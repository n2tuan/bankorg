-- 12_create_raw_core_banking_tables.sql
-- Landing tables for PRD_RAW.CORE_BANKING: CUSTOMERS, ACCOUNTS, TRANSACTIONS, BRANCHES.
-- All append-only; all source columns are VARCHAR so a bad value never fails the load.
-- Typing, dedup and row_hash happen in dbt staging.
-- PII columns carry the tag PRD_GOVERNANCE.MASKING.PII (created in 03), so the masking policies linked to
-- the tag apply from the first load. Run after 03.
-- CREATE TABLE IF NOT EXISTS skips tables that already exist: tag those once with the ALTER statements
-- kept in 23_tag_raw_pii_columns.sql.bak.

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA CORE_BANKING;

-- ============================================================
-- CUSTOMERS
-- Landing table for the daily customers snapshot feed (CSV in GCS).
-- Append-only; all source columns are VARCHAR so a bad value never fails the load.
-- Typing, dedup and row_hash happen in dbt staging.
-- ============================================================
CREATE TABLE IF NOT EXISTS CUSTOMERS (
    -- source columns (as delivered in the CSV)
    CUSTOMER_ID        VARCHAR,
    FIRST_NAME         VARCHAR        WITH TAG (PRD_GOVERNANCE.MASKING.PII = 'text'),
    LAST_NAME          VARCHAR        WITH TAG (PRD_GOVERNANCE.MASKING.PII = 'text'),
    DATE_OF_BIRTH      VARCHAR        WITH TAG (PRD_GOVERNANCE.MASKING.PII = 'date'),
    NATIONAL_ID        VARCHAR        WITH TAG (PRD_GOVERNANCE.MASKING.PII = 'identifier'),
    EMAIL              VARCHAR        WITH TAG (PRD_GOVERNANCE.MASKING.PII = 'email'),
    PHONE              VARCHAR        WITH TAG (PRD_GOVERNANCE.MASKING.PII = 'identifier'),
    ADDRESS_LINE       VARCHAR        WITH TAG (PRD_GOVERNANCE.MASKING.PII = 'text'),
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

-- ============================================================
-- ACCOUNTS
-- Landing table for the daily accounts snapshot feed (CSV in GCS).
-- Append-only; all source columns are VARCHAR so a bad value never fails the load.
-- Typing, dedup and row_hash happen in dbt staging.
-- ============================================================
CREATE TABLE IF NOT EXISTS ACCOUNTS (
    -- source columns (as delivered in the CSV)
    ACCOUNT_ID         VARCHAR,
    CUSTOMER_ID        VARCHAR        COMMENT 'Links to CUSTOMERS.CUSTOMER_ID',
    ACCOUNT_NUMBER     VARCHAR        WITH TAG (PRD_GOVERNANCE.MASKING.PII = 'identifier'),
    ACCOUNT_TYPE       VARCHAR        COMMENT 'SAVINGS / CHECKING / LOAN (customers), CASH / INTEREST_EXPENSE / FEE_INCOME (the bank''s own accounts)',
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

-- ============================================================
-- TRANSACTIONS
-- Landing table for the transactions CDC feed (CSV delta files in GCS).
-- Append-only: every change event is a new row, nothing is updated or deleted here.
-- Current state is derived downstream (latest event per TRANSACTION_ID).
-- All source columns are VARCHAR so a bad value never fails the load.
-- ============================================================
CREATE TABLE IF NOT EXISTS TRANSACTIONS (
    -- source columns (as delivered in the CSV)
    TRANSACTION_ID     VARCHAR,
    LEG_NO             VARCHAR        COMMENT 'Posting leg number inside the transaction (1, 2, ...); empty is read as 1',
    DIRECTION          VARCHAR        COMMENT 'DR = debit, CR = credit; one DR and one CR share a LEG_NO; empty is derived from TRANSACTION_TYPE in staging',
    ACCOUNT_ID         VARCHAR        COMMENT 'Links to ACCOUNTS.ACCOUNT_ID',
    TRANSACTION_TYPE   VARCHAR        COMMENT 'e.g. OPENING_BALANCE / DEPOSIT / WITHDRAWAL / TRANSFER_IN / TRANSFER_OUT / FEE / INTEREST',
    AMOUNT             VARCHAR,
    CURRENCY           VARCHAR,
    TRANSACTION_TS     VARCHAR        COMMENT 'When the transaction happened at the source',
    CHANNEL            VARCHAR        COMMENT 'e.g. ATM / BRANCH / ONLINE / MOBILE',
    TRANSACTION_STATUS VARCHAR        COMMENT 'e.g. PENDING / POSTED / REVERSED / FAILED',
    COUNTERPARTY_ACCOUNT VARCHAR      WITH TAG (PRD_GOVERNANCE.MASKING.PII = 'identifier'),
    DESCRIPTION        VARCHAR,

    -- CDC columns (as delivered by the source)
    CHANGE_TYPE        VARCHAR        COMMENT 'I = insert, U = update, D = delete',
    CHANGE_TS          VARCHAR        COMMENT 'When the change was made at the source',
    CHANGE_SEQ         VARCHAR        COMMENT 'Source sequence number, orders events with the same CHANGE_TS',

    -- load metadata
    _SNAPSHOT_DATE     DATE           COMMENT 'Business date of the delta (snapshot_date= folder)',
    _SOURCE_FILE       VARCHAR        COMMENT 'METADATA$FILENAME',
    _FILE_ROW_NUMBER   NUMBER         COMMENT 'METADATA$FILE_ROW_NUMBER',
    _LOADED_AT         TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP() COMMENT 'Load time',
    _BATCH_ID          VARCHAR        COMMENT 'Run identifier, used for idempotency checks'
)
COMMENT = 'RAW transactions CDC feed, append-only, one row per change event of one side (DR or CR) of a posting leg';

-- Time Travel retention for backfill / restore demo (stateful merger pattern)
ALTER TABLE TRANSACTIONS SET DATA_RETENTION_TIME_IN_DAYS = 7;

-- Stream that downstream tasks consume. APPEND_ONLY is enough because
-- this table only ever receives inserts.
CREATE STREAM IF NOT EXISTS TRANSACTIONS_STREAM
    ON TABLE TRANSACTIONS
    APPEND_ONLY = TRUE
    COMMENT = 'Change stream over RAW.TRANSACTIONS, consumed by the CDC task';

-- ============================================================
-- BRANCHES
-- Landing table for the branches reference snapshot (CSV in GCS).
-- Append-only; all source columns are VARCHAR so a bad value never fails the load.
-- Used for the branch_code relationship test and the row access policy mapping.
-- ============================================================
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
