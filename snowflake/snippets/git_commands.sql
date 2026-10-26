-- git_commands.sql
-- Statements to work with the Git repository object PRD_PLATFORM.GIT.BANKORG_REPO (created by script 00).
-- A collection to copy from, not a script to run top to bottom: run one statement at a time in a worksheet.
-- Not part of the deploy: scripts/snowflake_deploy.py only runs the numbered files of snowflake/.
-- Use SYSADMIN (or a role with USAGE on PRD_PLATFORM and on the repository).

USE ROLE SYSADMIN;

-- 1) Pull: bring the latest commits of GitHub into the repository object (like git fetch).
--    Run it after every push, before EXECUTE IMMEDIATE FROM.
ALTER GIT REPOSITORY PRD_PLATFORM.GIT.BANKORG_REPO FETCH;

-- 2) Look at the repository object, its branches and tags
SHOW GIT REPOSITORIES IN SCHEMA PRD_PLATFORM.GIT;
DESCRIBE GIT REPOSITORY PRD_PLATFORM.GIT.BANKORG_REPO;
SHOW GIT BRANCHES IN GIT REPOSITORY PRD_PLATFORM.GIT.BANKORG_REPO;
SHOW GIT TAGS IN GIT REPOSITORY PRD_PLATFORM.GIT.BANKORG_REPO;

-- 3) List files of a branch (check that a new file arrived after the fetch)
LS @PRD_PLATFORM.GIT.BANKORG_REPO/branches/main/;
LS @PRD_PLATFORM.GIT.BANKORG_REPO/branches/main/snowflake/;
LS @PRD_PLATFORM.GIT.BANKORG_REPO/branches/main/dbt/models/marts/;

-- 4) Run a SQL file of the repository (only files without {{ PLACEHOLDER }} values, e.g. 41_create_gold_db.sql;
--    the files with placeholders are filled in by scripts/snowflake_deploy.py)
EXECUTE IMMEDIATE FROM @PRD_PLATFORM.GIT.BANKORG_REPO/branches/main/snowflake/41_create_gold_db.sql;

-- 5) Check the integration behind the repository
SHOW API INTEGRATIONS LIKE 'GITHUB_API_INT';
