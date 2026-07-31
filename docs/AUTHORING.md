# Adding your workflow to the catalog

One merge request. Roughly fifteen minutes for a first plugin.

## 1. Create the plugin

```bash
mkdir -p plugins/my-workflow/skills/my-workflow
```

Minimum viable plugin — a manifest and one skill:

```
plugins/my-workflow/
├── .claude-plugin/plugin.json
└── skills/my-workflow/SKILL.md
```

`plugin.json`:

```json
{
  "name": "my-workflow",
  "version": "0.1.0",
  "description": "One line on what this does",
  "author": { "name": "Your Name", "email": "you@example.com" }
}
```

Everything else is optional: `scripts/`, `agents/`, `hooks/hooks.json`, `.mcp.json`, and
`bin/`. Those extras are **Claude Code only** — see [Keeping it portable](#keeping-it-portable).

## 2. Write the SKILL.md

The frontmatter `description` is the single highest-leverage thing in your plugin. It is
what the model matches against when deciding whether your skill is relevant, and a vague one
means your work never gets found.

```markdown
---
name: my-workflow
description: <what it does>. Use when <the situations that should trigger it, in the
  words a user would actually say>.
---

# My workflow

Steps, commands, and the judgement calls that are not obvious from the commands.
```

Write the description for how people *ask*, not how you'd catalogue it. "Use when asked to
analyse, decompile, or triage a binary" beats "binary analysis utilities" because it contains
the words someone will actually type.

In the body, prefer the reasoning over the recitation. Commands the model can figure out;
what it cannot figure out is which step is slow enough to only do once, which output is
misleading, and what "done" looks like. Write that down.

Use `${CLAUDE_PLUGIN_ROOT}` for paths to files you ship. Never hardcode `/home/you/...`.

## 3. Handle configuration

Anything machine-specific goes in `userConfig` in `plugin.json` — Claude Code prompts for it
on enable and you never ask a user to hand-edit JSON:

```json
"userConfig": {
  "install_dir": {
    "type": "directory",
    "title": "Tool installation directory",
    "description": "Where the tool is unpacked",
    "required": true
  },
  "api_token": {
    "type": "string",
    "title": "API token",
    "description": "Token for the service",
    "sensitive": true
  }
}
```

`sensitive: true` routes the value to the OS keychain instead of `settings.json`. Use it for
every credential, no exceptions.

Values reach your skill as `CLAUDE_PLUGIN_OPTION_<KEY>` (uppercased) and substitute as
`${user_config.KEY}` in MCP configs. They deliberately do **not** substitute into shell-form
hook commands — read the environment variable there instead.

## 4. Register it in the catalog

Add an entry to `.claude-plugin/marketplace.json`:

```json
{
  "name": "my-workflow",
  "source": "./plugins/my-workflow",
  "description": "One line on what this does",
  "version": "0.1.0",
  "category": "your-domain",
  "keywords": ["tool-name", "domain", "synonyms", "people-will-search"],
  "author": { "name": "Your Name", "email": "you@example.com" }
}
```

`source` is a path from the repo root, so it includes `plugins/`. Do not try to shorten it
with `metadata.pluginRoot` — that is not applied to sources already starting with `./`, and
the install fails with `Source path does not exist`.

**Fill in `keywords` and `author` properly.** Discovery searches both — `author.name` is how
"I heard Jon is doing ghidra stuff" resolves to your plugin. Include the synonyms and the
tool's abbreviations, not just its formal name.

## 5. Test before you push

```bash
claude plugin validate .
claude plugin validate plugins/my-workflow
plugins/llm-share/bin/llm-share search <terms you expect to match>
```

Then install it from the local checkout and actually use it:

```bash
claude plugin marketplace add "$PWD"        # an absolute path; bare "." is rejected
claude plugin install my-workflow@llm-share
/reload-plugins
```

To test against your checkout without disturbing your real setup, point
`CLAUDE_CONFIG_DIR` at a scratch directory first.

A skill that validates but never triggers is the common failure. Test it by asking in plain
language — the way a colleague would — rather than invoking `/my-workflow:my-workflow`
directly. If it does not fire, the `description` is the thing to fix.

## 6. Open the merge request

`main` is protected and `CODEOWNERS` gates review. Expect a reviewer to check:

- The skill does what the description claims.
- No credentials, internal hostnames, or customer data in the content.
- Scripts do not reach hosts unrelated to the plugin's stated job.
- External `source` entries are pinned by `sha`, not a mutable `ref`.

That review is the trust boundary for everyone's container. It is not a formality.

## Versioning

Bump `version` in both `plugin.json` and the catalog entry on every meaningful change —
users only get updates when the string changes. Omit `version` entirely and every commit
counts as a new version, which is fine for fast-moving internal plugins but gives you no way
to hold a known-good release.

## Keeping it portable

Your plugin lands in Claude Code, opencode and pi. A plugin that is **only** `SKILL.md`
files works identically in all three and needs nothing extra from you — that is the case to
aim for.

Everything beyond skills is Claude Code-specific:

| Component | Claude Code | opencode | pi |
|---|---|---|---|
| `skills/<name>/SKILL.md` | yes | yes | yes |
| `userConfig` prompting | yes | no | no |
| `hooks/`, `bin/`, `.mcp.json` | yes | no (own formats) | no (own formats) |

Two rules follow, and ignoring either produces a plugin that quietly does nothing for two
thirds of the team:

**Read configuration from the environment, not just `userConfig`.** Claude Code prompts and
exports `CLAUDE_PLUGIN_OPTION_<KEY>`; the others never prompt at all. Accept a plain
variable as well, and document it in the skill body:

```markdown
Set `GHIDRA_INSTALL_DIR` to your Ghidra install. Under Claude Code this is filled in
from the plugin's configuration prompt; under opencode and pi, export it yourself.
```

**Do not let a skill depend on a hook having run.** If a hook is what makes your workflow
correct, the skill body must still work — or must detect the situation and say so — when
that hook was never loaded.

Test the portable path by pointing opencode at your checkout and confirming the skill is
actually loaded, which catches frontmatter mistakes that `claude plugin validate` does not:

```bash
opencode debug skill | grep my-workflow
```

`name` must be lowercase, hyphenated, ≤64 chars and match the folder name; a skill with no
`description` is silently dropped by opencode rather than reported.
