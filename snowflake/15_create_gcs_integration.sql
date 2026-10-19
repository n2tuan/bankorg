-- 15_create_gcs_integration.sql
-- Connect Snowflake to the GCS bucket that holds the daily raw CSV feeds.
-- Uses a STORAGE INTEGRATION: Snowflake gets its own GCP service account and no
-- key or secret is stored anywhere (nothing sensitive in this file).
-- Replace <STORAGE_GCP_SERVICE_ACCOUNT> in step 3 with the value from step 2.
--
-- Expected bucket layout:
--   gs://bankorg-prd-raw-landing/core_banking/customers/snapshot_date=YYYY-MM-DD/*.csv
--   (same for accounts, transactions, branches)

-- 1) Storage integration (account-level object, ACCOUNTADMIN only) ------------
USE ROLE ACCOUNTADMIN;

CREATE STORAGE INTEGRATION IF NOT EXISTS GCS_RAW_INT
    TYPE = EXTERNAL_STAGE
    STORAGE_PROVIDER = 'GCS'
    ENABLED = TRUE
    STORAGE_ALLOWED_LOCATIONS = ('gcs://bankorg-prd-raw-landing/');

GRANT USAGE ON INTEGRATION GCS_RAW_INT TO ROLE SYSADMIN;

-- 2) Get the Snowflake-managed GCP service account ---------------------------
-- Copy STORAGE_GCP_SERVICE_ACCOUNT from the output (looks like
-- xxxx@gcpuscentral1-1234.iam.gserviceaccount.com).
DESC STORAGE INTEGRATION GCS_RAW_INT;

-- 3) GCP side (run in a terminal with gcloud logged in to project "bankorg",
--    NOT in Snowflake). Use the STORAGE_GCP_SERVICE_ACCOUNT value from step 2.
--    a. Create a custom IAM role with read-only bucket permissions:
--       gcloud iam roles create snowflake_gcs_reader \
--         --project=bankorg \
--         --title="Snowflake GCS Reader" \
--         --permissions=storage.buckets.get,storage.objects.get,storage.objects.list
--    b. Grant the role to Snowflake's service account on the bucket:
--       gcloud storage buckets add-iam-policy-binding gs://bankorg-prd-raw-landing \
--         --member="serviceAccount:<STORAGE_GCP_SERVICE_ACCOUNT>" \
--         --role="projects/bankorg/roles/snowflake_gcs_reader"
--    (Console alternative: IAM > Roles > Create role, then Bucket > Permissions >
--    Grant access.)
--    The Snowflake and GCS region do not have to match, but keep them close to
--    avoid cross-region egress cost.

-- 4) File format + external stage (in RAW, next to the landing tables) -------
USE ROLE SYSADMIN;
USE DATABASE PRD_RAW;
USE SCHEMA CORE_BANKING;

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

CREATE STAGE IF NOT EXISTS GCS_CORE_BANKING_STG
    URL = 'gcs://bankorg-prd-raw-landing/core_banking/'
    STORAGE_INTEGRATION = GCS_RAW_INT
    FILE_FORMAT = CSV_FF
    COMMENT = 'External stage on the GCS bucket with daily core banking CSV feeds';

-- 5) Check -------------------------------------------------------------------
-- Should list the CSV files. "Access denied" => GCP IAM binding (step 3) is
-- missing or has not propagated yet (can take a minute or two).
LIST @GCS_CORE_BANKING_STG;
