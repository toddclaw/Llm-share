# llm-share

Shared LLM learnings, skills and workflows for the team — one catalog that Claude Code and
[pi](https://pi.dev) both install from.

The point is that a new engineer never learns a plugin name or a repo URL. They ask:

> "I heard Jon is doing some cool ghidra workflows with our llm models, can you help me set it up?"

and the agent searches this catalog, finds Jon's plugin, and installs it.

See [docs/DESIGN.md](docs/DESIGN.md) for why it is built this way.

## For users

Nothing to do. The container image is already pointed at the catalog and ships the
`llm-share` discovery plugin — just ask for what you need.

To browse instead of asking:

```bash
claude plugin marketplace update llm-share   # refresh
/llm-share:find-team-skills                  # or ask in plain language
```

Setting up a machine by hand (outside the standard image):

```bash
claude plugin marketplace add ssh://git@gitlab.example.com/llm-share/catalog.git
claude plugin install llm-share@llm-share
```

For pi:

```bash
pi install git:gitlab.example.com/llm-share/catalog
```

## For platform / container owners

`bootstrap/llm-share-bootstrap.sh` wires a fresh container to the catalog: git auth,
`extraKnownMarketplaces`, `enabledPlugins`, and a primed cache. It is idempotent — run it
from the entrypoint on every start. `bootstrap/Containerfile.example` shows the podman
integration.

Configuration is environment-only:

| Variable | Required | Notes |
|---|---|---|
| `LLM_SHARE_CATALOG_URL` | yes | git URL of this repo |
| `LLM_SHARE_GIT_AUTH` | no | `ssh` (default) or `token` |
| `GITLAB_TOKEN` | when `token` | read-only deploy token |
| `LLM_SHARE_DEFAULT_PLUGINS` | no | pre-enabled plugins, default `llm-share` |
| `ANTHROPIC_API_KEY` | yes | from `podman secret`, never a file |

Secrets arrive from `podman secret` or a forwarded SSH agent. Nothing in this repo holds one,
and the bootstrap never writes one to disk except the documented `LLM_SHARE_GIT_AUTH=token`
fallback.

### Troubleshooting

**`claude plugin marketplace list` says "No marketplaces configured" but settings.json
declares one.** Expected. A marketplace declared in `extraKnownMarketplaces` is materialised
when a Claude Code *session* starts; the `claude plugin` subcommands only see marketplaces
that have been fetched. Start a session once, or let the bootstrap's priming step run.

**`Source path does not exist: <repo>/<plugin>`.** A catalog entry's `source` is being
resolved against the repo root. Write the full relative path (`./plugins/my-workflow`);
`metadata.pluginRoot` is not applied to sources that already start with `./`.

**Catalog refresh fails silently after working for a while.** Token auth only — Claude
Code's background refresh disables git credential helpers, so a helper-based setup stops
working when the cached clone needs re-auth. That is why the bootstrap uses a URL rewrite
rather than a credential helper. SSH is unaffected.

## For authors

Adding your workflow to the catalog is one merge request. See
[docs/AUTHORING.md](docs/AUTHORING.md).

## Layout

```
.claude-plugin/marketplace.json   the catalog — the only thing users configure
package.json                      same content, consumable by pi
plugins/
  llm-share/                      discovery: turns a vague ask into an install
  ghidra-workflows/               worked example — replace with the real one
bootstrap/                        container wiring
docs/                             design rationale and authoring guide
```

## Status

Reference implementation. The manifests validate (`claude plugin validate .`) and the
discovery path works end to end, but `gitlab.example.com` and the `ghidra-workflows` plugin
are placeholders — point them at your real host and your real workflows.
