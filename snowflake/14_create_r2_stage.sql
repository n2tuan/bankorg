-- 14_create_r2_stage.sql
-- Connect Snowflake to the Cloudflare R2 bucket that holds the daily raw CSV feeds.
-- R2 speaks the S3 API, so the stage is an S3-compatible one (s3compat://). Snowflake enables the
-- *.r2.cloudflarestorage.com endpoints by default. An s3compat stage cannot use a STORAGE INTEGRATION, so the
-- R2 API token (Access Key ID + Secret) is stored in the stage itself. Nothing sensitive is in this file:
-- scripts/snowflake_deploy.py replaces the placeholders with the values you type when it runs.
-- Do not run this file by hand with the placeholders in place. They are the three names in double curly
-- braces in step 2, and mean:
--   R2_ACCOUNT_ID         Cloudflare account id (the part before .r2.cloudflarestorage.com)
--   R2_ACCESS_KEY_ID      Access Key ID of the R2 API token (Object Read & Write, this bucket only)
--   R2_SECRET_ACCESS_KEY  Secret Access Key of the same token
--
-- Expected bucket layout:
--   r2://bankorg-prd-raw-landing/core_banking/customers/snapshot_date=YYYY-MM-DD/*.csv
--   (same for accounts, transactions, branches)
--
-- Idempotent: the stage is replaced on every run, so a rotated token is picked up. Nothing else points at the
-- stage by object id (the load config names it as text), so replacing it is safe.

USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA CORE_BANKING;

-- 1) File formats ------------------------------------------------------------
CREATE FILE FORMAT IF NOT EXISTS CSV_FF
    TYPE = CSV
    FIELD_DELIMITER = ','
    SKIP_HEADER = 1
    FIELD_OPTIONALLY_ENCLOSED_BY = '"'
    NULL_IF = ('', 'NULL')
    EMPTY_FIELD_AS_NULL = TRUE
    TRIM_SPACE = TRUE
    ENCODING = 'UTF8';

-- Reads the _SUCCESS.json readiness markers (one JSON object per file)
CREATE FILE FORMAT IF NOT EXISTS JSON_FF
    TYPE = JSON;

-- 2) External stage on R2 ----------------------------------------------------
CREATE OR REPLACE STAGE R2_CORE_BANKING_STG
    URL = 's3compat://bankorg-prd-raw-landing/core_banking/'
    ENDPOINT = '{{ R2_ACCOUNT_ID }}.r2.cloudflarestorage.com'
    CREDENTIALS = (AWS_KEY_ID = '{{ R2_ACCESS_KEY_ID }}' AWS_SECRET_KEY = '{{ R2_SECRET_ACCESS_KEY }}')
    FILE_FORMAT = CSV_FF
    COMMENT = 'External stage on the Cloudflare R2 bucket with daily core banking CSV feeds';

-- 3) Point the load jobs at the new stage ------------------------------------
-- Needed once on an account deployed while the feeds lived in GCS; changes nothing on a fresh account
-- (script 13 already seeds the R2 stage name).
UPDATE PRD_RAW.OPS.LOAD_JOB_CONFIG
   SET SOURCE_STAGE = '@PRD_RAW.CORE_BANKING.R2_CORE_BANKING_STG',
       UPDATED_AT = CURRENT_TIMESTAMP()
 WHERE SOURCE_STAGE = '@PRD_RAW.CORE_BANKING.GCS_CORE_BANKING_STG';

-- 4) Remove what the GCS setup left behind (no-op on a fresh account) -----------
DROP STAGE IF EXISTS GCS_CORE_BANKING_STG;
USE ROLE ACCOUNTADMIN;
DROP INTEGRATION IF EXISTS GCS_RAW_INT;

-- 5) Check -------------------------------------------------------------------
-- Should list the CSV files (empty before the first upload). An error here means a wrong account id,
-- key or secret, or a token that is not scoped to this bucket.
USE ROLE SYSADMIN;
LIST @PRD_RAW.CORE_BANKING.R2_CORE_BANKING_STG;
