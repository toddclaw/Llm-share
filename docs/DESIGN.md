# Design: sharing LLM learnings across the team

## The goal

A new engineer starts a container and types:

> "I heard Jon is doing some cool ghidra workflows with our llm models, can you help me set it up?"

and the agent finds Jon's work, installs it, and configures it — without anyone knowing a
plugin name, a repo URL, or a command.

## Four changes to the original sketch

The starting proposal was: a config file holding an API key, a GitLab token, and the names
of the share repos. Each of those four pieces is worth reconsidering.

### 1. Don't build a config format — Claude Code already has one

`settings.json` has `extraKnownMarketplaces` (where catalogs live) and `enabledPlugins`
(what's turned on), and plugins declare their own settings via `userConfig`, which prompts
the user at enable time and routes `sensitive: true` values to the OS keychain instead of a
file. A hand-rolled config file would need its own parser, its own precedence rules, its own
secret handling, and its own migration story — and the agents would still read the built-in
settings underneath it. Use the built-in mechanism and you inherit the `/plugin` UI, update
checking, and version pinning for free.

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

This is the part no built-in covers, and it's the whole request. Adding a marketplace makes
plugins *installable*; it does not make them *findable by an agent*. Claude has no reason to
know a catalog exists, and `/plugin` is a UI the user has to drive.

So the one thing worth building is a small always-installed plugin — `llm-share` — whose
skill triggers on phrasings like "I heard Jon is doing X" and "does anyone here have
something for Y", searches the catalog, and runs the install. Its search matches **author
names** alongside keywords and descriptions, which is what makes "jon ghidra" resolve when
the user knows a person but not a plugin.

That plugin is pre-enabled in the container image. It is the only thing the image knows
about, and everything else is discovered through it.

## How it fits together

```
  Container image                    GitLab
  ┌──────────────────────┐          ┌──────────────────────────────┐
  │ claude / pi          │          │ llm-share/catalog            │
  │                      │  ──────► │  .claude-plugin/             │
  │ bootstrap:           │  refresh │    marketplace.json  ◄─ the  │
  │  extraKnownMarket-   │          │  plugins/                only│
  │    places = [catalog]│          │    llm-share/       thing you│
  │  enabledPlugins =    │          │    ghidra-workflows/ configure
  │    [llm-share]       │          │  package.json (pi)           │
  └──────────────────────┘          └──────────────────────────────┘
       ▲                                   │
       │ install on demand                 │ entries may also point at
       └───────────────────────────────────┤ per-team repos:
                                           │  jon/ghidra-plugin.git
                                           └  appsec/burp-plugin.git
```

**Secrets** flow in from podman at runtime and are never part of that picture.

### Repo topology

Start with plugins as directories inside the catalog repo, and split a plugin out to its own
repo only when it earns it — when a team wants independent release cadence or narrower
access control. In-repo is simpler in every way that matters early: one clone, one token
scope, one merge request to add a capability, and changes to a plugin and its catalog entry
land atomically. Splitting later is a two-line change to the catalog entry's `source`, so
there is no lock-in to pay for up front.

Use `CODEOWNERS` to give teams ownership of their directories without giving them separate
repos. That gets you the review boundary, which is the part that actually matters.

### Serving both Claude Code and pi

Both tools discover skills the same way: a `skills/` directory containing `<name>/SKILL.md`.
So one repo serves both, with two thin manifests over the same content:

| | Claude Code | pi |
|---|---|---|
| Manifest | `.claude-plugin/marketplace.json`, `.claude-plugin/plugin.json` | `package.json` → `pi.skills` |
| Install | `claude plugin install ghidra-workflows@llm-share` | `pi install git:gitlab.example.com/llm-share/catalog` |
| Skills land in | `~/.claude/plugins/cache/` | `~/.pi/agent/git/` |

Write the skill once. The `SKILL.md` body is portable; only the manifests differ.

The asymmetry to know about: pi installs the whole package, so its users get every skill in
the catalog rather than a chosen subset, and pi has no equivalent of `userConfig` prompting.
Skills that need configuration should read it from the environment and say so in their body,
which works under both tools.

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
