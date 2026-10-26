# Web monitor (Snowflake side)

Objects that let tuannn.com read the load status from `PRD_RAW.OPS.LOAD_LOG` and the Dashboard page read the two gold tables. They are kept apart from the
pipeline scripts in [`snowflake/`](..): dropping this folder's objects does not touch loading or dbt.

The website reads secure views through its own user, role and warehouse:

```
tuannn.com (Vercel API routes)  ->  WEB_USER / WEB_ROLE / WEB_WH  ->  PRD_RAW.OPS.V_LOAD_STATUS_PUBLIC            ->  LOAD_LOG
                                                                    ->  PRD_GOLD.DASHBOARD.V_* (five views)       ->  gold tables
```

Both API routes (`/api/load-status`, `/api/gold-dashboard`) answer from the CDN cache for an hour, so visitors rarely reach Snowflake.

## Scripts

Run in order, after the pipeline scripts `11` and `13` (`04` also needs the two gold tables that dbt builds).

| Script | Role | Creates |
|---|---|---|
| `01` | SYSADMIN | Secure view `OPS.V_LOAD_STATUS_PUBLIC`: one row per dataset and date, last 30 days, no messages or SQL text |
| `02` | SYSADMIN, ACCOUNTADMIN | `WEB_WH` (XSMALL, 60 s auto-suspend, 30 s statement timeout) and the resource monitor `WEB_WH_MONITOR` (1 credit per day) |
| `03` | SECURITYADMIN, SYSADMIN | `WEB_ROLE`, its grants, and the key-pair service user `WEB_USER` |
| `04` | SYSADMIN | Schema `PRD_GOLD.DASHBOARD` with five secure views (`V_BALANCE_DAILY`, `V_BALANCE_BRANCH`, `V_TXN_DAILY`, `V_TXN_BRANCH`, `V_DATASETS`) already summed to what the Dashboard page shows, and `SELECT` on them for `WEB_ROLE` |

Script `02` is the only one that needs ACCOUNTADMIN, because only that role can create a resource monitor.

## Key pair

Make a key pair used only by the website and keep the private key out of the repo:

```bash
openssl genrsa 2048 | openssl pkcs8 -topk8 -v2 aes256 -inform PEM -out web_key.p8
openssl rsa -in web_key.p8 -pubout -out web_key.pub
```

Paste the body of `web_key.pub` into script `03`. Store the private key and its passphrase in the Vercel
environment variables (mark them Sensitive), the key as base64 on one line.

## Check

After script `03`, `SHOW GRANTS TO ROLE WEB_ROLE` lists exactly: USAGE on `WEB_WH`, USAGE on `PRD_RAW`,
USAGE on `PRD_RAW.OPS`, SELECT on `V_LOAD_STATUS_PUBLIC`. After script `04` it also lists USAGE on `PRD_GOLD`,
USAGE on `PRD_GOLD.DASHBOARD` and SELECT on the five `V_*` views of that schema, and nothing on the gold tables
themselves. Anything more should be removed.
