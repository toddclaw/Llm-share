#!/usr/bin/env bash
#
# Wire a fresh container up to the shared llm-share catalog, for whichever of
# Claude Code, opencode and pi are installed.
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
#   LLM_SHARE_CATALOG_DIR   where to clone. Default ~/.local/share/llm-share/catalog
#   LLM_SHARE_DEFAULT_PLUGINS
#                           space-separated plugins to enable beyond discovery.
#
set -euo pipefail

CATALOG_URL="${LLM_SHARE_CATALOG_URL:-}"
GIT_AUTH="${LLM_SHARE_GIT_AUTH:-ssh}"
DEFAULT_PLUGINS="${LLM_SHARE_DEFAULT_PLUGINS:-}"

log() { printf '[llm-share] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

[ -n "$CATALOG_URL" ] || die "LLM_SHARE_CATALOG_URL is not set."
command -v python3 >/dev/null || die "python3 is required."
command -v git >/dev/null || die "git is required."

# --- git auth -----------------------------------------------------------------
# All three agents reach the catalog through git, so auth belongs at the git layer
# rather than being handed to any one of them.
# A local path or file:// URL needs no credentials at all — common when testing a
# catalog checkout before pointing at the real host.
case "$CATALOG_URL" in
  /*|./*|file://*) GIT_AUTH="none" ;;
esac

case "$GIT_AUTH" in
  none)
    log "local catalog source; skipping git auth setup"
    ;;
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
    # Claude Code's background marketplace refresh disables git credential helpers,
    # so a helper alone silently stops working. The rewrite survives that.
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

# --- catalog ------------------------------------------------------------------
# Clone with plain git first. The llm-share CLI lives inside the catalog, so it
# cannot be what fetches it, and the image does not need a copy of the repo.
CATALOG_DIR="${LLM_SHARE_CATALOG_DIR:-$HOME/.local/share/llm-share/catalog}"
export LLM_SHARE_CATALOG_URL LLM_SHARE_CATALOG_DIR="$CATALOG_DIR"

if [ -d "$CATALOG_DIR/.git" ]; then
  git -C "$CATALOG_DIR" pull --ff-only --quiet \
    && log "catalog refreshed" \
    || log "WARNING: refresh failed; continuing with the existing checkout."
else
  mkdir -p "$(dirname "$CATALOG_DIR")"
  git clone --quiet "$CATALOG_URL" "$CATALOG_DIR" \
    && log "catalog cloned to $CATALOG_DIR" \
    || die "clone failed. Check git auth and the egress policy."
fi

# --- the llm-share command ----------------------------------------------------
# Installed system-wide rather than only as a Claude Code plugin binary: opencode
# and pi have no equivalent of plugin bin/, and the discovery skill has to invoke
# the same command under all three.
CLI="$CATALOG_DIR/plugins/llm-share/bin/llm-share"
[ -f "$CLI" ] || die "catalog is missing plugins/llm-share/bin/llm-share"
if ! install -m 0755 "$CLI" /usr/local/bin/llm-share 2>/dev/null; then
  mkdir -p "$HOME/.local/bin" && install -m 0755 "$CLI" "$HOME/.local/bin/llm-share"
  export PATH="$HOME/.local/bin:$PATH"
  log "installed to ~/.local/bin (no write access to /usr/local/bin)"
fi

# --- reconcile ----------------------------------------------------------------
# Projects the enabled set onto every agent found on PATH.
llm-share sync || log "WARNING: sync failed."
if [ -n "$DEFAULT_PLUGINS" ]; then
  # shellcheck disable=SC2086
  llm-share install $DEFAULT_PLUGINS || log "WARNING: could not enable: $DEFAULT_PLUGINS"
fi
llm-share doctor || true

log "ready. Ask your agent for a capability and it will search the catalog."
