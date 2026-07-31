#!/usr/bin/env bash
#
# Wire a fresh container up to the shared llm-share catalog.
#
# Idempotent: safe to run on every container start. Reads configuration from the
# environment only — nothing here parses a config file, and no secret is written
# to disk unless LLM_SHARE_GIT_AUTH=token forces it (see below).
#
#   LLM_SHARE_CATALOG_URL   required. git URL of the catalog repo.
#                           ssh://git@gitlab.example.com/llm-share/catalog.git
#                           or https://gitlab.example.com/llm-share/catalog.git
#   LLM_SHARE_GIT_AUTH      ssh (default) | token
#   GITLAB_TOKEN            required when LLM_SHARE_GIT_AUTH=token
#   LLM_SHARE_DEFAULT_PLUGINS
#                           space-separated plugins to pre-enable.
#                           Default: llm-share (the discovery plugin).
#
set -euo pipefail

CATALOG_URL="${LLM_SHARE_CATALOG_URL:-}"
GIT_AUTH="${LLM_SHARE_GIT_AUTH:-ssh}"
MARKETPLACE_NAME="${LLM_SHARE_MARKETPLACE:-llm-share}"
DEFAULT_PLUGINS="${LLM_SHARE_DEFAULT_PLUGINS:-llm-share}"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SETTINGS="$CLAUDE_DIR/settings.json"

log() { printf '[llm-share] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

[ -n "$CATALOG_URL" ] || die "LLM_SHARE_CATALOG_URL is not set."
command -v python3 >/dev/null || die "python3 is required."

# --- git auth -----------------------------------------------------------------
# Claude Code shells out to git for marketplace refreshes, so auth has to work at
# the git layer rather than being handed to Claude Code directly.
case "$GIT_AUTH" in
  ssh)
    host="$(printf '%s' "$CATALOG_URL" | sed -E 's#^[a-z+]+://##; s#^[^@]*@##; s#[:/].*$##')"
    [ -n "$host" ] || die "could not parse a host out of LLM_SHARE_CATALOG_URL."
    # Claude Code suppresses interactive SSH prompts, so an unknown host key is a
    # hard failure rather than a prompt. Pin it up front.
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    if ! ssh-keygen -F "$host" >/dev/null 2>&1; then
      log "adding $host to known_hosts"
      ssh-keyscan -H "$host" >>"$HOME/.ssh/known_hosts" 2>/dev/null \
        || die "ssh-keyscan failed for $host. Bake known_hosts into the image instead."
      chmod 600 "$HOME/.ssh/known_hosts"
    fi
    ssh-add -l >/dev/null 2>&1 \
      || log "WARNING: no ssh-agent identity. Forward an agent into the container (podman run --volume \$SSH_AUTH_SOCK...) or catalog refresh will fail."
    ;;
  token)
    [ -n "${GITLAB_TOKEN:-}" ] || die "LLM_SHARE_GIT_AUTH=token but GITLAB_TOKEN is unset."
    case "$CATALOG_URL" in
      https://*) ;;
      *) die "token auth needs an https:// catalog URL, got: $CATALOG_URL" ;;
    esac
    base="$(printf '%s' "$CATALOG_URL" | sed -E 's#(https://[^/]+).*#\1#')"
    # Claude Code's background marketplace refresh disables credential helpers, so
    # a helper alone is not enough — the rewrite is what keeps auto-update working.
    # Tradeoff: this puts the token in ~/.gitconfig in cleartext. Use a read-only
    # deploy token, and prefer LLM_SHARE_GIT_AUTH=ssh where SSH egress is allowed.
    git config --global \
      "url.https://oauth2:${GITLAB_TOKEN}@${base#https://}.insteadOf" "$base"
    chmod 600 "$HOME/.gitconfig" 2>/dev/null || true
    log "configured token rewrite for $base (token is in ~/.gitconfig)"
    ;;
  *)
    die "LLM_SHARE_GIT_AUTH must be 'ssh' or 'token', got: $GIT_AUTH"
    ;;
esac

# --- settings -----------------------------------------------------------------
# Declaring the marketplace and enabled plugins in settings.json means a fresh
# container is already wired up: no /plugin marketplace add, no first-run ritual.
mkdir -p "$CLAUDE_DIR"
[ -f "$SETTINGS" ] || echo '{}' >"$SETTINGS"

CATALOG_URL="$CATALOG_URL" \
MARKETPLACE_NAME="$MARKETPLACE_NAME" \
DEFAULT_PLUGINS="$DEFAULT_PLUGINS" \
python3 - "$SETTINGS" <<'PY'
import json, os, sys

path = sys.argv[1]
url = os.environ["CATALOG_URL"]
name = os.environ["MARKETPLACE_NAME"]
plugins = os.environ["DEFAULT_PLUGINS"].split()

try:
    with open(path) as fh:
        settings = json.load(fh)
except (json.JSONDecodeError, OSError):
    settings = {}
if not isinstance(settings, dict):
    settings = {}

# Both keys are objects keyed by name, not arrays. This is the shape the CLI
# itself writes; verify with `claude plugin marketplace add` before changing it.
markets = settings.get("extraKnownMarketplaces")
if not isinstance(markets, dict):
    markets = {}
markets[name] = {"source": {"source": "url", "url": url}}
settings["extraKnownMarketplaces"] = markets

enabled = settings.get("enabledPlugins")
if not isinstance(enabled, dict):
    enabled = {}
for p in plugins:
    enabled[f"{p}@{name}"] = True
settings["enabledPlugins"] = enabled

with open(path, "w") as fh:
    json.dump(settings, fh, indent=2)
    fh.write("\n")
print(f"[llm-share] {path}: marketplace={name} enabled={','.join(plugins)}", file=sys.stderr)
PY

# --- prime the cache ----------------------------------------------------------
# The settings block above is enough on its own: a Claude Code *session* materialises
# any marketplace declared in extraKnownMarketplaces at startup. But the `claude
# plugin ...` subcommands do not — they only see marketplaces that have actually been
# fetched, and report "No marketplaces configured" until then. Priming here means the
# discovery skill's `claude plugin marketplace update` works on the very first turn,
# and that auth failures surface at container start rather than mid-conversation.
if claude plugin marketplace add "$CATALOG_URL" --scope user >/dev/null 2>&1; then
  log "catalog added"
else
  claude plugin marketplace update "$MARKETPLACE_NAME" >/dev/null 2>&1 \
    && log "catalog refreshed" \
    || log "WARNING: could not reach the catalog. Check git auth and egress policy."
fi

log "ready. Ask Claude for a capability and it will search the catalog."
