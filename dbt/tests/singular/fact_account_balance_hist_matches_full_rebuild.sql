-- The incremental table must equal a full recomputation; fails with the rows that differ (either side).
with rebuilt as ({{ account_balance_hist() }}),

stored as (select * from {{ ref('fact_account_balance_hist') }})

select 'missing_in_table' as problem, * from (select * from rebuilt except select * from stored)
union all
select 'extra_in_table' as problem, * from (select * from stored except select * from rebuilt)
