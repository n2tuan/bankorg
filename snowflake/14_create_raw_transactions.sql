-- 04_create_raw_transactions.sql
-- Landing table for the transactions CDC feed (CSV delta files in GCS).
-- Append-only: every change event is a new row, nothing is updated or deleted here.
-- Current state is derived downstream (latest event per TRANSACTION_ID).
-- All source columns are VARCHAR so a bad value never fails the load.

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA CORE_BANKING;

CREATE TABLE IF NOT EXISTS TRANSACTIONS (
    -- source columns (as delivered in the CSV)
    TRANSACTION_ID     VARCHAR,
    ACCOUNT_ID         VARCHAR        COMMENT 'Links to ACCOUNTS.ACCOUNT_ID',
    TRANSACTION_TYPE   VARCHAR        COMMENT 'e.g. DEPOSIT / WITHDRAWAL / TRANSFER_IN / TRANSFER_OUT / FEE / INTEREST',
    AMOUNT             VARCHAR,
    CURRENCY           VARCHAR,
    TRANSACTION_TS     VARCHAR        COMMENT 'When the transaction happened at the source',
    CHANNEL            VARCHAR        COMMENT 'e.g. ATM / BRANCH / ONLINE / MOBILE',
    TRANSACTION_STATUS VARCHAR        COMMENT 'e.g. PENDING / POSTED / REVERSED / FAILED',
    COUNTERPARTY_ACCOUNT VARCHAR,
    DESCRIPTION        VARCHAR,

    -- CDC columns (as delivered by the source)
    CHANGE_TYPE        VARCHAR        COMMENT 'I = insert, U = update, D = delete',
    CHANGE_TS          VARCHAR        COMMENT 'When the change was made at the source',
    CHANGE_SEQ         VARCHAR        COMMENT 'Source sequence number, orders events with the same CHANGE_TS',

    -- load metadata
    _SOURCE_FILE       VARCHAR        COMMENT 'METADATA$FILENAME',
    _FILE_ROW_NUMBER   NUMBER         COMMENT 'METADATA$FILE_ROW_NUMBER',
    _LOADED_AT         TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP() COMMENT 'Load time',
    _BATCH_ID          VARCHAR        COMMENT 'Run identifier, used for idempotency checks'
)
COMMENT = 'RAW transactions CDC feed, append-only, one row per change event';

-- Time Travel retention for backfill / restore demo (stateful merger pattern)
ALTER TABLE TRANSACTIONS SET DATA_RETENTION_TIME_IN_DAYS = 7;

-- Stream that downstream tasks consume. APPEND_ONLY is enough because
-- this table only ever receives inserts.
CREATE STREAM IF NOT EXISTS TRANSACTIONS_STREAM
    ON TABLE TRANSACTIONS
    APPEND_ONLY = TRUE
    COMMENT = 'Change stream over RAW.TRANSACTIONS, consumed by the CDC task';