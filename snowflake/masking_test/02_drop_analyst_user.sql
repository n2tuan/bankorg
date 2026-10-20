-- 02_drop_analyst_user.sql
-- Remove the throwaway user and role created by 01_create_analyst_user.sql.
-- Dropping the role also removes every grant given to it.

USE ROLE SECURITYADMIN;

DROP USER IF EXISTS ANALYST_USER;
DROP ROLE IF EXISTS ANALYST_ROLE;
