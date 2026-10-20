-- 31_create_silver_db.sql
-- Silver database for the dbt snapshots (SCD2 history) and the core marts (dimensions and facts).
-- Named like the other layers (PRD_RAW, PRD_STAGING); one schema per kind of object, named exactly as
-- dbt configures them:
--   SNAPSHOTS : SCD2 history built by dbt snapshot (ADR 0001)
--   CORE      : dimension and fact tables built from the snapshots and staging
-- Run after 02 (DBT_ROLE) and 21 (staging db).

USE ROLE SYSADMIN;

CREATE DATABASE IF NOT EXISTS PRD_SILVER;
CREATE SCHEMA IF NOT EXISTS PRD_SILVER.SNAPSHOTS;
CREATE SCHEMA IF NOT EXISTS PRD_SILVER.CORE;

-- A snapshot table holds history that cannot be rebuilt from RAW once versions have closed,
-- so keep 7 days of Time Travel on the schema (same retention as the RAW tables).
ALTER SCHEMA PRD_SILVER.SNAPSHOTS SET DATA_RETENTION_TIME_IN_DAYS = 7;

-- dbt builds the snapshots and the marts as tables (and views, if a model is ever materialized as one).
-- It owns what it creates, so it can replace its own objects.
GRANT USAGE ON DATABASE PRD_SILVER TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA PRD_SILVER.SNAPSHOTS TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA PRD_SILVER.CORE TO ROLE DBT_ROLE;

-- Check: should list CORE and SNAPSHOTS
SHOW SCHEMAS IN DATABASE PRD_SILVER;
