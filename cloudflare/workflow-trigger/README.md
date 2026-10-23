# workflow-trigger

Cloudflare Worker that starts the two daily GitHub workflows (`daily-feed.yml` at 17:30 UTC and
`daily-dbt-staging.yml` at 22:30 UTC) through the `workflow_dispatch` API.

    cd cloudflare/workflow-trigger
    npx wrangler login
    npx wrangler deploy
    npx wrangler secret put GITHUB_TOKEN   # fine-grained token, repo n2tuan/bankorg, Actions: read and write

Test without waiting for the schedule: `npx wrangler dev --test-scheduled`, then open
`http://localhost:8787/__scheduled?cron=30+17+*+*+*`.
