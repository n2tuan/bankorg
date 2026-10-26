-- 99_drop_all.sql
-- DESTRUCTIVE. Drops every Snowflake object of the project: the databases (with their schemas, tables, views,
-- stages, streams, tasks, procedures, tags and masking policies), the warehouses, the roles and the users.
-- Never run by the plain deploy (numbers from 90 up are left out): scripts/snowflake_deploy.py runs it for
-- --drop-all, and only after the account name is confirmed.
--
-- NOT dropped on purpose: the storage integration GCS_RAW_INT. Creating it again gives Snowflake a new GCP
-- service account, and the IAM binding on the bucket (script 14, step 3) would have to be redone.
-- @tolerate-missing

USE ROLE SYSADMIN;

-- Databases. RAW first: its columns carry the PII tag that lives in PRD_GOVERNANCE.
DROP DATABASE IF EXISTS PRD_RAW;
DROP DATABASE IF EXISTS PRD_STAGING;
DROP DATABASE IF EXISTS PRD_SILVER;
DROP DATABASE IF EXISTS PRD_GOLD;
DROP DATABASE IF EXISTS PRD_GOVERNANCE;
DROP DATABASE IF EXISTS PRD_PLATFORM;

DROP WAREHOUSE IF EXISTS DBT_WH;
DROP WAREHOUSE IF EXISTS LOAD_WH;
DROP WAREHOUSE IF EXISTS WEB_WH;

USE ROLE ACCOUNTADMIN;
DROP RESOURCE MONITOR IF EXISTS WEB_WH_MONITOR;
DROP API INTEGRATION IF EXISTS GITHUB_API_INT;

USE ROLE SECURITYADMIN;
DROP USER IF EXISTS DBT_USER;
DROP USER IF EXISTS WEB_USER;
DROP USER IF EXISTS ANALYST_USER;
DROP ROLE IF EXISTS DBT_ROLE;
DROP ROLE IF EXISTS PII_READER_ROLE;
DROP ROLE IF EXISTS WEB_ROLE;
DROP ROLE IF EXISTS ANALYST_ROLE;
