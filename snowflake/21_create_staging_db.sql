-- 21_create_staging_db.sql
-- Staging database for the dbt staging models (views over PRD_RAW: typed, latest snapshot, deduplicated).
-- One schema per source system, named like the RAW schema it reads from.
-- Run after 11 (RAW) and 02 (DBT_ROLE).

USE ROLE SYSADMIN;

CREATE DATABASE IF NOT EXISTS PRD_STAGING;
CREATE SCHEMA IF NOT EXISTS PRD_STAGING.CORE_BANKING;

-- dbt builds the staging models here, so DBT_ROLE needs to create views (and tables, if a model is
-- ever materialized as a table). It owns what it creates, so it can replace its own objects.
GRANT USAGE ON DATABASE PRD_STAGING TO ROLE DBT_ROLE;
GRANT USAGE, CREATE VIEW, CREATE TABLE ON SCHEMA PRD_STAGING.CORE_BANKING TO ROLE DBT_ROLE;

-- Check: should list CORE_BANKING
SHOW SCHEMAS IN DATABASE PRD_STAGING;
