# Web monitor (Snowflake side)

Objects that let tuannn.com read the load status from `PRD_RAW.OPS.LOAD_LOG`. They are kept apart from the
pipeline scripts in [`snowflake/`](..): dropping this folder's objects does not touch loading or dbt.

The website reads one secure view through its own user, role and warehouse:

```
tuannn.com (Vercel API route)  ->  WEB_USER / WEB_ROLE / WEB_WH  ->  PRD_RAW.OPS.V_LOAD_STATUS_PUBLIC  ->  LOAD_LOG
```

## Scripts

Run in order, after the pipeline scripts `11` and `13`.

| Script | Role | Creates |
|---|---|---|
| `01` | SYSADMIN | Secure view `OPS.V_LOAD_STATUS_PUBLIC`: one row per dataset and date, last 30 days, no messages or SQL text |
| `02` | SYSADMIN, ACCOUNTADMIN | `WEB_WH` (XSMALL, 60 s auto-suspend, 30 s statement timeout) and the resource monitor `WEB_WH_MONITOR` (1 credit per day) |
| `03` | SECURITYADMIN, SYSADMIN | `WEB_ROLE`, its grants, and the key-pair service user `WEB_USER` |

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
USAGE on `PRD_RAW.OPS`, SELECT on `V_LOAD_STATUS_PUBLIC`. Anything more should be removed.
