-- 01_create_warehouse.sql
-- Warehouse for dbt. SYSADMIN owns it; DBT_ROLE gets usage in 02_create_role_and_user.sql.
-- Run once, before 02.

USE ROLE SYSADMIN;

CREATE WAREHOUSE IF NOT EXISTS DBT_WH
    WITH WAREHOUSE_SIZE = 'XSMALL'
         AUTO_SUSPEND = 60
         AUTO_RESUME = TRUE
         INITIALLY_SUSPENDED = TRUE;
