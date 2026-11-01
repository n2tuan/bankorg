-- 41_create_gold_db.sql
-- Gold database: business marts built from the silver facts and dimensions, one schema per business domain
-- (same rule as PRD_SILVER.CORE: named after the domain, not a source). Names match dbt_project.yml exactly.
--   ACCOUNT     : daily_account_balance
--   TRANSACTION : daily_transaction_summary
--   BRANCH      : branch_performance
--   CUSTOMER    : customer_360
-- Run after 02 (DBT_ROLE) and 31 (silver db).

USE ROLE SYSADMIN;

CREATE DATABASE IF NOT EXISTS PRD_GOLD;
CREATE SCHEMA IF NOT EXISTS PRD_GOLD.ACCOUNT;
CREATE SCHEMA IF NOT EXISTS PRD_GOLD.TRANSACTION;
CREATE SCHEMA IF NOT EXISTS PRD_GOLD.BRANCH;
CREATE SCHEMA IF NOT EXISTS PRD_GOLD.CUSTOMER;

-- dbt builds the marts as tables (and views, if a model is ever materialized as one) and owns what it creates.
GRANT USAGE ON DATABASE PRD_GOLD TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA PRD_GOLD.ACCOUNT TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA PRD_GOLD.TRANSACTION TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA PRD_GOLD.BRANCH TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA PRD_GOLD.CUSTOMER TO ROLE DBT_ROLE;

-- Check: should list ACCOUNT, BRANCH, CUSTOMER and TRANSACTION
SHOW SCHEMAS IN DATABASE PRD_GOLD;
