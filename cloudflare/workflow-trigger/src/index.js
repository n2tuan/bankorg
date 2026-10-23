// Starts a GitHub Actions workflow on a Cloudflare cron trigger (workflow_dispatch API).
// Secret: GITHUB_TOKEN, a fine-grained token for the repo with Actions: read and write.

const WORKFLOW_BY_CRON = {
  "30 17 * * *": "daily-feed.yml",
  "30 22 * * *": "daily-dbt-staging.yml",
};

async function dispatch(env, workflow, inputs) {
  const res = await fetch(
    `https://api.github.com/repos/${env.GITHUB_REPO}/actions/workflows/${workflow}/dispatches`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${env.GITHUB_TOKEN}`,
        Accept: "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "bankorg-workflow-trigger",
      },
      body: JSON.stringify({ ref: "main", inputs }),
    },
  );
  if (res.status !== 204) throw new Error(`${workflow}: dispatch failed ${res.status} ${await res.text()}`);
  console.log(`${workflow}: dispatched`);
}

export default {
  // Cron trigger: the date input is left empty, so the workflow uses yesterday in Vietnam time
  async scheduled(event, env) {
    const workflow = WORKFLOW_BY_CRON[event.cron];
    if (!workflow) throw new Error(`no workflow for cron ${event.cron}`);
    await dispatch(env, workflow, {});
  },
};
