# llm-share

Shared LLM learnings, skills and workflows for the team — one catalog that
[Claude Code](https://claude.com/claude-code), [opencode](https://opencode.ai) and
[pi](https://pi.dev) all install from.

The point is that a new engineer never learns a plugin name, a repo URL, or which agent
they happen to be running. They ask:

> "I heard Jon is doing some cool ghidra workflows with our llm models, can you help me set it up?"

and the agent searches this catalog, finds Jon's plugin, and installs it.

See [docs/DESIGN.md](docs/DESIGN.md) for why it is built this way.

## For users

Nothing to do. The container image is already pointed at the catalog and every agent it
found is wired up — just ask for what you need.

To browse instead of asking:

```bash
llm-share search ghidra      # by tool, topic, or teammate's name
llm-share list               # whole catalog; * marks what is enabled
llm-share install <plugin>
llm-share doctor             # what each installed agent currently sees
```

`llm-share install` reconciles **all three agents at once**. Claude Code picks changes up
with `/reload-plugins`; opencode and pi read config only at startup, so they need a real
restart.

## For platform / container owners

`bootstrap/llm-share-bootstrap.sh` clones the catalog, installs the `llm-share` command,
and wires up whichever agents are on `PATH`. It is idempotent — run it from the entrypoint
on every start. `bootstrap/Containerfile.example` shows the podman integration.

Configuration is environment-only:

| Variable | Required | Notes |
|---|---|---|
| `LLM_SHARE_CATALOG_URL` | yes | git URL of this repo |
| `LLM_SHARE_GIT_AUTH` | no | `ssh` (default) or `token`; local paths skip auth |
| `GITLAB_TOKEN` | when `token` | read-only deploy token |
| `LLM_SHARE_CATALOG_DIR` | no | clone location, default `~/.local/share/llm-share/catalog` |
| `LLM_SHARE_DEFAULT_PLUGINS` | no | plugins to enable beyond discovery |
| `ANTHROPIC_API_KEY` | yes | from `podman secret`, never a file |

Secrets arrive from `podman secret` or a forwarded SSH agent. Nothing in this repo holds
one, and the bootstrap never writes one to disk except the documented
`LLM_SHARE_GIT_AUTH=token` fallback.

### How each agent is wired

One clone, three native projections — no agent is emulating another:

| Agent | Mechanism | Written to |
|---|---|---|
| Claude Code | marketplace + `enabledPlugins` | `~/.claude/settings.json` |
| opencode | `skills.paths` | `~/.config/opencode/opencode.json` |
| pi | symlinks per skill | `~/.pi/agent/skills/` |

`llm-share` only ever touches entries it owns — your own opencode keys, hand-added skill
paths, and non-catalog skill directories are left alone.

### Troubleshooting

**`claude plugin marketplace list` says "No marketplaces configured" but settings.json
declares one.** Expected. A marketplace in `extraKnownMarketplaces` is materialised when a
Claude Code *session* starts; the `claude plugin` subcommands only see marketplaces that
have been fetched. `llm-share sync` fetches explicitly, which is why it works either way.

**opencode refuses to start: `ConfigInvalidError`.** opencode rejects unknown top-level
keys. If you hand-edited `opencode.json`, start it with
`OPENCODE_DISABLE_PROJECT_CONFIG=1` to get in and fix it.

**Skills not showing up after install.** opencode and pi load config once at startup.
Restart them. Check what opencode actually sees with `opencode debug skill`.

**`Source path does not exist: <repo>/<plugin>`.** A catalog entry's `source` is resolving
against the repo root. Write the full relative path (`./plugins/my-workflow`);
`metadata.pluginRoot` is not applied to sources already starting with `./`.

**Catalog refresh fails after working for a while.** Token auth only — Claude Code's
background refresh disables git credential helpers. That is why the bootstrap uses a URL
rewrite rather than a helper. SSH is unaffected.

## For authors

Adding your workflow is one merge request, and it lands in all three agents. See
[docs/AUTHORING.md](docs/AUTHORING.md).

## Layout

```
.claude-plugin/marketplace.json   the catalog — the only thing users configure
package.json                      the same content, consumable by pi
plugins/
  llm-share/                      discovery + the llm-share CLI (bin/)
  ghidra-workflows/               worked example — replace with the real one
bootstrap/                        container wiring
docs/                             design rationale and authoring guide
```

## Status

Reference implementation, verified end to end against Claude Code 2.1.220 and opencode
1.18.10: manifests validate, the bootstrap wires all three agents from a clean container,
`opencode debug skill` confirms catalog skills load, and `claude plugin list` confirms both
plugins install and enable. `gitlab.example.com` and the `ghidra-workflows` plugin are
placeholders — point them at your real host and your real workflows.
