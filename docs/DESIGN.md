# Design: sharing LLM learnings across the team

## The goal

A new engineer starts a container and types:

> "I heard Jon is doing some cool ghidra workflows with our llm models, can you help me set it up?"

and the agent finds Jon's work, installs it, and configures it — without anyone knowing a
plugin name, a repo URL, a command, or which of Claude Code, opencode and pi they happen to
be running.

## Four changes to the original sketch

The starting proposal was: a config file holding an API key, a GitLab token, and the names
of the share repos. Each of those four pieces is worth reconsidering.

### 1. Don't invent a config format — write each agent's own

Every one of the three already has a native way to register skills, and each has features
the others lack. A bespoke config file would have to be *translated* into those anyway, so
it buys nothing and adds a parser, precedence rules, secret handling and a migration story.

There is still one thing genuinely worth recording centrally: **which plugins are enabled**.
Three agents cannot each be the source of truth for that without drifting. So `llm-share`
keeps a single small state file listing enabled plugins, and treats each agent's config as
a *projection* of it. That is one line of intent, not a config format — it holds no
secrets, no repo list, and nothing an agent could have told us itself.

Doing it this way also means each agent keeps its own strengths: Claude Code gets real
plugins with `userConfig` prompting and keychain-backed secrets; opencode gets
`skills.paths`; pi gets its skills directory.

### 2. Don't list repo names — list one catalog

A list of repo names in every user's config is the part that ages worst. Jon adds a second
repo and nobody gets it until they edit their config. Someone leaves and their repo 404s in
everyone's startup. The list drifts per-person, so "works on my machine" becomes
"configured on my machine."

Invert it: users configure **one URL**, the catalog repo, and the catalog says what exists.
Adding a capability is a merge request against the catalog, and every container picks it up
on the next refresh. This is what `marketplace.json` is — a manifest of plugins and where to
fetch each one. Entries can point at directories inside the catalog repo *or* at separate
repos (`url`, `git-subdir`, `github` sources), so per-team repos still work; they just stop
being something each user has to know about.

### 3. Keep secrets out of the shared config entirely

Two secrets are in play and they want different treatment.

**The Anthropic API key** is a runtime credential, not configuration. It belongs in the
environment (`ANTHROPIC_API_KEY`), delivered by `podman secret ... type=env`. It never
touches disk in the container.

**The GitLab token** is a git credential, and the thing that consumes it is git, not the
agent. Handing it to a config file the agent reads gets the layering wrong and creates a
real exposure: the agent is about to read skill content authored by other people, and a
token sitting in a file it can read is exactly what a prompt-injection payload in a shared
skill would go looking for. Prefer SSH with a forwarded agent — the key never enters the
container, and Claude Code's background marketplace refresh authenticates with it natively.
Where SSH egress is blocked, fall back to a read-only deploy token via a git URL rewrite.

That fallback is a genuine tradeoff, stated plainly: the rewrite puts the token in
`~/.gitconfig` in cleartext, because [Claude Code's background refresh disables git
credential helpers][auth] and a helper alone would silently stop working. Scope the token
read-only, to the catalog group, and prefer SSH when you can.

### 4. Add the piece that makes the natural-language ask work

This is the part no built-in covers, and it's the whole request. Registering a catalog makes
skills *installable*; it does not make them *findable by an agent*. None of the three has
any reason to know a catalog exists, and browsing one is a UI the user has to drive.

So the one thing worth building is a small always-enabled plugin — `llm-share` — whose skill
triggers on phrasings like "I heard Jon is doing X" and "does anyone here have something for
Y", searches the catalog, and runs the install. Its search matches **author names** alongside
keywords and descriptions, which is what makes "jon ghidra" resolve when the user knows a
person but not a plugin.

It ships one `SKILL.md` and one command, `llm-share`, and both work identically under all
three agents — so the skill never has to branch on which one is running, and a user who
switches agents does not relearn anything. `llm-share install` reconciles every agent
present, not just the one asking, which means a developer running two of them does not end
up with them silently diverging.

That plugin is enabled by the container bootstrap. It is the only thing the image knows
about, and everything else is discovered through it.

## How it fits together

```
  Container image                              GitLab
  ┌────────────────────────────────┐          ┌─────────────────────────────┐
  │ bootstrap                      │          │ llm-share/catalog           │
  │   git clone ───────────────────┼────────► │  .claude-plugin/            │
  │   install llm-share            │  refresh │    marketplace.json ◄── the │
  │   llm-share sync               │          │  plugins/              only │
  │        │                       │          │    llm-share/     thing you │
  │        │ one enabled-set       │          │      bin/llm-share configure│
  │        ▼                       │          │    ghidra-workflows/        │
  │  ┌─────────────────────────┐   │          │  package.json (pi)          │
  │  │ Claude Code  marketplace│   │          └─────────────────────────────┘
  │  │ opencode     skills.paths│  │                     │
  │  │ pi           symlinks   │   │                     │ entries may also
  │  └─────────────────────────┘   │                     │ point at per-team
  └────────────────────────────────┘                     │ repos:
                                                         │  jon/ghidra.git
                                                         └  appsec/burp.git
```

State lives in one file (`~/.local/state/llm-share/state.json`); each agent's config is a
projection of it, never a second source of truth. **Secrets** flow in from podman at runtime
and are never part of this picture.

### Repo topology

Start with plugins as directories inside the catalog repo, and split a plugin out to its own
repo only when it earns it — when a team wants independent release cadence or narrower
access control. In-repo is simpler in every way that matters early: one clone, one token
scope, one merge request to add a capability, and changes to a plugin and its catalog entry
land atomically. Splitting later is a two-line change to the catalog entry's `source`, so
there is no lock-in to pay for up front.

Use `CODEOWNERS` to give teams ownership of their directories without giving them separate
repos. That gets you the review boundary, which is the part that actually matters.

### Serving Claude Code, opencode and pi

All three discover skills through the same primitive: a directory containing
`<name>/SKILL.md` with `name` and `description` frontmatter. That is the portable core, and
it is why one repo can serve all three without anything being emulated or converted.

Where they differ is only in how a directory gets registered, so `llm-share` projects one
enabled-set onto three native mechanisms:

| | Claude Code | opencode | pi |
|---|---|---|---|
| Registration | marketplace + `enabledPlugins` | `skills.paths` array | symlinks into the skills dir |
| Config file | `~/.claude/settings.json` | `~/.config/opencode/opencode.json` | `~/.pi/agent/skills/` |
| Selective install | yes, per plugin | yes, per path | yes, per skill |
| Reload | `/reload-plugins` | restart | restart |
| Config prompting | `userConfig` | none | none |
| Beyond skills | hooks, MCP, agents, `bin/` | plugins (TS/JS), MCP, agents | extensions, MCP |

Two things fall out of that table and are worth stating plainly.

**Only Claude Code prompts for configuration.** A plugin declaring `userConfig` gets a
prompt at enable time and keychain storage for `sensitive` values. opencode and pi have no
equivalent, so any skill needing configuration must *also* read it from the environment and
say which variables in its body. Skills that depend on `userConfig` alone silently do
nothing under two of the three agents.

**Only Claude Code has a real plugin container.** Hooks, MCP servers, and `bin/` entries are
Claude Code features; opencode and pi have their own, incompatible equivalents. A plugin
that is *only* a set of `SKILL.md` files works everywhere. One that leans on hooks degrades
to just its skills elsewhere — which is fine, as long as the skill body does not assume the
hook ran.

The practical rule for authors: **write the capability as skills, and treat everything else
as a Claude Code-only enhancement.**

There is one convenient overlap worth knowing: opencode auto-loads `~/.claude/skills/` and
`~/.agents/skills/` with no configuration at all. That makes those directories a viable
zero-config path, but this design does not rely on it — explicit `skills.paths` keeps
opencode's enabled set independent of Claude Code's rather than silently coupling them.

## Security model

**Shared skills are executable content.** A plugin carries prompts, hooks, `bin/` entries
added to `PATH`, and MCP server definitions. Installing one means running someone else's
code and instructions inside a container that holds your API key. "It's just markdown" is
wrong in a way that matters: the markdown is instructions to a model with tool access.

The controls that follow from that:

- **Protected `main` on the catalog, merge requests only, `CODEOWNERS` review.** The catalog
  is the trust boundary. This is the control; everything else is defense in depth.
- **Pin external sources by `sha`.** For entries pointing at repos outside the catalog,
  `sha` beats `ref` — a branch can be force-pushed under you, a commit cannot.
- **Keep the container locked down.** Egress allowlist, no privileged mode, workspace mounted
  `:Z` and nothing else. A reviewed catalog plus a constrained runtime is a much better
  position than either alone.
- **Scope the git credential read-only** and to the catalog group. Nothing in this design
  needs write access to a repo from inside the container.
- **Treat catalog content as untrusted input in the skill itself.** The `find-team-skills`
  skill tells the agent to refuse installs from outside the catalog and to surface content
  that tries to redirect it. That's a backstop for review, not a replacement.

## What this deliberately does not do

- **No auto-install.** The discovery skill proposes and the user confirms. Silently
  installing executable content because a sentence mentioned a tool is the wrong default.
- **No central registry service.** Git is the database. There is nothing to operate, and the
  audit log is `git log`.
- **No vendoring of tools.** A plugin wrapping Ghidra assumes Ghidra is in the image. Shipping
  binaries through the catalog turns it into a package manager, which it should not become.

[auth]: https://code.claude.com/docs/en/plugin-marketplaces#private-marketplaces
