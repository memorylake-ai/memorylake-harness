# MemoryLake MCP connector for WorkBuddy

A [WorkBuddy connector](https://open.workbuddy.cn/docs/connector) of the
**MCP** kind, uploaded to the WorkBuddy open platform (open.workbuddy.cn).
Connecting it signs the user in to MemoryLake with OAuth in the browser and
gives the agent MemoryLake's memory and library tools over MCP. Nothing is
installed on the machine.

## How it relates to the other WorkBuddy integrations

| Integration | Where | What it gives |
| --- | --- | --- |
| Plugin | [`workbuddy-plugin/`](../workbuddy-plugin/) | Everything in one install: automatic memory through hooks, the CLI inside the plugin, a sign-in page, skills |
| MCP connector (`source: memorylake`) | this directory | Memory and library tools over MCP, cloud OAuth |
| CLI connector (`source: memorylake`) | [`workbuddy-connector/`](../workbuddy-connector/) | The whole CLI surface on demand: memory, workspaces, projects, files, team and access |

A connector has no hooks, so the agent calls MemoryLake only when it decides
to. The skill's `description` is what pushes it to: search before answering,
and copy every memory change to MemoryLake.

Both connectors declare the same `source`; see
[`workbuddy-connector/README.md`](../workbuddy-connector/README.md).

## Layout

```
workbuddy-mcp-connector/
├── README.md                    this file, not part of the package
└── memorylake/                  the package to submit
    ├── connector-meta.json      listing text, example prompts, version, the OAuth server URL
    ├── mcp.json                 the MCP server URL
    ├── icon.png
    └── skills/
        └── memorylake/
            └── SKILL.md         the skill WorkBuddy gives the model
```

The listing text, example prompts and skill are in Chinese, for the Chinese
WorkBuddy platform. The pre-commit hook rejects Chinese text, so commits that
touch these files use `git commit --no-verify`; run the hook's other checks
first and say so in the pull request.

## What the model reads, and from where

- **The skill's `description`**, from `SKILL.md`. WorkBuddy shows the model
  only this line, in the Skill tool's list of skills, and cuts it to 200
  characters for a skill used or installed recently and to 100 otherwise.
  Keep it under 200 and put what matters most in the first 99.
- **The skill body**, from `SKILL.md`, once the model invokes the skill.
- **The tool descriptions**, from the MCP server's `tools/list`. They come
  from the MemoryLake MCP service (the `memorylake-mcp` repository), not from
  this package. The China deployment (`app.memorylake.cn`) serves them in
  Chinese.

`examples_zh` and `examples_en` in `connector-meta.json` show only in
WorkBuddy's interface. The MCP server's `instructions` do not reach the
model.

## Build the upload zip

Bump `version` in `connector-meta.json` and `ai.workbuddy.version` in
`SKILL.md` together, then run:

```bash
cd workbuddy-mcp-connector
zip -r memorylake-workbuddy-mcp-connector-<version>.zip memorylake -x '*.DS_Store'
```

The zip has one top-level folder, `memorylake/`, the same layout as the
published 1.0.1. It is ignored by git; do not commit it.
