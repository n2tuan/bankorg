# 0006. Gold layer structure and naming

- Status: Accepted
- Date: 2026-10-26
- Builds on: [0001](0001-dbt-snapshot-for-scd2.md), [0005](0005-balance-facts-recomputed-per-affected-account.md)

## Context

Silver (`PRD_SILVER`) holds the SCD2 snapshots, the dimensions and the facts. Users need figures by day, branch and product group that they should not have to join and aggregate themselves. Two points needed a rule: where the balance facts live, and how to give the branch of an account in a daily figure.

## Decision

1. **Facts stay in silver, gold holds aggregated marts.** `fact_account_balance_hist` and `fact_account_balance_daily` are in `PRD_SILVER.CORE` (a modelled fact at the grain of an account and a day, reusable by later marts). Gold marts read only from silver.
2. **`PRD_GOLD`, one schema per business domain.** `ACCOUNT` holds `daily_account_balance`; `TRANSACTION` holds `daily_transaction_summary`; `BRANCH` holds `branch_performance` (one row per branch and day: deposit and loan balances next to posted and failed transactions, built from silver and checked against the two marts above); `CUSTOMER` holds `customer_360` (one row per current customer, no PII column: balances and open accounts by product group on the latest day, and posted activity of the last 30 days). Schemas per domain allow a grant per domain and a row access policy by branch later.
3. **Schema naming rule (also settles the open point of 2026-10-22).** Staging is named after the source system (`CORE_BANKING`, like the dbt source and the folder `models/staging/core_banking/`); silver and gold marts are named after the business domain (`CORE`, `ACCOUNT`, `TRANSACTION`), not a source.
4. **Table naming rule (also settles the open point of 2026-10-22).** Staging and snapshots use the plural of the raw table (`stg_core_banking__branches`, `snp_branches`). Dimensions and facts use the singular, because one row is one entity (`dim_branch`, `fact_transaction`, `fact_account_balance_daily`). Gold marts are named after what a row summarises (`daily_account_balance`). This is a project convention, not a Kimball or dbt Labs rule; consistency matters more than the form.
5. **Product group.** The seed `account_product_group` maps `account_type` to DEPOSIT, CREDIT or INTERNAL, so a loan (negative) never nets against a deposit. Gold leaves INTERNAL out.
6. **Branch of an account is the current version.** `valid_from` of a snapshot version is the time the snapshot saw the change, not a business date, so a point-in-time join to `dim_account` would assign wrong branches. Gold joins to `is_current`. An account that moves branch moves its whole history to the new branch. The marts also carry `branch_name`, the current name of that branch from `dim_branch`, so a report can show it without a join; it follows from `branch_code`, so the grain does not change.
7. **Scope.** End-of-day balances only (no intraday), no backfill, no PII column in gold (so no masking post-hook). Both planned marts are built.

## Consequences

- `dbt build` order is by `ref()`: seed and snapshots, dimensions and facts, then gold. The workflow selects `path:seeds`, `path:snapshots` and `path:models/marts`.
- A branch-level figure for a past date can be wrong after an account moves branch. A correct history needs the branch in the facts at posting time, or a business date on the SCD2 versions; both are later work.
- Gold tables are rebuilt every run (`table`). They are small aggregates, so this is cheap and always consistent with silver.
