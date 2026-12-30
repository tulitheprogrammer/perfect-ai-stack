# Pins, files, and traps

A quick index of where everything lives so a maintenance run does not
rediscover it.

## Pin locations

| Thing | File | Form | Current (Dec 2026) |
| --- | --- | --- | --- |
| Lore gateway | `Dockerfile` | `npm install -g @loreai/gateway@<ver>` | `0.40.0` |
| ONNX transformers | `Dockerfile` | `npm install -g @huggingface/transformers@<ver>` | `4.3.2` |
| Node base image | `Dockerfile` | `FROM node:24-slim` (tag, pulled on build) | `24-slim` |
| LiteLLM base image | `litellm/Dockerfile` | `FROM ghcr.io/berriai/litellm:main-latest@sha256:<digest>` | digest pinned |
| Headroom | `litellm/Dockerfile` | `pip install "headroom-ai[proxy,code]==<ver>"` | `0.46.0` |
| lat.md CLI | host/global, CI | unpinned `npm install -g lat.md` | latest (`0.13.14` at last check) |

Find the latest LiteLLM digest:

```sh
docker buildx imagetools inspect ghcr.io/berriai/litellm:main-latest | grep Digest
```

## Default-model touchpoints

- `bin/ai-stack.sh` — `DEFAULT_MODEL` (single definition; tests enforce this)
- `config/lore.json` — shared session + worker defaults (committed)
- `docker-compose.yml` — `LORE_WORKER_MODEL` env fallback
- `.env.example.md` — example `LORE_WORKER_MODEL`
- `config/litellm.yaml` — `model_list` entry; non-thinking by default, thinking
  models need `think: false`
- `scripts/check-ai-stack.sh` — section 8 live worker-answer check
- `README.md`, `docs/cursor.md` — user-facing docs

## Traps that have bitten

- **LiteLLM + thinking models**: Ollama sends reasoning on a separate channel
  LiteLLM drops. A thinking model without `think: false` returns HTTP 200 with
  empty `content`; Lore logs `worker empty response` / `lore-distill failed
  (no-response)` and distillation silently stops. Raising `max_tokens` does not
  help because Lore sets the worker limit.
- **Worker resolver**: `LORE_WORKER_MODEL` must be `openai/<model>` (slash
  present). No slash resolves to the `anthropic` provider. Worker must use the
  same provider as the session.
- **Batch path**: `LORE_BATCH_DISABLED=1` must remain the *string* `1`; LiteLLM
  has no Batch/File API and the fallback rewrites the worker model from the
  session provider.
- **Check isolation**: `scripts/check-ai-stack.sh` runs the real `models`
  command, which writes `config/lore.json` and `.env`. It snapshots and restores
  both on exit; if you add similar tests, preserve that trap.
- **Lore mount layout**: shared config is bind-mounted at `/app/.lore.json`;
  project files live at `AI_STACK_PROJECT_DIR`. `LORE_WORKER_MODEL` env wins
  over `.lore.json` for the worker.
- **Ollama single slot**: after switching models, a request to the other model
  can stall for minutes while Ollama unloads/loads. Test the default model
  directly and avoid calling a second large model immediately before it.
- **Headroom callback**: `headroom-ai` hooks LiteLLM internals. After a bump,
  confirm `Headroom: N->M tokens` still appears in LiteLLM logs and the
  pre-call pipeline runs, not just that the container starts.
- **Headroom prefix stability**: 0.46's default `compress()` rewrites the
  system message as the conversation grows, which busts provider prompt
  caching (DeepSeek cache-hit rate collapsed after the Dec 26 rebuild).
  `litellm/entrypoint.py` subclasses `HeadroomCallback` and passes
  `mode="agent", compress_system_messages=False` to keep earlier messages
  byte-identical. Keep that override when bumping Headroom and verify
  prefix stability across turns, not just token savings.
- **Gateway patch**: `Dockerfile` patches Lore's model-prefix routing so all
  session traffic goes through LiteLLM, and patches the worker default so it
  honors `LORE_WORKER_MODEL` before the hardcoded `anthropic/claude-sonnet-4-6`
  (hosted mode skips `.lore.json`, so query expansion otherwise ignores
  `LORE_WORKER_MODEL`). Both patches fail the build loudly on a bundle layout
  change. A gateway bump can change the bundle; re-run `check-ai-stack.sh` and
  verify a chat through the gateway.
- **Docker in CI/package**: `docker compose build --pull litellm lore` is the
  explicit rebuild path; `init` only builds when images are missing.
- **Push auth**: the remote uses SSH, which may fail on this machine with
  `Permission denied (publickey)`. `gh auth` is logged in; push over HTTPS
  (`git push https://github.com/tulitheprogrammer/perfect-ai-stack.git main`).
