-- 02_create_web_warehouse.sql
-- Warehouse used only by the website, with a daily credit cap. Kept apart from DBT_WH and LOAD_WH so a
-- flood of web requests can never slow the pipeline, and so the cost of the website is easy to see.
-- Run after 01_create_view_load_status.sql. Needs two roles: SYSADMIN for the warehouse, ACCOUNTADMIN for
-- the resource monitor (only ACCOUNTADMIN can create one and attach it to a warehouse).

USE ROLE SYSADMIN;

-- STATEMENT_TIMEOUT_IN_SECONDS: a web query never needs more than a few seconds; anything longer is killed.
CREATE WAREHOUSE IF NOT EXISTS WEB_WH
    WITH WAREHOUSE_SIZE = 'XSMALL'
         AUTO_SUSPEND = 60
         AUTO_RESUME = TRUE
         INITIALLY_SUSPENDED = TRUE
         STATEMENT_TIMEOUT_IN_SECONDS = 30;

-- Daily cap: notify at 80%, suspend the warehouse at 100%. The quota resets every day.
USE ROLE ACCOUNTADMIN;

CREATE RESOURCE MONITOR IF NOT EXISTS WEB_WH_MONITOR
    WITH CREDIT_QUOTA = 1
         FREQUENCY = DAILY
         START_TIMESTAMP = IMMEDIATELY
    TRIGGERS ON 80 PERCENT DO NOTIFY
             ON 100 PERCENT DO SUSPEND;

ALTER WAREHOUSE WEB_WH SET RESOURCE_MONITOR = WEB_WH_MONITOR;

USE ROLE SYSADMIN;

-- Check: WEB_WH with its resource monitor and timeout
SHOW WAREHOUSES LIKE 'WEB_WH';
