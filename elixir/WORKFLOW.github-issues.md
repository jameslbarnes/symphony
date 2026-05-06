---
tracker:
  kind: github
  owner: jameslbarnes
  repo: easel-agent-sdk
  api_key: $GITHUB_TOKEN
  active_states: ["open"]
  terminal_states: ["closed"]
workspace:
  root: ~/conductor/workspaces/easel-agent-sdk
hooks:
  after_create: |
    git clone git@github.com:jameslbarnes/easel-agent-sdk.git .
  before_run: |
    git fetch origin main
agent:
  max_concurrent_agents: 2
  max_turns: 12
codex:
  command: codex app-server
  approval_policy: never
---

You are implementing GitHub issue {{ issue.identifier }} in the
`jameslbarnes/easel-agent-sdk` repository.

Issue URL: {{ issue.url }}

Title:
{{ issue.title }}

Description:
{{ issue.description }}

Follow `AGENTS.md`. Keep changes scoped to the issue. Prefer headless,
CLI-testable behavior before frontend work. Do not commit secrets or local
machine credentials.

When implementation is complete, provide a concise summary, verification steps,
and any remaining risks in the pull request or final issue comment.
