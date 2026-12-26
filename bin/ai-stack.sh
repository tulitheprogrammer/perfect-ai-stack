#!/usr/bin/env bash
set -euo pipefail

# ai-stack — Docker-based AI proxy stack
# LiteLLM (+ Headroom compression) + Lore run in Docker; lat.md knowledge
# graph scaffolded per-repo with a git pre-commit hook for doc enforcement.

# Resolve $0 through symlinks: npx/npm invoke the bin via a symlink in
# node_modules/.bin, so dirname"$0" would be that .bin dir and ".." would
# land in node_modules (no docker-compose.yml there). Follow the chain to the
# real script inside the package, then the stack root is one level up.
SCRIPT="$0"
while [ -L "$SCRIPT" ]; do
  TARGET="$(readlink "$SCRIPT")"
  case "$TARGET" in
    /*) SCRIPT="$TARGET" ;;
    *)  SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$TARGET" ;;
  esac
done
DIR="$(cd "$(dirname "$SCRIPT")/.." && pwd)"
CMD="${1:-help}"

# The shipped default model, used for onboarding, --reset, and as the fallback
# shown when no selection is stored. Must exist as a model_name in
# config/litellm.yaml and be pulled in Ollama for a fresh machine to work with no
# setup. Kept in one place because it appeared in seven spots that had to agree;
# changing it should be a one-line edit.
DEFAULT_MODEL="qwen2.5-coder:14b"

wizard() {
  # `read`/`read -n1` fail on non-TTY stdin (EOF), and under `set -e` that
  # kills the wizard silently mid-flow. Fail loudly instead.
  if [ ! -t 0 ]; then
    echo "  The wizard is interactive — run it in a terminal."
    exit 1
  fi
  # .env is written to the STACK dir ($DIR) regardless of where you invoke the
  # wizard, because docker compose only auto-loads .env from the directory
  # holding docker-compose.yml. Writing it to the caller's project (the old
  # behaviour) produced a .env that was silently never read. Shell exports need
  # no file at all, so this is the only case where the location matters.
  if [ "$PWD" != "$DIR" ]; then
    echo "  Note: a .env written here lands in the stack dir, not this project:"
    echo "    $DIR/.env"
    echo "  (docker compose only auto-loads .env from its own dir.) Prefer just"
    echo "  exporting the key in your shell profile — no file needed."
    echo ""
  fi
  echo "┌─────────────────────────────────────────────┐"
  echo "│  perfect-ai-stack — Setup Wizard             │"
  echo "└─────────────────────────────────────────────┘"
  echo ""

  MISSING=""

  # Both API keys are OPTIONAL — a local-only stack (Ollama) needs neither, and
  # nobody needs both. So these checks are informational: they report what the
  # wizard found without ever blocking on a key for a provider you don't use.
  report_var() {
    local name="$1" alt="$2"
    local val
    val="$(eval echo \$$name 2>/dev/null || true)"
    if [ -n "$val" ]; then
      echo "  $name is set"
    elif [ -n "$alt" ] && [ -n "$(eval echo \$$alt 2>/dev/null || true)" ]; then
      echo "  $name is set (via $alt)"
    else
      echo "  $name is not set"
      MISSING="$MISSING $name"
    fi
  }

  # DEEPSEEK_API_KEY is canonical; OPENAI_API_KEY is the legacy name
  # (docker-compose.yml sets both, each falling back to the other), so either
  # satisfies it. Never report a legacy-only export as missing — the wizard
  # would then offer to re-persist a key that already works.
  report_var "ANTHROPIC_API_KEY" ""
  report_var "DEEPSEEK_API_KEY" "OPENAI_API_KEY"

  echo ""
  # The menu is offered even when every key is already set, because `wizard`
  # means "write me a .env" — exiting early made the command silently do nothing
  # in exactly the case where the user asked for a file. Keys already exported
  # are still skipped by prompt_var, so no duplicate lines are written; the
  # shell export stays the source of truth.
  if [ -z "$MISSING" ]; then
    echo "  All keys are already set in your environment."
    echo "  Nothing further is needed — a .env is optional. Continuing in case you"
    echo "  want one for other variables."
  else
    echo "  Not set:$MISSING — both are optional (needed only for Claude / DeepSeek)."
    echo "  Press Enter to skip any you don't use — a local-only stack needs neither."
  fi

  echo ""
  echo "  1) Print export commands (copy-paste into terminal)"
  echo "  2) Save to .env file (STACK dir, where docker compose auto-loads it)"
  echo "  3) Both"
  echo "  4) Do nothing — keys are already in my environment"
  echo ""
  # Single-keypress choice: reads one digit, no Enter required.
  printf "  Choose [1/2/3/4] (default: 1): "
  IFS= read -r -n1 CHOICE_KEY
  echo ""
  # Empty (Enter/EOF) -> default 1.
  CHOICE="${CHOICE_KEY:-1}"

  # 4 = leave the environment alone. Treated as "nothing to do": no file, no
  # export lines, and a clean message rather than an empty prompt cycle.
  if [ "$CHOICE" = "4" ]; then
    echo "  Nothing written — using your environment as-is."
    echo "  Run: ai-stack start"
    exit 0
  fi

  case "$CHOICE" in
    2|3)
      # Deliberately the STACK dir, not $PWD. Docker Compose only auto-loads
      # .env from the directory holding the compose file, so a .env written into
      # the user's project would be silently ignored.
      ENV_FILE="$DIR/.env"
      echo "# perfect-ai-stack" > "$ENV_FILE"
      echo "# Generated by: ai-stack wizard" >> "$ENV_FILE"
      echo "" >> "$ENV_FILE"
      ;;
  esac

  prompt_var() {
    local name="$1" desc="$2" default="${3:-}"
    local val
    val="$(eval echo \$$name 2>/dev/null || true)"
    if [ -n "$val" ]; then
      # Already exported in your shell — docker compose reads it from there, so
      # copying it into .env would only create a second copy to keep in sync.
      echo "  $name is set (environment)"
      return 0
    fi

    if [ -n "$default" ]; then
      printf "  %s (%s) [%s]: " "$name" "$desc" "$default"
    else
      printf "  %s (%s): " "$name" "$desc"
    fi
    read -r INPUT
    INPUT="${INPUT:-$default}"
    if [ -z "$INPUT" ] && [ -z "$default" ]; then
      echo "    Skipped"
      case "$CHOICE" in
        2|3)
          echo "# $name=" >> "$ENV_FILE"
          ;;
      esac
      return 0
    fi

    case "$CHOICE" in
      1|3)
        echo ""
        echo "  Run this in your terminal:"
        echo "    export $name=\"$INPUT\""
        echo ""
        ;;
    esac
    case "$CHOICE" in
      2|3)
        echo "$name=\"$INPUT\"" >> "$ENV_FILE"
        echo "  Saved to .env"
        ;;
    esac
  }

  prompt_var "ANTHROPIC_API_KEY" "Only if using Claude (chat model)" ""
  prompt_var "DEEPSEEK_API_KEY" "Only if using DeepSeek (chat model)" "$OPENAI_API_KEY"

  echo ""
  if [ "$CHOICE" != "1" ]; then
    echo "  Done! .env written to $ENV_FILE"
  else
    echo "  Done!"
  fi
}

check_deps() {
  if ! command -v docker >/dev/null 2>&1; then
    echo ""
    echo "  Docker isn't installed (or isn't on your PATH)."
    echo ""
    echo "  The gateway (LiteLLM + Headroom + Lore) runs in Docker."
    echo "  Install Docker Desktop:  https://docs.docker.com/get-docker/"
    echo ""
    echo "  Already have it open? Make sure the app is running, then retry."
    echo ""
    echo "  Don't want Docker at all? Run Lore natively instead:"
    echo "    npm i -g @loreai/gateway && lore start"
    echo "  (no Headroom compression; same http://localhost:3207/v1 endpoint)"
    echo ""
    exit 1
  fi
  # `docker volume`/`compose` need the daemon up; a stopped Docker Desktop is
  # the most common newbie failure and gives a confusing error deeper in.
  if ! docker info >/dev/null 2>&1; then
    echo ""
    echo "  Docker is installed but the daemon isn't responding."
    echo "  Start Docker Desktop and wait for it to finish booting, then retry."
    echo ""
    exit 1
  fi
}

# Install a GitHub Actions workflow that runs `lat check` on push/PR.
#
# Complements the pre-commit hook: the hook is local and bypassable
# (`--no-verify`), and never runs on pull requests. `lat check` is the same
# command in both places, so CI failures here are exactly what a committer
# would have seen locally.
#
# Skips silently when the target is not a GitHub repo, or when a workflow
# mentioning `lat check` already exists (so a user's own tuned workflow is
# never clobbered).
install_lat_workflow() {
  local target="$1"
  [ -d "$target/.git" ] || return 0

  # GitHub only? A remote pointing anywhere else means this file is dead weight.
  if ! git -C "$target" remote -v 2>/dev/null | grep -q 'github\.com'; then
    return 0
  fi

  local dir="$target/.github/workflows"
  local file="$dir/lat.yml"

  if [ -f "$file" ]; then
    return 0
  fi
  # Any existing workflow that already validates lat — leave it alone.
  if [ -d "$dir" ] && grep -rqsl 'lat check' "$dir" 2>/dev/null; then
    echo "  lat CI: existing workflow already runs 'lat check'"
    return 0
  fi

  mkdir -p "$dir" || return 0
  cat > "$file" <<'YAML'
# Validates the lat.md knowledge graph on every push and PR.
#
# The local pre-commit hook only guards `git commit`; it can be skipped with
# --no-verify and does not run for PRs from forks. This is the enforcement
# that cannot be bypassed.
name: lat

on:
  push:
    branches: [main, master]
  pull_request:

permissions:
  contents: read

jobs:
  check:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      # Pinned loosely on purpose: `lat check` is the contract, and the graph
      # format is stable across 0.x. Re-run this workflow after a major bump if
      # validation output changes shape.
      - uses: actions/setup-node@v4
        with:
          node-version: '24'
      - run: npm install -g lat.md
      - run: lat check
YAML
  echo "  lat CI: added .github/workflows/lat.yml"
}

# Install the git pre-commit hook that runs `lat check` on every commit in
# the given project. Idempotent: creates .git/hooks/pre-commit if missing,
# appends `lat check` to an existing hook that lacks it, skips if already
# present. Skipped (with a notice) when the target is not a git repository.
#
# The hook is only installed when `lat.md/` exists AND `lat` is runnable:
# `lat check` exits non-zero without a graph, so installing it into a project
# that was never initialized would block every commit. Callers run this AFTER
# scaffolding so the graph is usually present.
install_lat_hook() {
  local target="$1"
  if [ ! -d "$target/.git" ]; then
    echo "  (not a git repository — skipping pre-commit hook)"
    return 0
  fi
  if [ ! -d "$target/lat.md" ]; then
    echo "  (no lat.md/ yet — skipping pre-commit hook, re-run setup-lat after lat init)"
    return 0
  fi
  if ! command -v lat >/dev/null 2>&1; then
    echo "  (lat not on PATH — skipping pre-commit hook)"
    return 0
  fi
  local hook="$target/.git/hooks/pre-commit"
  if [ ! -f "$hook" ]; then
    mkdir -p "$(dirname "$hook")"
    cp "$DIR/scripts/pre-commit-hook.sh" "$hook"
    chmod +x "$hook"
    echo "  pre-commit hook installed (.git/hooks/pre-commit)"
  elif ! grep -q "lat check" "$hook" 2>/dev/null; then
    printf '\n# lat.md validation\n' >> "$hook"
    printf 'exec lat check 2>&1\n' >> "$hook"
    echo "  pre-commit hook updated (appended lat check)"
  else
    echo "  pre-commit hook already runs lat check"
  fi
}

# Scaffold + start in one step, for a project that has nothing set up yet.
# Meant to be run from the project you want to use, and safe to re-run.
#
# Idempotent and fast on re-runs: if the gateway is already healthy we skip
# `docker compose up` entirely, so pointing a second project at the stack does
# not bounce the containers a first project is mid-session in.
#
# Flow: start gateway -> pick models -> scaffold lat.md -> print IDE config.
# Model choice comes before scaffolding so the written .lore.json is in place
# before any session can run with the wrong worker.
#
# Non-interactive runs (npx in a script, CI) skip the prompts and write the
# defaults, so `init` never hangs waiting for input.
init() {
  local target="$PWD"
  echo "┌─────────────────────────────────────────────┐"
  echo "│  perfect-ai-stack — project init             │"
  echo "└─────────────────────────────────────────────┘"
  echo ""
  echo "Project: $target"
  echo ""

  if gateway_is_up; then
    # A running gateway is already mounted to SOME project (compose bakes the
    # mount at container creation), so this project's files are invisible to it
    # unless that project IS this one. Saying nothing here is how a correct
    # .lore.json goes unread and the worker silently falls back. Detect and say
    # so instead of skipping in silence.
    local mounted
    mounted="$(docker inspect ai-lore --format '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' 2>/dev/null || true)"
    if [ -n "$mounted" ] && [ "$mounted" != "$target" ]; then
      echo "  Gateway already running, mounted to a different project:"
      echo "    mounted:  $mounted"
      echo "    this one: $target"
      echo ""
      echo "  Lore can only read the mounted project's .lore.json, so THIS"
      echo "  project's settings are not in effect. To switch the gateway over:"
      echo "    ai-stack stop && cd $target && ai-stack init"
      echo ""
      echo "  Continuing with the shared worker model (LORE_WORKER_MODEL), which"
      echo "  applies across projects regardless of the mount."
      echo ""
    else
      echo "  Gateway already running — skipping startup."
    fi
  else
    check_deps
    # Capture the project dir BEFORE cd-ing to the stack dir: start_stack reads
    # $PWD to set AI_STACK_PROJECT_DIR, which becomes the :/app mount. Without
    # this, the cd below wins and the stack dir mounts instead — so Lore finds
    # no .lore.json, falls back to its hardcoded anthropic/claude-sonnet-4-6
    # worker model, and every worker call 400s. `start` exports it the same way.
    export AI_STACK_PROJECT_DIR="${AI_STACK_PROJECT_DIR:-$target}"
    # The gateway is shared across projects: start it from the stack dir (docker
    # compose only reads .env and the compose file from there), then scaffold
    # the caller's project. init() writes no file into the stack dir — the one
    # exception in this script is the wizard's .env, which must live there to be
    # read at all.
    ( cd "$DIR" && start_stack )
  fi

  choose_models "$target"
  setup_lat "$target"
  print_client_config
}

# Pick the session + worker models during onboarding, and set the curator
# default. Writes .lore.json (merging, so a re-run keeps other keys).
#
# Non-interactive: keep whatever .lore.json already says, else write defaults.
#
# The defaults are only written if they are actually usable. On a fresh machine
# Ollama may not be running or qwen2.5-coder:14b may not be pulled, and writing a worker
# that cannot answer would fail later in the background where it is invisible.
# Fall back to any local model, and to the session model only as a last resort.
choose_models() {
  local target="$1"
  local cfg="$target/.lore.json"

  if [ ! -t 0 ]; then
    if [ -f "$cfg" ]; then
      echo "  Models: keeping existing .lore.json"
      show_model_state "$cfg"
      return 0
    fi

    local session worker
    if model_is_available "$DEFAULT_MODEL" && model_is_local "$DEFAULT_MODEL"; then
      session="$DEFAULT_MODEL"; worker="$DEFAULT_MODEL"
    else
      # Prefer any local model; DEFAULT_MODEL is only the shipped favourite.
      worker="$(available_models | awk -F'\t' '$2=="local" {print $1; exit}')"
      session="$worker"
    fi

    if [ -z "$worker" ]; then
      echo "  Models: none available yet — no .lore.json written."
      echo "  Start Ollama and pull a model, then re-run:  ollama pull $DEFAULT_MODEL"
      return 0
    fi
    echo "  Models: defaults ($session session + worker, curator off)"
    write_model_choice "$target" "$session" "$worker"
    return 0
  fi

  echo "  Models — press Enter to accept the defaults."
  echo "  Defaults are the local $DEFAULT_MODEL pair and cost nothing to run."
  echo ""
  models "" ""
}

# Is the gateway already serving? Cheap enough to call before every start.
gateway_is_up() {
  curl -sf -o /dev/null --max-time 3 http://localhost:3207/v1/models 2>/dev/null
}

# Models this project can actually use: served by the gateway (so LiteLLM
# knows the provider, key and pricing) AND, for Ollama-backed models, pulled.
# A model that is in config/litellm.yaml but not pulled registers fine and then
# fails at request time with a confusing "model not found" — so it is not
# "available", and must not be offered as a choice.
#
# Prints `name<TAB>local|remote`. Anything Ollama has a tag for is local; the
# rest are remote providers reached through LiteLLM.
available_models() {
  local served pulled
  served="$(curl -sf --max-time 5 http://localhost:3207/v1/models 2>/dev/null \
    | tr ',' '\n' | sed -n 's/.*"id":"\([^"]*\)".*/\1/p' || true)"
  pulled="$(curl -sf --max-time 5 http://localhost:11434/api/tags 2>/dev/null \
    | tr ',' '\n' | sed -n 's/.*"name":"\([^"]*\)".*/\1/p' || true)"
  [ -n "$served" ] || return 0

  # Any served name that is not pulled is unusable UNLESS it is a remote model.
  # Remote models never appear in the Ollama list, and local names always carry
  # a tag, so a served name matching no pulled tag AND containing ':' is a
  # local tag that is missing; without ':' it is a remote model.
  local m
  printf '%s\n' "$served" | while IFS= read -r m; do
    [ -n "$m" ] || continue
    if printf '%s\n' "$pulled" | grep -qxF "$m"; then
      printf '%s\tlocal\n' "$m"
    elif printf '%s\n' "$m" | grep -q ':'; then
      : # local-style tag, not pulled -> unusable, skip
    else
      printf '%s\tremote\n' "$m"
    fi
  done
}

# Is this exact model usable right now?
model_is_available() {
  available_models | cut -f1 | grep -qxF "$1"
}

# Protocol a model speaks, derived from its LiteLLM provider entry. Anything
# on Ollama or DeepSeek speaks OpenAI; Anthropic entries speak the Messages
# API. Workers MUST match the session's protocol — cross-protocol calls fail
# (wrong credentials, wrong API format). Defaults to "openai" when unknown,
# which is correct for every model this stack ships.
model_protocol() {
  local m="$1"
  case "$m" in
    claude*|anthropic*) printf 'anthropic' ;;
    *) printf 'openai' ;;
  esac
}

# Advisory note shown next to a model. Purely informational: it never filters
# the list, because thinking mode is not a reliable quality proxy. Measured on
# the curation eval, `qwen2.5-coder:14b` and `qwen3:8b` classified facts
# correctly while the non-thinking `ministral-3:8b` did not — so excluding
# thinking models would have removed a usable worker.
#
# `qwen3:8b` is deliberately NOT listed here even though its name says
# otherwise: config/litellm.yaml pins `think: false` on it (thinking makes the
# worker return empty content — see the check in scripts/check-ai-stack.sh), so
# it does not spend reasoning tokens and the note would be false. What remains
# matches models the stack does not configure, i.e. ones a user added, which do
# reason by default.
#
# Name-based heuristic on purpose: neither /v1/models nor Ollama's tags expose
# a reasoning capability flag, and this cannot read config/litellm.yaml.
model_notes() {
  local m="$1"
  case "$m" in
    *qwq*|*deepseek-r1*|*reasoner*) printf 'thinking: more tokens per call' ;;
    *) printf '' ;;
  esac
}

# Show + set the model selection for THIS project.
#
# Usage:
#   ai-stack models                       # show current selection + what's available
#   ai-stack models <session> [worker]    # set them
#   ai-stack models --curator on|off      # toggle curation
#   ai-stack models --reset               # back to the defaults
#
# Selection is per-project, stored in .lore.json (Lore reads model/workerModel
# from there), so switching needs no gateway restart and does not affect other
# projects. LORE_WORKER_MODEL stays the global env fallback.
# Will prompt_available_model show the interactive arrow-key menu?
#
# The menu renders the same model table itself (scripts/select-model), so the
# caller must NOT also print it — that is how the list appeared twice per run.
# Kept as one predicate because the two decisions have to agree: a mismatch
# either duplicates the list or hides it entirely.
menu_supported() {
  [ -t 0 ] && [ -t 1 ] && command -v bash >/dev/null 2>&1
}

models() {
  local target="$PWD"
  local cfg="$target/.lore.json"

  # `--yes` skips the remote-worker confirmation, for scripted use.
  local yes=""
  if [ "${1:-}" = "--yes" ] || [ "${1:-}" = "-y" ]; then
    yes="1"
    shift
  fi

  case "${1:-}" in
    --reset)
      write_model_choice "$target" "$DEFAULT_MODEL" "$DEFAULT_MODEL"
      return 0
      ;;
    --curator)
      set_curator "$target" "${2:-}"
      return 0
      ;;
    --help|-h)
      show_models_help
      return 0
      ;;
  esac

  # No arguments: show the current state, then offer to change it.
  #
  # With no usable selection, persist the defaults FIRST so the state shown below
  # is literally what is on disk. Without this the display fell back to a
  # hardcoded name that was never written, so "Current selection" could name a
  # model .lore.json did not contain — and a later plain `models` run showed the
  # fallback again, as if nothing had been saved.
  if [ -z "${1:-}" ] && [ ! -f "$cfg" ]; then
    local d_s d_w
    if model_is_available "$DEFAULT_MODEL" && model_is_local "$DEFAULT_MODEL"; then
      d_s="$DEFAULT_MODEL"; d_w="$DEFAULT_MODEL"
    else
      # Prefer any local model; DEFAULT_MODEL is only the shipped favourite.
      d_w="$(available_models | awk -F'\t' '$2=="local" {print $1; exit}')"
      d_s="$d_w"
    fi
    if [ -n "$d_w" ]; then
      write_model_choice "$target" "$d_s" "$d_w" >/dev/null
    fi
  fi

  if [ -z "${1:-}" ]; then
    show_model_state "$cfg"
    if [ ! -t 0 ]; then
      echo "  To change them:"
      echo "    ai-stack models <session-model> [worker-model]"
      echo "    ai-stack models --curator on|off"
      echo "    ai-stack models --reset"
      return 0
    fi
    echo ""
    printf "  Change them now? [y/N]: "
    read -r go
    case "$go" in [Yy]*) ;; *) return 0 ;; esac
  fi

  local choices
  choices="$(available_models)"
  if [ -z "$choices" ]; then
    echo ""
    echo "  No models available — is the gateway running? ('ai-stack start')"
    return 1
  fi
  echo ""
  # The list is only printed when the menu will NOT render it. On a terminal the
  # menu shows the same names/kinds plus a selection cursor, so printing both
  # made every run show the table twice.
  if ! menu_supported; then
    echo "  Available models (served by the gateway AND usable now):"
    local n b note
    printf '%s\n' "$choices" | while IFS="$(printf '\t')" read -r n b; do
      [ -n "$n" ] || continue
      note="$(model_notes "$n")"
      printf '    %-24s %-7s %s\n' "$n" "$b" "$note"
    done
    echo ""
    echo "  'thinking' is a hint, not a restriction: for models you add yourself it"
    echo "  costs extra tokens per call. Thinking models need think: false in"
    echo "  config/litellm.yaml or the worker can return empty content and"
    echo "  distillation silently stops. The default $DEFAULT_MODEL does not think."
    echo ""
  fi

  # Non-interactive: `ai-stack models <session> <worker>` sets directly, but
  # only after validating both against the available list. Writing a name that
  # is not served turns into "Invalid model name" at request time, which reads
  # as a broken stack rather than a typo.
  if [ -n "${1:-}" ]; then
    local want_s="$1" want_w="${2:-}"
    if ! model_is_available "$want_s"; then
      echo "  '$want_s' is not available. Pick one of:"
      avail_names | sed 's/^/    /'
      return 1
    fi
    if [ -n "$want_w" ] && ! model_is_available "$want_w"; then
      echo "  '$want_w' is not available. Pick one of:"
      avail_names | sed 's/^/    /'
      return 1
    fi
    check_same_protocol "$want_s" "${want_w:-$want_s}" || return 1
    confirm_remote_worker "$want_w" "$yes" || return 1
    write_model_choice "$target" "$want_s" "$want_w"
    echo ""
    show_model_state "$cfg"
    return 0
  fi

  if [ ! -t 0 ]; then
    echo "  To set models non-interactively:"
    echo "    ai-stack models <session-model> [worker-model]"
    return 0
  fi

  local cur_s cur_w
  cur_s="$(read_model_field "$cfg" model)"
  cur_w="$(read_model_field "$cfg" workerModel)"
  # Defaults must be offerable AND safe. The worker default must never be a
  # remote model: pressing Enter on a remote worker would silently start
  # metering, which is the whole thing the confirmation step exists to prevent.
  # Prefer the current value, then the shipped local default, then any LOCAL
  # model, and only fall back to whatever exists if there is no local at all.
  [ -n "$cur_s" ] || cur_s="$(avail_names | head -1)"
  if [ -z "$cur_w" ] || ! model_is_local "$cur_w"; then
    if model_is_available "$DEFAULT_MODEL" && model_is_local "$DEFAULT_MODEL"; then
      cur_w="$DEFAULT_MODEL"
    else
      cur_w="$(available_models | awk -F'\t' '$2=="local" {print $1; exit}')"
      [ -n "$cur_w" ] || cur_w="$cur_s"
    fi
  fi

  local session worker
  prompt_available_model "  Session model" "$cur_s" "any" && session="$REPLY" || return 1
  echo "  Worker runs on every session (distillation/curation). Keep it LOCAL and"
  echo "  free: $DEFAULT_MODEL is the default local model (verify with scripts/eval-worker.sh)."
  prompt_available_model "  Worker model " "$cur_w" "local" && worker="$REPLY" || return 1

  check_same_protocol "$session" "$worker" || return 1
  confirm_remote_worker "$worker" "" || return 1
  write_model_choice "$target" "$session" "$worker"
  echo ""
  show_model_state "$cfg"
}

# Is this model local (Ollama on this machine) or remote (a cloud provider)?
model_is_local() {
  available_models | awk -F'\t' -v m="$1" '$1 == m && $2 == "local" { found=1 } END { exit !found }'
}

# Warn hard when a REMOTE model is chosen as the worker.
#
# The worker runs on every session (distillation, curation, query expansion)
# whether or not you chat, so a remote worker bills continuously — it is the
# single easiest way to turn a free local stack into a metered one by accident.
# $2 non-empty means --yes was passed (scripted), which proceeds.
confirm_remote_worker() {
  local w="$1" skip="$2"
  [ -n "$w" ] || return 0
  model_is_local "$w" && return 0

  echo ""
  echo "  ⚠ '$w' is a REMOTE model and you have chosen it as the WORKER."
  echo ""
  echo "    The worker runs on EVERY session — distillation, curation and query"
  echo "    expansion — whether or not you actually chat. A remote worker bills"
  echo "    continuously, so this turns a free local stack into a metered one."
  echo ""
  echo "    Remote is the right choice when your local model cannot curate well:"
  echo "    Lore's floor is 32B+ for reliable curation, and a cheap cloud model"
  echo "    (Haiku-class) is often better than a small local one."
  echo "    Otherwise pick a local worker — see 'ai-stack models' for the list."
  echo ""

  [ -n "$skip" ] && return 0
  if [ ! -t 0 ]; then
    echo "  Refusing in a non-interactive shell (a remote worker should be a"
    echo "  deliberate choice). To accept it, put --yes first:"
    echo "    ai-stack models --yes <session-model> $w"
    return 1
  fi
  printf "  Use a remote worker anyway? [y/N]: "
  local go
  read -r go
  case "$go" in
    [Yy]*) return 0 ;;
    *) echo "  Cancelled — nothing changed."; return 1 ;;
  esac
}

# Just the names, one per line.
avail_names() {
  available_models | cut -f1
}

# Prompt until the answer is an available model. Empty keeps the default.
#
# On a terminal with arrow-key support this is a menu: up/down to move, Enter to
# choose, q to cancel. `local_only` = "local" restricts the menu to local models
# (used for the worker, where a remote pick meters every session).
#
# On a plain pipe or a terminal without the needed escape handling, falls back
# to typed input — the previous behaviour — so scripted use still works.
# Sets REPLY. Returns 1 on cancel or too many invalid attempts.
prompt_available_model() {
  local label="$1" default="$2" filter="${3:-any}"

  local options
  options="$(available_models | while IFS="$(printf '\t')" read -r n b; do
    [ -n "$n" ] || continue
    if [ "$filter" = "local" ] && [ "$b" != "local" ]; then continue; fi
    printf '%s\t%s\n' "$n" "$b"
  done)"

  # A local-only prompt with no local models means Ollama is unreachable or
  # nothing is pulled. Refuse rather than quietly falling through to the remote
  # entries, which would hand the user a metered worker at the moment the
  # protection matters most.
  if [ "$filter" = "local" ] && [ -z "$options" ]; then
    echo ""
    echo "  No LOCAL models are available, so no worker can be chosen."
    echo "  The worker runs on every session, so it is deliberately not defaulted"
    echo "  to a remote model."
    echo ""
    echo "  Fix one of:"
    echo "    - start Ollama:      ollama serve"
    echo "    - pull a model:      ollama pull $DEFAULT_MODEL"
    echo "    - allow a remote worker on purpose: ai-stack models --yes <session> <remote>"
    return 1
  fi

  # Menu only when we can read single keys; see menu_supported for why the
  # caller's list-printing decision keys off the same predicate.
  if menu_supported; then
    select_model_menu "$label" "$default" "$options" && return 0
  fi

  # Fallback: typed entry.
  local answer tries=0
  while [ "$tries" -lt 5 ]; do
    printf "%s [%s]: " "$label" "$default"
    read -r answer
    answer="${answer:-$default}"
    if model_is_available "$answer"; then
      if [ "$filter" = "local" ] && ! model_is_local "$answer"; then
        echo "    '$answer' is remote; the worker must be local here."
        tries=$((tries + 1))
        continue
      fi
      REPLY="$answer"
      return 0
    fi
    echo "    '$answer' is not available. Choose from the list above (or add it"
    echo "    to config/litellm.yaml and run 'ai-stack restart')."
    tries=$((tries + 1))
  done
  echo "  Too many invalid attempts — nothing changed."
  return 1
}

# Arrow-key menu. Runs bash (scripts/select-model) because reading a single
# keypress needs `read -rsn1`, and this script is POSIX sh.
# Sets REPLY. Returns 1 if cancelled.
#
# The model list is piped on STDIN rather than passed as argv: names contain
# colons and the kind is tab-separated, and unquoted word-splitting on a tab
# would split each pair into two argv entries and pair them wrong.
select_model_menu() {
  local label="$1" default="$2" options="$3"
  local pick

  # List on fd 3; stdin stays free for the terminal's keypresses.
  pick="$(bash "$DIR/scripts/select-model" "$label" "$default" 3<<EOF
$options
EOF
)" || {
    echo "  Cancelled — nothing changed."
    return 1
  }
  [ -n "$pick" ] || { echo "  Cancelled — nothing changed."; return 1; }
  REPLY="$pick"
  return 0
}

# Refuse a session/worker pair that speaks different protocols. Lore's docs:
# "cross-provider calls always fail (wrong credentials, wrong API format)".
# Better to block it here than fail asynchronously in a background worker.
check_same_protocol() {
  local s p_s w p_w
  s="$1"; w="$2"
  p_s="$(model_protocol "$s")"
  p_w="$(model_protocol "$w")"
  if [ "$p_s" != "$p_w" ]; then
    echo ""
    echo "  Refusing: session ($s -> $p_s) and worker ($w -> $p_w) use different"
    echo "  APIs. Lore's workers must match the session's protocol — a mixed pair"
    echo "  fails at runtime with wrong credentials / wrong API format."
    echo "  Pick two models on the same API (both OpenAI-compatible here)."
    return 1
  fi
  return 0
}

show_models_help() {
  cat <<'EOF'
  ai-stack models — choose the session and worker models for this project

    ai-stack models                        show current selection
    ai-stack models <session> [worker]     set them (e.g. qwen2.5-coder:14b qwen3:8b)
    ai-stack models --curator on           opt in to curation (.lore.md export)
    ai-stack models --curator off          opt out (the default)
    ai-stack models --reset                restore the defaults
    ai-stack models --yes <session> [w]    skip the remote-worker confirmation

  Stored in .lore.json at your project root, so it is per-project and needs no
  gateway restart. Re-run anytime; the environment default is unaffected.

  Models are labelled local (Ollama on this machine, free) or remote (a cloud
  provider that bills per token). Choosing a REMOTE WORKER asks for
  confirmation: the worker runs every session, so it meters continuously.

  A model name must exist in config/litellm.yaml. To add a new one, append a
  model_list entry there and run `ai-stack restart` once.
EOF
}

# Print the effective selection, flagging anything that is not serving.
# Is this name declared in config/litellm.yaml, regardless of whether it is
# currently served? Distinguishes "you picked a name the config doesn't define"
# (edit the config) from "the config defines it but the gateway hasn't picked it
# up yet" (restart) from "the config never heard of it" (stale selection after a
# rename — point at `models` instead of sending the user to edit the config).
model_in_config() {
  local name="$1"
  [ -n "$name" ] || return 1
  [ -f "$DIR/config/litellm.yaml" ] || return 1
  grep -qE "^[[:space:]]*-[[:space:]]*model_name:[[:space:]]*['\"]?${name}['\"]?[[:space:]]*$" \
    "$DIR/config/litellm.yaml"
}

# Explain why a selected model can't be used, and what to do about it.
# The right advice depends on the cause, and the causes look identical in the
# logs — a wrong hint here sends the user to edit a file that is already correct.
why_unavailable() {
  local m="$1"
  if model_in_config "$m"; then
    echo "    ! '$m' is defined in config/litellm.yaml but the gateway is not"
    echo "      serving it — restart to pick up the config:"
    echo "        ai-stack restart"
  else
    echo "    ! '$m' is not in config/litellm.yaml (not served, or a local model"
    echo "      that is not pulled). If it was renamed, re-select with:"
    echo "        ai-stack models"
    echo "      To add a new model instead, append it to config/litellm.yaml and"
    echo "      run: ai-stack restart"
    echo "      Local models also need: ollama pull $m"
  fi
}

show_model_state() {
  local cfg="$1"
  local s w c
  s="$(read_model_field "$cfg" model)"
  w="$(read_model_field "$cfg" workerModel)"
  c="$(read_curator "$cfg")"
  echo "  Current selection ($cfg):"
  local note
  note="$(model_notes "$s")"
  echo "    session: ${s:-$DEFAULT_MODEL (env default)}${note:+   ($note)}"
  note="$(model_notes "$w")"
  echo "    worker:  ${w:-$s (follows session)}${note:+   ($note)}"
  # Keep the cost of a remote worker visible after the fact: it bills on every
  # session, and nothing else in the output distinguishes it from a free one.
  if [ -n "$w" ] && ! model_is_local "$w"; then
    echo "    ! worker '$w' is REMOTE — it bills on every session, whether or not"
    echo "      you chat. For free local work: ai-stack models $s <local-model>"
  fi
  case "$c" in
    true)  echo "    curator: on   — writes .lore.md (needs a capable model)" ;;
    false) echo "    curator: off  — opt in with: ai-stack models --curator on" ;;
    *)     echo "    curator: off  — opt in with: ai-stack models --curator on" ;;
  esac

  # Warn when a chosen model is not usable right now: the failure otherwise
  # only appears at request time as a confusing "Invalid model name".
  local m
  for m in "$s" "$w"; do
    [ -n "$m" ] || continue
    if ! model_is_available "$m"; then
      why_unavailable "$m"
    fi
  done
}

# Read modelID from a .lore.json path (model or workerModel); empty if unset.
read_model_field() {
  local cfg="$1" key="$2"
  [ -f "$cfg" ] || return 0
  node -e '
    const fs = require("fs");
    try {
      const c = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      process.stdout.write((c[process.argv[2]] || {}).modelID || "");
    } catch {}
  ' "$cfg" "$key" 2>/dev/null || true
}

read_curator() {
  local cfg="$1"
  [ -f "$cfg" ] || return 0
  node -e '
    const fs = require("fs");
    try {
      const c = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      if (c.curator && typeof c.curator.enabled === "boolean") {
        process.stdout.write(String(c.curator.enabled));
      }
    } catch {}
  ' "$cfg" 2>/dev/null || true
}

# Toggle curation (the .lore.md export). Off by default; opt-in is explicit.
set_curator() {
  local target="$1" want="${2:-}"
  local cfg="$target/.lore.json"
  case "$want" in
    on|true|enable|enabled)
      node -e '
        const fs = require("fs");
        const [p] = process.argv.slice(1);
        let c = {}; try { c = JSON.parse(fs.readFileSync(p, "utf8")); } catch {}
        c.curator = { enabled: true };
        fs.writeFileSync(p, JSON.stringify(c, null, 2) + "\n");
      ' "$cfg" || { echo "  failed to write $cfg"; return 1; }
      echo "  Curation ON — Lore will write .lore.md entries automatically."
      echo "  .lore.md is committed and PR-reviewed, so check what it records."
      echo "  Lore's floor is 32B+ for reliable curation; on an 8B worker expect"
      echo "  misclassified entries. Verify with: sh scripts/eval-worker.sh"
      ;;
    off|false|disable|disabled)
      node -e '
        const fs = require("fs");
        const [p] = process.argv.slice(1);
        let c = {}; try { c = JSON.parse(fs.readFileSync(p, "utf8")); } catch {}
        c.curator = { enabled: false };
        fs.writeFileSync(p, JSON.stringify(c, null, 2) + "\n");
      ' "$cfg" || { echo "  failed to write $cfg"; return 1; }
      echo "  Curation OFF — distillation, recall, context management and lat.md"
      echo "  indexing all keep working; .lore.md stops being written."
      ;;
    *)
      echo "  Usage: ai-stack models --curator on|off"
      return 1
      ;;
  esac
}

# Write the shared model config the container reads at /app/.lore.json.
#
# This is the FALLBACK channel, not the primary one. The worker resolver checks
# LORE_WORKER_MODEL first and returns before the config is consulted (see
# write_shared_worker below for the disassembly); the config matters for the
# SESSION model, which has no environment variable of its own and otherwise takes
# a hardcoded `anthropic/claude-sonnet-4-6` default this stack cannot serve:
#
#   Xe().model ?? { providerID: "anthropic", modelID: "claude-sonnet-4-6" }
#
# docker-compose.yml bind-mounts this file read-only at /app/.lore.json. One
# container mounts one directory at /app, so a per-project file can only describe
# the mounted project; a single mounted file is what spans every project.
#
# Unlike ${VAR} in .env (baked by Compose at container creation), an edit here is
# picked up on the next request — no recreate.
#
# Mirrors the shape the gateway parses: model/workerModel as {providerID, modelID},
# both "openai" because every model here is reached through LiteLLM over the
# OpenAI protocol.
write_shared_config() {
  local session="$1" worker="$2"
  local f="$DIR/config/lore.json"
  [ -n "$session" ] || return 0

  node -e '
    const fs = require("fs");
    const [path, session, worker] = process.argv.slice(1);
    let cfg = {};
    try { cfg = JSON.parse(fs.readFileSync(path, "utf8")); } catch {}
    cfg.model = { providerID: "openai", modelID: session };
    if (worker) cfg.workerModel = { providerID: "openai", modelID: worker };
    if (!cfg.curator) cfg.curator = { enabled: false };
    fs.writeFileSync(path, JSON.stringify(cfg, null, 2) + "\n");
  ' "$f" "$session" "$worker" || { echo "  failed to write $f"; return 1; }

  echo "  Wrote $f (shared: applies to every project, read at /app/.lore.json)"
}

# Persist the chosen worker model to the STACK .env as LORE_WORKER_MODEL, so it
# applies to every project on this machine rather than only the one whose
# .lore.json Lore happens to be mounted to.
#
# Why this and not .lore.json: read from the pinned gateway bundle, the worker
# resolver checks the ENV FIRST and returns immediately:
#
#   function $be(e) {                      // "openai/qwen2.5-coder:14b" -> {providerID, modelID}
#     if (!e) return;
#     let t = e.indexOf("/");
#     return t > 0 ? { providerID: e.slice(0,t), modelID: e.slice(t+1) }
#                  : { providerID: "anthropic", modelID: e };   // NO SLASH -> anthropic!
#   }
#   function ea(e) {
#     let t = $be(process.env.LORE_WORKER_MODEL);
#     if (t) return t;                     // env wins, config never read
#     let r = Xe(), ...                    // config (.lore.json) is the fallback
#   }
#
# Rung 2 needs the project directory to be the one Lore was mounted with, and one
# container can only have one /app, so .lore.json's worker field is invisible for
# every project except the mounted one. The env var is the channel that spans
# projects, which is why this writes it.
#
# The `/` is load-bearing: a value with no slash is read as an ANTHROPIC model
# (see $be above), which against this stack's LiteLLM 400s on /v1/messages. Keep
# the `openai/` prefix on every value written here.
write_shared_worker() {
  local worker="$1" project="${2:-$PWD}"
  local env_file="$DIR/.env"
  [ -n "$worker" ] || return 0

  # Resolve the project canonically (macOS /tmp is a symlink to /private/tmp).
  # init records the mount as $PWD and compares it against docker's Source, so
  # an unresolved path here would produce a spurious "mounted to a different
  # project" warning on the next init.
  project="$(cd "$project" 2>/dev/null && pwd -P || printf '%s' "$project")"

  # Compose reads .env from the stack dir; preserve every other line untouched
  # so the user's API keys survive.
  local tmp
  tmp="$(mktemp)"
  if [ -f "$env_file" ]; then
    grep -v '^LORE_WORKER_MODEL=' "$env_file" > "$tmp" || true
  fi
  printf 'LORE_WORKER_MODEL=openai/%s\n' "$worker" >> "$tmp"
  mv "$tmp" "$env_file"

  # Print the resolved path, not $DIR: under npx, $DIR is the npm cache copy.
  # npm hardlinks it to the same inode as the repo file, so the write is correct
  # either way, but the cache path reads as a stranger's directory and makes a
  # correct write look misplaced.
  #
  # pwd -P also resolves the npx symlink, which matters below: the apply command
  # tells the user to cd here, and the npm cache path only works while the
  # symlink survives.
  local stack_dir shown
  stack_dir="$(cd "$DIR" 2>/dev/null && pwd -P || echo "$DIR")"
  shown="$stack_dir/.env"
  echo "  Wrote LORE_WORKER_MODEL=openai/$worker to $shown"
  echo "    (shared: applies to every project; takes precedence over .lore.json)"

  # The env var is read by the CONTAINER, which bakes its environment at
  # creation: a running gateway keeps the old value until it is RECREATED
  # (`restart` reuses the baked environment). So compare against what the
  # container actually has, not against the file we just wrote — a .lore.json
  # that already matched still leaves a stale container if it was never applied.
  gateway_is_up || return 0
  # No `head` here: with `set -o pipefail` its early exit can SIGPIPE docker and
  # abort the run. sed reads the whole (small) dump and prints the one match;
  # only one LORE_WORKER_MODEL line exists in a container's environment.
  local baked
  baked="$(docker inspect ai-lore --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null \
    | sed -n 's/^LORE_WORKER_MODEL=//p' || true)"
  [ "openai/$worker" != "$baked" ] || return 0

  echo "    ! the gateway is running with LORE_WORKER_MODEL=${baked:-<unset>} — apply with:"
  # AI_STACK_PROJECT_DIR must be ON the command. Without it compose falls back to
  # ${AI_STACK_PROJECT_DIR:-.}, which is the stack dir when run from here, so the
  # hint would re-mount the STACK at /app instead of the project — Lore would
  # then read no project .lore.json at all (the exact bug this file guards
  # against). The project path is what /app has to be.
  echo "        cd $stack_dir && AI_STACK_PROJECT_DIR='$project' docker compose up -d --force-recreate lore"
}

# Merge the two model choices into .lore.json without clobbering other keys.
# Uses node (already a dependency of this package's runtime) instead of jq,
# which is not installed by default on macOS.
write_model_choice() {
  local target="$1" session="$2" worker="$3"
  local cfg="$target/.lore.json"
  node -e '
    const fs = require("fs");
    const [path, session, worker] = process.argv.slice(1);
    let cfg = {};
    try { cfg = JSON.parse(fs.readFileSync(path, "utf8")); } catch {}
    // providerID/modelID: both are "openai" here because every model in this
    // stack is reached through LiteLLM over the OpenAI protocol.
    cfg.model = { providerID: "openai", modelID: session };
    if (worker) cfg.workerModel = { providerID: "openai", modelID: worker };
    // Curator off by default. Curation writes durable entries into .lore.md,
    // which is committed and PR-reviewed; an 8B local model misclassifies
    // them (measured), and lat.md already carries the architecture knowledge.
    // Only set it on first write so an explicit opt-in is never overridden.
    if (!cfg.curator) cfg.curator = { enabled: false };
    fs.writeFileSync(path, JSON.stringify(cfg, null, 2) + "\n");
  ' "$cfg" "$session" "$worker" || { echo "  failed to write $cfg"; return 1; }

  # The project's own .lore.json is SHADOWED by the shared config mounted at
  # /app/.lore.json (see docker-compose.yml), so writing only here would look
  # correct and change nothing. Mirror the choice into the shared file, which is
  # what the container actually reads for every project.
  write_shared_config "$session" "$worker" || return 1

  # The worker goes to both places on purpose: .lore.json keeps a project
  # self-describing for anyone reading it, while the env var is what actually
  # takes effect across projects (rung 1 beats rung 2).
  write_shared_worker "$worker" "$target"

  echo ""
  echo "  Wrote $cfg:"
  echo "    session: $session"
  [ -n "$worker" ] && echo "    worker:  $worker"
  echo "    curator: off (opt in with {\"curator\": {\"enabled\": true}})"
  echo ""
  echo "  Workers must use the same provider as the session, and any model name"
  echo "  must exist in config/litellm.yaml — edit that file to add more."
  echo "  Prefer a LOCAL worker model: it runs every session, so a cloud worker"
  echo "  bills on every session. See README \"Make the worker a local model\"."
}

# Start the gateway without exiting on an already-running stack.
start_stack() {
  export AI_STACK_PROJECT_DIR="${AI_STACK_PROJECT_DIR:-$PWD}"
  DATA_DIR="${AI_STACK_DATA_DIR:-$DIR/data}"
  mkdir -p "$DATA_DIR/lore" "$DATA_DIR/headroom"
  # Build only when the images don't exist yet: a rebuild is minutes, which is
  # too much to pay on every `init`. `ai-stack update` stays the explicit
  # rebuild path.
  #
  # The image prefix is the compose project name, which derives from the stack
  # directory name unless the compose file pins it — so don't hardcode it.
  # Ask compose for the images it knows about instead of guessing.
  if docker compose images -q 2>/dev/null | grep -q .; then
    echo "Starting the gateway..."
    docker compose up -d
  else
    echo "Building + starting the gateway (first run takes a few minutes)..."
    docker compose up -d --build
  fi
  wait_for_gateway
}

# `docker compose up -d` returns as soon as containers are *created*, not when
# LiteLLM is accepting requests. Without this wait, the first IDE request after
# init races the boot and fails with ECONNREFUSED/502 (Lore -> litellm:4000).
wait_for_gateway() {
  local i
  printf "  Waiting for the gateway to be ready"
  for i in $(seq 1 60); do
    if curl -sf -o /dev/null --max-time 3 http://localhost:3207/v1/models 2>/dev/null; then
      printf " — ready.\n"
      return 0
    fi
    printf "."
    sleep 2
  done
  printf "\n"
  echo "  Gateway didn't respond within 2 minutes. Check: ai-stack logs"
  return 1
}

# The one thing every new user needs and can't guess: what to put in their IDE.
#
# Reports the ACTUAL selection from .lore.json rather than a static blurb — the
# IDE talks to the SESSION model only, so the worker is shown separately as
# context (it is never typed into an editor).
print_client_config() {
  local cfg="$PWD/.lore.json"
  local s w
  s="$(read_model_field "$cfg" model)"; [ -n "$s" ] || s="$DEFAULT_MODEL"
  w="$(read_model_field "$cfg" workerModel)"

  echo ""
  echo "  Point your IDE / coding agent at:"
  echo ""
  echo "    Base URL:  http://localhost:3207/v1"
  echo "    API key:   any non-empty string (auth is off on this local stack)"
  echo "    Model:     $s"
  case "$s" in
    deepseek*) echo "               (remote — needs DEEPSEEK_API_KEY in your environment)" ;;
    *)         echo "               (local via Ollama)" ;;
  esac
  echo ""
  if [ -n "$w" ]; then
    echo "    Background worker (not typed into the IDE): $w"
    model_is_local "$w" || echo "      ! remote worker — bills on every session"
  fi
  echo "  Verify it answers:  curl -s http://localhost:3207/v1/models"
  echo "  Memory dashboard:   http://localhost:3207/ui"
  echo "  Gateway logs:       ai-stack logs"
  echo "  Change models:      ai-stack models"
  echo ""
}

# this package serves every repo:
#   cd some/project && sh /path/to/perfect-ai-stack/bin/ai-stack.sh setup-lat
#
# `lat init` is interactive in the sense that it asks which coding agents to
# wire up, but it does NOT require a TTY: with no input it still creates a
# valid lat.md/ and prints "you can re-run lat init later". So it always runs
# (stdin redirected from /dev/null) — the earlier TTY-only guard meant npx and
# scripted runs left the project without a graph, and the pre-commit hook then
# failed `lat check` on every commit. Re-run interactively afterwards to pick
# agents/hooks/MCP.
# Pass "strict" as $2 to fail the command when `lat check` fails (used by the
# explicit setup-lat command).
setup_lat() {
  local target="${1:-$PWD}"
  local strict="${2:-}"

  # 1. Install lat if missing (single global copy, shared by all projects).
  #    Under npx the global prefix may be unwritable; don't die on that — the
  #    later steps degrade gracefully when `lat` is absent.
  if ! command -v lat >/dev/null 2>&1; then
    npm install -g lat.md || echo "  (could not install lat globally — install it manually: npm i -g lat.md)"
  fi

  # 2. Scaffold lat.md/ when missing, or still just the committed placeholder
  #    intro file (1 file, no sections).
  if [ ! -d "$target/lat.md" ] || [ "$(find "$target/lat.md" -type f 2>/dev/null | wc -l | tr -d ' ')" = "1" ]; then
    if command -v lat >/dev/null 2>&1; then
      (cd "$target" && lat init "$target" < /dev/null) \
        || echo "  lat.md not initialized — run 'lat init' in $target"
    else
      echo "  lat.md not initialized in $target — run 'npm i -g lat.md && lat init'"
    fi
  fi

  # 3. Git pre-commit hook — `lat check` blocks commits with doc drift
  install_lat_hook "$target"

  # 4. .gitignore hygiene
  local gitignore="$target/.gitignore"
  if [ -f "$gitignore" ]; then
    for entry in "lat.md/.cache/" "lat.md/node_modules/"; do
      if ! grep -qF "$entry" "$gitignore"; then
        printf '%s\n' "$entry" >> "$gitignore"
        echo "  .gitignore: added $entry"
      fi
    done
  else
    printf 'lat.md/.cache/\nlat.md/node_modules/\n' > "$gitignore"
    echo "  .gitignore: created with lat entries"
  fi

  # 5. GitHub Actions workflow — enforces `lat check` in CI.
  #
  # The pre-commit hook only guards local `git commit`; it is bypassable with
  # `--no-verify` and never runs on PRs from forks. This closes that gap.
  #
  # Uses the CLI (`npm i -g lat.md`) rather than vercel-labs/lat.md@action-v1:
  # the published Action tags do not exist yet (`git/matching-refs/tags/action`
  # is empty), so a workflow referencing one fails immediately on a missing ref.
  # Upgrade path: once an action-vX.Y.Z tag is released, switch to
  # `uses: vercel-labs/lat.md@action-vX.Y.Z` and drop the Node/npm steps.
  #
  # Only written when the target is a git repo with a GitHub remote — dropping
  # .github/workflows/ into a non-GitHub project is noise. Never overwrites an
  # existing lat workflow.
  install_lat_workflow "$target"

  # 6. Verify — soft during start (docs are a quality gate, not a runtime
  #    gate), strict on explicit `ai-stack setup-lat`.
  if (cd "$target" && lat check >/dev/null 2>&1); then
    echo "  lat check: OK"
  else
    echo "  lat check: FAILED — fix the graph, then re-run"
    if [ "$strict" = "strict" ]; then
      return 1
    fi
  fi
}

case "$CMD" in
  wizard|config)
    wizard
    ;;
  init|onboard)
    init
    ;;
  start|up)
    check_deps
    # Project dir: where .lore.md exports and default session attribution land.
    # Capture $PWD before cd-ing to the stack dir (defaults to the whole stack
    # dir when run from a clone, like old behavior). Exported so docker compose
    # interpolates it into the :/app mount.
    export AI_STACK_PROJECT_DIR="${AI_STACK_PROJECT_DIR:-$PWD}"
    PROJECT_DIR="$AI_STACK_PROJECT_DIR"
    cd "$DIR"
    start_stack
    setup_lat "$PROJECT_DIR"
    echo ""
    echo "  LiteLLM -> http://localhost:4000"
    echo "  Lore    -> http://localhost:3207 (dashboard: /ui)"
    echo ""
    echo "Stack is running. Stop with: ai-stack stop"
    print_client_config
    ;;
  models|model)
    # Pass through up to three args: an optional --yes, then session/worker.
    # Shifting the flag here and dropping it would silently discard the
    # worker when called as `models --yes <session> <worker>`.
    models "${2:-}" "${3:-}" "${4:-}"
    ;;
  stop|down)
    cd "$DIR"
    docker compose down
    echo "Done"
    ;;
  restart)
    "$0" stop
    sleep 1
    "$0" start
    ;;
  logs)
    cd "$DIR" && docker compose logs -f ${2:-}
    ;;
  ps|status)
    cd "$DIR" && docker compose ps
    ;;
  update)
    cd "$DIR"
    docker compose build --pull litellm lore
    # Keep the host-side lat CLI current too; the CI workflow installs it from
    # npm without a pin, so repo users should match that rather than stay on
    # whatever old global copy they had.
    if command -v npm >/dev/null 2>&1; then
      echo "Updating lat CLI..."
      npm install -g lat.md@latest || echo "  (could not update lat globally — run: npm i -g lat.md@latest)"
    fi
    echo "Done. Run ai-stack start to use the new versions."
    ;;
  setup-lat)
    setup_lat "${2:-$PWD}" strict
    ;;
  help|*)
    echo "perfect-ai-stack — AI proxy stack"
    echo ""
    echo "New here? Run this from your project:"
    echo ""
    echo "  npx perfect-ai-stack init"
    echo ""
    echo "That starts the gateway, scaffolds lat.md, and prints your IDE config."
    echo ""
    echo "Commands:"
    echo "  init       Do everything: start gateway + scaffold this project"
    echo "  models     Show/set the session + worker models (or --curator on|off)"
    echo "  wizard     Interactive setup for API keys"
    echo "  start      Start the gateway (LiteLLM + Headroom + Lore, in Docker)"
    echo "  stop       Stop the gateway"
    echo "  restart    Restart the gateway"
    echo "  logs       Follow logs (all services; pass a name for one)"
    echo "  ps         Show status"
    echo "  update     Rebuild from latest base images"
    echo "  setup-lat  Scaffold lat.md + hook in [dir] (default: cwd)"
    echo ""
    echo "  cd some/project && npx perfect-ai-stack init"
    echo ""
    echo ""
    echo "  sh bin/ai-stack.sh wizard"
    echo "  sh bin/ai-stack.sh start"
    echo "  cd some/project && sh /path/to/ai-stack/bin/ai-stack.sh setup-lat"
    echo ""
    echo "Quick start:"
    echo "  sh bin/ai-stack.sh wizard"
    echo "  sh bin/ai-stack.sh start"
    ;;
esac
