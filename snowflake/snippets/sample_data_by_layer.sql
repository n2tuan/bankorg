-- sample_data_by_layer.sql
-- Read-only: 5 sample rows of every table / view, split by layer, then schema. Group in brackets:
--   [CDC] transaction events and what is built from them, [SNAPSHOT] daily full snapshots and SCD2 history,
--   [MONITORING] operational tables and views, [OTHER] the rest.
-- Run each statement on its own in Snowsight. Needs a role that can read the objects (SYSADMIN or DBT_ROLE).
-- PII columns come back masked unless the role is allowed to see them (policies from snowflake/03).
-- To find tables that are not listed here, run list_tables_by_layer.sql.

-- ============================================================================
-- RAW (PRD_RAW)
-- ============================================================================

-- RAW.CORE_BANKING -----------------------------------------------------------
select * from PRD_RAW.CORE_BANKING.BRANCHES      limit 5;   -- [SNAPSHOT]
select * from PRD_RAW.CORE_BANKING.CUSTOMERS     limit 5;   -- [SNAPSHOT]
select * from PRD_RAW.CORE_BANKING.ACCOUNTS      limit 5;   -- [SNAPSHOT]
select * from PRD_RAW.CORE_BANKING.TRANSACTIONS  limit 5;   -- [CDC]

-- RAW.OPS --------------------------------------------------------------------
select * from PRD_RAW.OPS.LOAD_JOB_CONFIG        limit 5;   -- [MONITORING]
select * from PRD_RAW.OPS.LOAD_LOG               limit 5;   -- [MONITORING]
select * from PRD_RAW.OPS.MONITOR_LOG            limit 5;   -- [MONITORING]
select * from PRD_RAW.OPS.V_LOAD_STATUS_PUBLIC   limit 5;   -- [MONITORING] view from web_monitor/01

-- ============================================================================
-- STAGING (PRD_STAGING), all views built by dbt
-- ============================================================================

-- STAGING.CORE_BANKING -------------------------------------------------------
select * from PRD_STAGING.CORE_BANKING.stg_core_banking__branches      limit 5;   -- [SNAPSHOT]
select * from PRD_STAGING.CORE_BANKING.stg_core_banking__customers     limit 5;   -- [SNAPSHOT]
select * from PRD_STAGING.CORE_BANKING.stg_core_banking__accounts      limit 5;   -- [SNAPSHOT]
select * from PRD_STAGING.CORE_BANKING.stg_core_banking__transactions  limit 5;   -- [CDC]

-- ============================================================================
-- SILVER (PRD_SILVER)
-- ============================================================================

-- SILVER.SNAPSHOTS (SCD2: dbt_valid_to is null = current version) -----------------
select * from PRD_SILVER.SNAPSHOTS.snp_branches    limit 5;   -- [SNAPSHOT]
select * from PRD_SILVER.SNAPSHOTS.snp_customers   limit 5;   -- [SNAPSHOT]
select * from PRD_SILVER.SNAPSHOTS.snp_accounts    limit 5;   -- [SNAPSHOT]

-- SILVER.CORE ----------------------------------------------------------------
select * from PRD_SILVER.CORE.dim_branch                   limit 5;   -- [SNAPSHOT]
select * from PRD_SILVER.CORE.dim_customer                 limit 5;   -- [SNAPSHOT]
select * from PRD_SILVER.CORE.dim_account                  limit 5;   -- [SNAPSHOT]
select * from PRD_SILVER.CORE.fact_transaction             limit 5;   -- [CDC]
select * from PRD_SILVER.CORE.fact_account_balance_hist    limit 5;   -- [CDC]
select * from PRD_SILVER.CORE.fact_account_balance_daily   limit 5;   -- [CDC]
select * from PRD_SILVER.CORE.account_product_group        limit 5;   -- [OTHER] seed

-- ============================================================================
-- GOLD (PRD_GOLD)
-- ============================================================================

-- GOLD.ACCOUNT ---------------------------------------------------------------
select * from PRD_GOLD.ACCOUNT.daily_account_balance           limit 5;   -- [CDC]

-- GOLD.TRANSACTION -----------------------------------------------------------
select * from PRD_GOLD.TRANSACTION.daily_transaction_summary   limit 5;   -- [CDC]

-- GOLD.BRANCH ----------------------------------------------------------------
select * from PRD_GOLD.BRANCH.branch_performance               limit 5;   -- [SNAPSHOT]

-- GOLD.CUSTOMER --------------------------------------------------------------
select * from PRD_GOLD.CUSTOMER.customer_360                   limit 5;   -- [SNAPSHOT]

-- GOLD.DASHBOARD (secure views for the website, web_monitor/04) ---------------
select * from PRD_GOLD.DASHBOARD.V_BALANCE_DAILY    limit 5;   -- [MONITORING]
select * from PRD_GOLD.DASHBOARD.V_BALANCE_BRANCH   limit 5;   -- [MONITORING]
select * from PRD_GOLD.DASHBOARD.V_TXN_DAILY        limit 5;   -- [MONITORING]
select * from PRD_GOLD.DASHBOARD.V_TXN_BRANCH       limit 5;   -- [MONITORING]
select * from PRD_GOLD.DASHBOARD.V_DATASETS         limit 5;   -- [MONITORING]
