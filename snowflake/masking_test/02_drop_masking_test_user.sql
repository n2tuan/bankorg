-- 02_drop_masking_test_user.sql
-- Remove the throwaway user and role created by 01_create_masking_test_user.sql.
-- Dropping the role also removes every grant given to it.

USE ROLE SECURITYADMIN;

DROP USER IF EXISTS MASK_TEST_USER;
DROP ROLE IF EXISTS MASK_TEST_ROLE;
