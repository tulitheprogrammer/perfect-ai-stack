---
name: perfect-ai-stack-maintenance
description: Maintain the perfect-ai-stack repository — update Docker image pins and bundled tools to the latest versions (@loreai/gateway, @huggingface/transformers, headroom-ai, LiteLLM digest, lat.md CLI), change the default local model across config/scripts/docs, rebuild and verify the stack, and push changes. Use whenever the user asks to update the stack, bump versions, make tools/images latest, change the default model or worker model, rebuild containers, or run the maintenance checks for perfect-ai-stack.
---

# perfect-ai-stack maintenance

This skill lives in `.agents/skills/` so it is agent-agnostic: any agent that
supports repository skills can load it, not just OpenCode.

Two recurring jobs: **refresh dependency/tool pins** and **change the default
model**. Both end the same way: rebuild, verify through the real gateway path,
update docs, commit, push.

Read `references/pins-and-gotchas.md` before editing. It lists the exact files
and traps that have bitten before.

## Workflow

### 1. Check what is actually stale

Run these before changing anything, and compare with the files in the repo:

```sh
# Node tools pinned in Dockerfile
npm view @loreai/gateway version
npm view @huggingface/transformers version
npm view lat.md version

# Python tool pinned in litellm/Dockerfile
python3 -m pip index versions headroom-ai | head -1

# LiteLLM base image digest (must stay a digest pin, not a floating tag)
docker buildx imagetools inspect ghcr.io/berriai/litellm:main-latest | grep Digest

# Current local pins
grep -nE '@loreai/gateway@|@huggingface/transformers@' Dockerfile
grep -nE 'FROM .*litellm@sha256:|headroom-ai\[' litellm/Dockerfile
lat --version
```

`@loreai/gateway` is the Lore gateway contract: bumping it may change internal
resolver code or mount behaviour, so re-run `scripts/check-ai-stack.sh` and
inspect the gateway bundle if a check fails. `headroom-ai` hooks LiteLLM's
internal pre-call callback API — bump it deliberately and confirm
`Headroom: N->M tokens` lines still appear in `docker compose logs litellm`.

### 2. Update pins

Edit only the authoritative files:

- `Dockerfile`: `@loreai/gateway@<version>`, `@huggingface/transformers@<version>`
- `litellm/Dockerfile`: LiteLLM `FROM ...@sha256:<digest>` and `headroom-ai[...]==<version>`
- `lat.md` is intentionally installed unpinned in `setup_lat` and the CI
  workflow. Do not add a version pin there; `ai-stack update` already refreshes
  the host CLI with `npm install -g lat.md@latest`.
- `node:24-slim` is a tag, not a digest pin; `docker compose build --pull`
  refreshes it for users.
- If the repository package changed, bump `package.json` `version` and update
  any README version mentions.

### 3. Change a default model (only if asked)

Search for every occurrence before editing:

```sh
grep -rn 'qwen2\.5-coder:14b\|qwen3:8b\|DEFAULT_MODEL' \
  bin/ai-stack.sh docker-compose.yml .env.example.md config/lore.json \
  config/litellm.yaml scripts/check-ai-stack.sh README.md docs/cursor.md
```

Files that must agree:

- `bin/ai-stack.sh`: `DEFAULT_MODEL` is defined once; checks assert no code path
  hardcodes the model name.
- `config/lore.json`: committed shared defaults for session (`model`) and
  worker (`workerModel`).
- `docker-compose.yml`: `LORE_WORKER_MODEL=${LORE_WORKER_MODEL:-openai/<model>}`
- `.env.example.md`: `LORE_WORKER_MODEL=`
- `config/litellm.yaml`: the model entry must be present and active. A
  non-thinking model needs no `think: false`; a thinking model (e.g. `qwen3:8b`)
  **must** keep `think: false` or LiteLLM returns empty content in the worker.
- `scripts/check-ai-stack.sh` section 8: update the payload model and the
  expectation text. The test snapshots and restores `.env` and
  `config/lore.json`, so running checks no longer clobbers the developer's
  local selection.
- `README.md` and `docs/cursor.md`: update defaults, model tables, quick-start
  pull commands, examples, environment table, architecture diagram, and
  troubleshooting references. Keep the measured-eval story accurate: do not
  claim a model is "measured-best" without a run.

The developer's local `.env` / `.lore.json` may point at a different session
model (for example `deepseek-flash`). Preserve those local files; they are
ignored by git and are not the shipped defaults.

### 4. Rebuild and verify end-to-end

```sh
docker compose build --pull litellm lore
docker compose up -d
```

Wait for `http://localhost:3207/v1/models`, then verify both the new versions
and the real request path:

```sh
curl -s http://localhost:3207/v1/models | python3 -m json.tool
# direct gateway chat with the configured default worker — expect non-empty
# content, finish_reason "stop", valid JSON when asked for JSON
sh scripts/eval-worker.sh <model>
sh scripts/check-ai-stack.sh

# inside containers
docker exec ai-litellm /app/.venv/bin/python -c 'import headroom; print(headroom.__version__)'
docker exec ai-lore npm ls -g --depth=0

# logs: no errors/tracebacks, and Headroom compression still fires
docker compose logs litellm | grep -E 'Headroom:|error|Traceback' | tail
docker compose logs lore | grep -iE 'worker|empty response|error|fail' | tail
```

`scripts/check-ai-stack.sh` must end with `PASS ... (38 cases)` (or the current
count). If the gateway is down that script prints `skip` for live checks rather
than failing. Ollama can only hold one large model on the 24 GB machine; a
request to a non-default model right after swapping models may time out — do not
mistake a model-swap stall for a broken gateway.

### 5. Docs, commit, push

- Update README/docs when defaults or tool versions changed in a user-visible
  way.
- `git add` every modified file. Never leave `.lore.md` modified or untracked;
  if it exists, stage it. Never commit `.env` or `.lore.json`.
- Push with the GitHub CLI credential helper if SSH is denied:

```sh
git push https://github.com/tulitheprogrammer/perfect-ai-stack.git main
```

Then report the commit hash, the versions actually installed/verified, and the
check results.
