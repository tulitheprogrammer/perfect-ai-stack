FROM node:24-slim

# Pin the version: the build applies a source patch that targets this
# release's bundled layout.
RUN npm install -g @loreai/gateway@0.40.0

# Lore's local embedding provider (search.embeddings.provider: "local", the
# default) requires '@huggingface/transformers' at runtime, but the gateway
# package does not declare or install it — without it, recall silently degrades
# to FTS-only search on every project:
#   LocalProviderUnavailableError: '@huggingface/transformers' failed to
#   initialize. Recall will use FTS-only search.
#
# Installed globally next to the gateway so Node resolves it from the gateway's
# own directory. It bundles its own onnxruntime-node (with linux/arm64
# binaries) and the all-MiniLM-style embedder, so no extra native setup is
# needed. This must NOT be trimmed: the local provider is what keeps recall
# working offline and without an API key.
#
# Note: @loreai/onnxruntime-linux-arm64 (Lore's optional native fast path)
# SIGSEGVs on Apple Silicon hosts — 'Unknown CPU vendor: 0' — but that is a
# non-issue once this package is present, since transformers uses its own
# onnxruntime-node instead.
RUN npm install -g @huggingface/transformers@4.3.2

# ponytail: lore's gateway hardcodes a model-prefix -> provider route table
# (claude-*/gpt-*/deepseek-*/... -> api.anthropic.com / api.openai.com / ...)
# that wins over LORE_UPSTREAM_* and sends session traffic past LiteLLM (and
# Headroom). The table is not configurable, so patch it out: every model then
# falls through to LORE_UPSTREAM_OPENAI/ANTHROPIC (= LiteLLM). Upgrade path:
# if lore ever adds an official "route everything to upstream" flag, drop this
# patch. Fails the build loudly if the bundled layout changes.
RUN node -e 'const fs=require("fs");const p="/usr/local/lib/node_modules/@loreai/gateway/dist/index.cjs";let s=fs.readFileSync(p,"utf8");const re=/okr=\[[^\]]*\];/;if(!re.test(s))throw new Error("lore okr patch: pattern not found in bundle");fs.writeFileSync(p,s.replace(re,"okr=[];"));console.log("lore okr patch applied")'

# ponytail: in hosted mode lore skips loading .lore.json, so its worker router
# captures `Xe().model` as undefined and falls back to the hardcoded
# anthropic/claude-sonnet-4-6 default for query expansion (which receives no
# explicit model), ignoring LORE_WORKER_MODEL. Patch the default worker model to
# honor LORE_WORKER_MODEL first (same env this stack sets for the local worker).
# Upgrade path: drop this once lore uses workerModel/LORE_WORKER_MODEL in the
# hosted-mode default. Fails the build loudly if the bundled layout changes.
RUN node -e 'const fs=require("fs");const p="/usr/local/lib/node_modules/@loreai/gateway/dist/index.cjs";let s=fs.readFileSync(p,"utf8");const old="let r=Xe().model??{providerID:\"anthropic\",modelID:\"claude-sonnet-4-6\"}";if(!s.includes(old))throw new Error("lore worker model patch: pattern not found in bundle");const neu="let r=(()=>{let e=process.env.LORE_WORKER_MODEL;if(e){let t=e.indexOf(\"/\");return t>0?{providerID:e.slice(0,t),modelID:e.slice(t+1)}:{providerID:\"anthropic\",modelID:e}}return Xe().model??{providerID:\"anthropic\",modelID:\"claude-sonnet-4-6\"}})()";fs.writeFileSync(p,s.replace(old,neu));console.log("lore worker model patch applied")'

EXPOSE 3207
# --host 0.0.0.0 is required: the CLI binds 127.0.0.1 by default, which
# would make the published port unreachable from the host.
#
# No --local, deliberately: `lore start`'s documented defaults are hosted mode ON
# and remote-gateway mode ON, which is what this container needs — it IS the
# remote gateway, and its project root is a bind mount at /app, not a path on the
# client. Passing --local switches both off, which is how the startup banner ends
# up printing
#   remote gateway mode OFF (cwd fallback active)
#   LORE_HOSTED_MODE ... (current: false)     [should default true for `start`]
# and every session then has no project signal to attribute memory to. Those
# settings are read per request, so the same container now logs some turns with
# remoteGateway=false and later ones with true. Upgrade path: if a future gateway
# makes the hosted defaults wrong for a containerised gateway, pass the flags it
# wants explicitly instead of reaching for --local.
CMD ["lore", "start", "--port", "3207", "--host", "0.0.0.0"]
