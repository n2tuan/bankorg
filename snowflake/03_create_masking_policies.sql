-- 03_create_masking_policies.sql
-- Tag-based dynamic data masking for PII (Enterprise edition).
-- A column carrying the tag PII is masked; the tag value says how:
--   email      -> ***@domain
--   identifier -> all but the last 3 characters hidden (phone, national ID, account numbers)
--   text       -> ***                                   (names, street address)
--   date       -> date shifted by 1 to 365 days, forward or back (date of birth)
--                 The shift is derived from a salted hash of the date itself, not RANDOM(): the same
--                 date always masks to the same value in RAW and staging, so repeated queries cannot be
--                 averaged to recover the real date. Change the salt strings to re-shuffle.
-- One policy per data type is linked to the tag: string (RAW is all VARCHAR, staging too) and date.
-- Clear values: DBT_ROLE (it needs them to build the SCD2 row_hash and snapshots) and PII_READER_ROLE
-- (and the roles that inherit it, checked with IS_ROLE_IN_SESSION). Every other role sees the masked value.
-- NULL stays NULL. An unknown tag value on a string column falls back to ***.
-- The policies and the tag live in their own database so dbt rebuilding a model never drops them.
-- RAW columns are tagged in 12 (CREATE TABLE ... WITH TAG); dbt tags the staging columns with the macro apply_pii_masking.
-- Run after 02 (DBT_ROLE); it needs no table, so it can run before the RAW and staging scripts.

-- Role allowed to see PII in clear ---------------------------------------------
USE ROLE SECURITYADMIN;

CREATE ROLE IF NOT EXISTS PII_READER_ROLE;
GRANT ROLE PII_READER_ROLE TO ROLE SYSADMIN;
-- Give it to a person only when they need clear PII, e.g.: GRANT ROLE PII_READER_ROLE TO USER <user>;

USE ROLE SYSADMIN;

CREATE DATABASE IF NOT EXISTS PRD_GOVERNANCE;
CREATE SCHEMA IF NOT EXISTS PRD_GOVERNANCE.MASKING;

USE SCHEMA PRD_GOVERNANCE.MASKING;

-- Tag -------------------------------------------------------------------------
-- ALLOWED_VALUES rejects a typo in a dbt yml (a wrongly tagged column would silently stay clear)
CREATE TAG IF NOT EXISTS PII
    ALLOWED_VALUES 'email', 'identifier', 'text', 'date'
    COMMENT = 'PII column; the value selects the masking style (see policies MASK_PII_STRING / MASK_PII_DATE)';

-- Policies --------------------------------------------------------------------
CREATE MASKING POLICY IF NOT EXISTS MASK_PII_STRING AS (val STRING) RETURNS STRING ->
    CASE
        WHEN val IS NULL THEN NULL
        WHEN CURRENT_ROLE() = 'DBT_ROLE' OR IS_ROLE_IN_SESSION('PII_READER_ROLE') THEN val
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('PRD_GOVERNANCE.MASKING.PII') = 'email'
            THEN '***@' || SPLIT_PART(val, '@', 2)
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('PRD_GOVERNANCE.MASKING.PII') = 'identifier'
            THEN REPEAT('*', GREATEST(LENGTH(val) - 3, 0)) || RIGHT(val, 3)
        -- RAW keeps dates as VARCHAR; a value that is not a date is hidden completely
        WHEN SYSTEM$GET_TAG_ON_CURRENT_COLUMN('PRD_GOVERNANCE.MASKING.PII') = 'date'
            THEN COALESCE(TO_CHAR(DATEADD(day,
                    (MOD(ABS(HASH(TRY_TO_DATE(val), 'bankorg-dob-shift')), 365) + 1)
                    * IFF(MOD(ABS(HASH(TRY_TO_DATE(val), 'bankorg-dob-sign')), 2) = 0, 1, -1),
                    TRY_TO_DATE(val))), '***')
        ELSE '***'
    END;

CREATE MASKING POLICY IF NOT EXISTS MASK_PII_DATE AS (val DATE) RETURNS DATE ->
    CASE
        WHEN val IS NULL THEN NULL
        WHEN CURRENT_ROLE() = 'DBT_ROLE' OR IS_ROLE_IN_SESSION('PII_READER_ROLE') THEN val
        ELSE DATEADD(day,
            (MOD(ABS(HASH(val, 'bankorg-dob-shift')), 365) + 1)
            * IFF(MOD(ABS(HASH(val, 'bankorg-dob-sign')), 2) = 0, 1, -1),
            val)
    END;

-- Link the policies to the tag (once; dbt never touches this) -----------------------
-- Attach each policy only when the tag does not carry it yet, so this script can run again: attaching a
-- policy a second time is not guaranteed to be accepted.
EXECUTE IMMEDIATE $$
DECLARE
    v_string NUMBER DEFAULT 0;
    v_date   NUMBER DEFAULT 0;
BEGIN
    SELECT COUNT_IF(POLICY_NAME = 'MASK_PII_STRING'), COUNT_IF(POLICY_NAME = 'MASK_PII_DATE')
        INTO :v_string, :v_date
        FROM TABLE(PRD_GOVERNANCE.INFORMATION_SCHEMA.POLICY_REFERENCES(
            REF_ENTITY_NAME => 'PRD_GOVERNANCE.MASKING.PII', REF_ENTITY_DOMAIN => 'TAG'));
    IF (v_string = 0) THEN
        ALTER TAG PRD_GOVERNANCE.MASKING.PII SET MASKING POLICY PRD_GOVERNANCE.MASKING.MASK_PII_STRING;
    END IF;
    IF (v_date = 0) THEN
        ALTER TAG PRD_GOVERNANCE.MASKING.PII SET MASKING POLICY PRD_GOVERNANCE.MASKING.MASK_PII_DATE;
    END IF;
END;
$$;

-- dbt only sets the tag on the columns of the views/tables it builds -------------------
GRANT USAGE ON DATABASE PRD_GOVERNANCE TO ROLE DBT_ROLE;
GRANT USAGE ON SCHEMA PRD_GOVERNANCE.MASKING TO ROLE DBT_ROLE;
GRANT APPLY ON TAG PRD_GOVERNANCE.MASKING.PII TO ROLE DBT_ROLE;

-- Check: should list PII with both policies
SHOW MASKING POLICIES IN SCHEMA PRD_GOVERNANCE.MASKING;
SELECT * FROM TABLE(PRD_GOVERNANCE.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => 'PRD_GOVERNANCE.MASKING.PII', REF_ENTITY_DOMAIN => 'TAG'));
