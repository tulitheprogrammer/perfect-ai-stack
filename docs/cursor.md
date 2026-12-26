# Cursor setup

A Cursor-only install guide, covering **only** the parts of the stack Cursor
does not already have. Everything else you would normally configure in an IDE —
rules, codebase indexing, the MCP client — Cursor ships itself, so this guide
does not explain it.

## What Cursor already does, and what it doesn't

| Capability                       | In Cursor                                        | Take from this stack |
| -------------------------------- | ------------------------------------------------ | -------------------- |
| Rules / instructions             | ✅ `.cursor/rules/*.mdc`, `AGENTS.md`              | — skip               |
| Codebase retrieval               | ✅ Built-in semantic index                         | — skip               |
| MCP client                       | ✅ Native, `.cursor/mcp.json`                      | Just the config      |
| Hooks                            | ✅ Native, `.cursor/hooks.json`                    | Just registration    |
| **Memory across sessions**       | ❌ No. New chat, no idea what you decided last week | **Lore**             |
| **Context compression**          | ❌ No. Hits the window limit and stops             | **Headroom**         |
| **Structured project knowledge** | ❌ No. Indexes code, not the reasoning behind it   | **lat.md**           |

Cursor's index answers *"where is this symbol"*. It does not remember *"we tried
that migration and it deadlocked"*. That gap — memory, compression, and design
rationale — is the whole reason to wire this stack into Cursor.

> **Read this first.** Cursor cannot reach `localhost`. Its bring-your-own-key
> requests are routed through Cursor's own servers for prompt building, so a
> base URL of `http://localhost:3207` will never work — Cursor's backend tries to
> resolve it and fails. You need a **public HTTPS URL** (step 2). This is the
> single biggest difference from every other client in this repo, and the reason
> this guide exists.

## 1. Start the stack and pick a model

```sh
cd ~/code/your-project
npx perfect-ai-stack init
```

Confirm what you are serving — these exact IDs are what you type into Cursor
later:

```sh
curl -s http://localhost:3207/v1/models | python3 -m json.tool
```

For Cursor's **agent** mode, use `deepseek-flash`. Agent turns need reliable tool
calling, and the small local models (`qwen3:8b`, `ministral-3:8b`, and even the
14B default `qwen2.5-coder:14b`) are weak at it
— they tend to narrate the edit instead of emitting the tool call. Chat works
fine on any of them.

## 2. Expose the gateway over HTTPS

Cursor requires a public URL, so tunnel the gateway. Any of these works:

```sh
# ngrok
ngrok http 3207

# Cloudflare Tunnel (no warning page, stable hostname)
cloudflared tunnel --url http://localhost:3207
```

Take the public base URL and **append `/v1`** — that is the form Cursor wants:

```
https://<your-tunnel-host>/v1
```

Verify the URL from *outside* your machine before touching Cursor settings (a
phone on cellular data is fine — it just has to not be localhost):

```sh
curl -s https://<your-tunnel-host>/v1/models
```

You want JSON containing your model IDs. If you get an HTML page instead, the
tunnel is serving its own interstitial — free ngrok domains do this to
browser-like clients, and Cursor's proxied requests can trip it. Use a
paid/static ngrok domain, add the `ngrok-skip-browser-warning` header, or use
Cloudflare Tunnel.

### Before you leave the tunnel running

`litellm` runs with authentication **disabled** by design: it is a single-user
local stack, and `docker-compose.yml` sets
`LITELLM_DANGEROUSLY_PERMIT_WEAK_OR_UNSET_MASTER_KEY=true`. On localhost that is
harmless. Behind a public URL it is not — a keyless proxy that spends *your*
provider credits, reachable by anyone who learns the hostname.

Turn authentication on for the duration:

```sh
export LITELLM_MASTER_KEY=sk-pick-a-long-random-value
cd /path/to/perfect-ai-stack     # the stack dir — the CLI's hints print this path
docker compose up -d --force-recreate
```

Compose passes that value to Lore as `LORE_WORKER_API_KEY` too
(`${LITELLM_MASTER_KEY:-sk-litellm-master}`), so background distillation keeps
working. Verified behaviour once set:

| Request                              | Result |
| ------------------------------------ | ------ |
| no `Authorization` header            | `401`  |
| wrong key                            | `400`  |
| `Bearer sk-pick-a-long-random-value` | `200`  |

Use that same value as Cursor's API key in the next step. When you stop
tunnelling, `unset LITELLM_MASTER_KEY` and recreate to get the keyless local
setup back.

## 3. Point Cursor at the tunnel

In Cursor: **Settings → Models**, then the **OpenAI API Key** section.

1. Paste your key into the OpenAI API key field and click **Save**.
2. Turn **Use OpenAI API Key** ON.
3. Turn **Override OpenAI Base URL** ON and enter `https://<your-tunnel-host>/v1`.
4. Scroll to the model list, choose **Add Custom Model**, and enter the model ID
   **exactly** as `/v1/models` returned it — e.g. `deepseek-flash`.

Two things that trip people up, both worth checking twice:

- **A saved key is not enough.** The *Use OpenAI API Key* toggle is what routes
  traffic through your endpoint, and it can silently flip back off after a Cursor
  update. If requests suddenly go nowhere, check it first.
- **Do not alias to a built-in name.** Naming your custom model `GPT-4` or
  `gpt-4o` routes to Cursor's own model and fails with
  `AI Model Not Found — Model name is not valid`. The custom model name must
  match the ID your gateway serves.

Send one message, then confirm it arrived at the stack:

```sh
docker compose logs litellm --tail 5     # expect POST /v1/chat/completions ... 200
```

## 4. Know what the override costs you

**Override OpenAI Base URL is one global switch, not a per-model setting.** While
it is ON:

- **Cursor's own models stop working.** Composer, Grok, and anything else on
  Cursor's OpenAI-shaped route fail with
  `This model does not support custom API keys`, because the override redirects
  them at your gateway, which does not serve them.
- **Claude with your own Anthropic key breaks too.** Requests are sent to the
  override URL instead of Anthropic, and your gateway rejects the Anthropic key.
  There is no separate Anthropic base-URL field — only the OpenAI-shaped override
  exists.
- **Images need a recent Cursor.** Multimodal requests were long validated
  against `api.openai.com` and ignored the custom base URL, so attaching an image
  errored regardless of what your gateway supported. That was fixed in Cursor
  3.9.16 (June 2026); on an older build, expect image attachments to fail.

What still works normally: **Tab completion** always uses Cursor's built-in
models, custom key or not.

So the practical arrangement is: use Cursor's own models when you want Composer
or images, and flip the override on for sessions where you want memory and
compression. Do not expect both at once — Cursor's BYOK path is mutually
exclusive with its hosted models.

## 5. Give Cursor the knowledge graph

This is the one piece of wiring Cursor needs from you, because the MCP config
format is Cursor's own. Create `.cursor/mcp.json` in your project:

```json
{
  "mcpServers": {
    "lat": { "command": "lat", "args": ["mcp"] }
  }
}
```

The key is `mcpServers` in Cursor. Note that other editors in this repo's README
use a different key (`servers`, for Zed) — do not copy those blocks into Cursor.

`lat mcp` exposes `lat_search`, `lat_section`, `lat_expand`, `lat_locate`,
`lat_check`, and `lat_refs`, so the agent queries the graph by section instead of
grepping the tree.

### Let `lat init` do the rest — interactively

`lat init` wires Cursor for you, but only when it can ask you which agents to
set up:

```sh
cd ~/code/your-project && lat init
```

Tick **Cursor** in the menu. What it writes:

| File                   | Purpose                                       |
| ---------------------- | --------------------------------------------- |
| `.cursor/mcp.json`     | the `lat` MCP server (same as above)          |
| `.cursor/hooks.json`   | a `stop` hook running `lat hook cursor stop`  |
| `.cursor/rules/lat.md` | a rules file describing the lat.md workflow   |

> **`npx perfect-ai-stack init` cannot do this for you.** It runs `lat init` with
> stdin closed, so `lat init` selects no agents and writes no `.cursor/` files at
> all — you get `lat.md/` and nothing else. Re-running `lat init` interactively in
> your project is a required step, not an optional one.

Two caveats worth knowing before you commit anything:

- **`lat init` adds `.cursor` to your `.gitignore`**, because hook and MCP configs
  can contain local absolute paths. Cursor's own docs suggest committing
  `.cursor/mcp.json` and your rules so a team shares them. Pick one: commit
  `.cursor/mcp.json` and un-ignore it, or accept that every teammate re-runs
  `lat init`. (`lat init` skips adding the ignore entry when `.cursor/` is already
  tracked in git, so committing first and re-running afterwards is safe.)
- **Cursor ignores `.cursor/rules/lat.md`.** Cursor project rules must be `.mdc`
  files with `description` / `globs` / `alwaysApply` frontmatter; a plain `.md`
  file in `.cursor/rules` is skipped. The lat.md workflow still reaches Cursor
  through the **MCP server** above and the `stop` hook, so nothing is lost — but
  do not expect that rules file to be read. If you want an always-applied
  instruction, put it in `AGENTS.md`, which Cursor does honour.

### Optional: pre-approve the lat tools

By default Cursor asks before each MCP tool call, which is tedious for a tool
meant to be called before every task. Pre-approve just the `lat` server:

```json
// <workspace>/.cursor/permissions.json  (commit it)  or  ~/.cursor/permissions.json
{
  "mcpAllowlist": ["lat:*"]
}
```

The IDE and the CLI read **different files** with **different schemas** — do not
mix them up:

| Client | File                                             | Schema                                       |
| ------ | ------------------------------------------------ | -------------------------------------------- |
| IDE    | `.cursor/permissions.json`                       | `{"mcpAllowlist": ["lat:*"]}`                |
| CLI    | `.cursor/cli.json` / `~/.cursor/cli-config.json`  | `{"permissions": {"allow": ["Mcp(lat:*)"]}}` |

The IDE form overrides the in-app MCP allowlist entirely while present, and the
per-user and per-repo files are concatenated rather than one winning. If your
team admin controls Run Mode from the dashboard, neither file can add entries.

## Verify the whole chain

```sh
# 1. the gateway serves your models, through the tunnel
curl -s https://<your-tunnel-host>/v1/models

# 2. a real completion is accepted (401 here means the master key is on and you
#    did not send it; 400 means the key is wrong)
curl -s https://<your-tunnel-host>/v1/chat/completions \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H 'Content-Type: application/json' \
  -d '{"model":"deepseek-flash","messages":[{"role":"user","content":"say ok"}]}'

# 3. the request actually reached the stack
docker compose logs litellm --tail 5
```

Then in Cursor: a normal chat message returns text, and the agent can call
`lat_search`. To confirm the server registered, open the MCP settings (in
**Cursor Settings → MCP**, or the tools list at the top of the chat panel) — `lat`
should be listed with its tools.

## Troubleshooting

**`AI Model Not Found — Model name is not valid`**
The custom model name does not match what the gateway serves. Add a model whose
ID is byte-for-byte what `/v1/models` returned, and make sure it is not aliased
to a built-in Cursor name.

**Works in `curl`, fails in Cursor**
Cursor's backend is what does the fetching, so the tunnel must be reachable from
the public internet, not just from your shell. Re-check the URL ends in `/v1`,
that it is `https`, and that the tunnel process is still running (free ngrok URLs
change on every restart — the old one in your settings goes dead silently).

**Sudden 401s that used to work**
Either the *Use OpenAI API Key* toggle flipped off after an update, or you set
`LITELLM_MASTER_KEY` and Cursor is still sending the old key value. Update the key
in Settings → Models, then Save.

**Composer / Grok stopped working**
Expected while *Override OpenAI Base URL* is ON. See
[step 4](#4-know-what-the-override-costs-you). Turn the override off to get
Cursor's hosted models back.

**Image attachments error out**
Update Cursor — this was fixed in 3.9.16 (June 2026). On an older build the
multimodal path bypasses your base URL entirely.

**Agent replies are empty or it never calls a tool**
Switch the custom model to `deepseek-flash`. Small local models do not reliably
emit OpenAI-style tool calls, which Cursor's agent requires. This is separate
from the empty-content trap described in the main README's Quick start, which is
already fixed for the shipped local models at the gateway (the default worker
`qwen2.5-coder:14b` is non-thinking; `qwen3:8b` is pinned to `think: false`).

**Nothing is remembered between chats**
Memory is Lore's job, and it only sees traffic that goes *through* the gateway —
which is why the override has to be ON. Check distillation is running
(`docker compose logs lore --tail 20`) before blaming Cursor.

## What this guide deliberately omits

Rules authoring, `.mdc` frontmatter, indexing behaviour, MCP transport details,
and hook payloads are all documented by Cursor and work out of the box. This
guide only covers the tunnel, the BYOK wiring, and the three capabilities Cursor
lacks. For the stack itself — models, costs, architecture — see the
[main README](../README.md).
