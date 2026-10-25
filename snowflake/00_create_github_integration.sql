-- 00_create_github_integration.sql
-- Connects Snowflake to the GitHub repository (secret, API integration, Git repository object).
-- Idempotent: safe to run again. The GitHub token is never stored in this file: scripts/snowflake_deploy.py
-- replaces {{ GITHUB_TOKEN }} with the value you give it when it runs. Do not run this file by hand with the
-- placeholder in place.

-- 1) Database + schema
USE ROLE SYSADMIN;
CREATE DATABASE IF NOT EXISTS PRD_PLATFORM;
CREATE SCHEMA IF NOT EXISTS PRD_PLATFORM.SECRETS;
CREATE SCHEMA IF NOT EXISTS PRD_PLATFORM.GIT;

-- 2) Secret GitHub token (created once, then the token is set again on every run so a rotated token is picked up)
CREATE SECRET IF NOT EXISTS PRD_PLATFORM.SECRETS.GITHUB_SECRET
  TYPE = PASSWORD
  USERNAME = 'n2tuan'
  PASSWORD = '{{ GITHUB_TOKEN }}';
ALTER SECRET PRD_PLATFORM.SECRETS.GITHUB_SECRET SET PASSWORD = '{{ GITHUB_TOKEN }}';

-- 3) API integration
USE ROLE ACCOUNTADMIN;
CREATE API INTEGRATION IF NOT EXISTS GITHUB_API_INT
  API_PROVIDER = GIT_HTTPS_API
  API_ALLOWED_PREFIXES = ('https://github.com/n2tuan')
  ALLOWED_AUTHENTICATION_SECRETS = (PRD_PLATFORM.SECRETS.GITHUB_SECRET)
  ENABLED = TRUE;
GRANT USAGE ON INTEGRATION GITHUB_API_INT TO ROLE SYSADMIN;

-- 4) Git repository object
USE ROLE SYSADMIN;
CREATE GIT REPOSITORY IF NOT EXISTS PRD_PLATFORM.GIT.BANKORG_REPO
  API_INTEGRATION = GITHUB_API_INT
  GIT_CREDENTIALS = PRD_PLATFORM.SECRETS.GITHUB_SECRET
  ORIGIN = 'https://github.com/n2tuan/bankorg.git';

-- 5) Check
ALTER GIT REPOSITORY PRD_PLATFORM.GIT.BANKORG_REPO FETCH;
LS @PRD_PLATFORM.GIT.BANKORG_REPO/branches/main/;
