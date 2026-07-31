#!/usr/bin/env python3
"""Search the shared llm-share catalog for plugins matching free-text terms.

Matches against name, displayName, description, keywords, tags, category and
author name, so a query like "jon ghidra" finds a plugin the user can only
describe by who wrote it.

Usage:
    catalog-search.py              # list the whole catalog
    catalog-search.py jon ghidra   # ranked search
"""

import json
import os
import sys
from pathlib import Path

MARKETPLACE_NAME = os.environ.get("LLM_SHARE_MARKETPLACE", "llm-share")


def config_dir():
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")


def declared_source_path():
    """Resolve the marketplace's source from settings.json.

    A marketplace added from a local directory is read in place and never cached
    under plugins/marketplaces, so the settings entry is the only way to find it.
    """
    settings = config_dir() / "settings.json"
    try:
        entry = json.loads(settings.read_text(encoding="utf-8"))
        entry = entry.get("extraKnownMarketplaces", {})[MARKETPLACE_NAME]["source"]
    except (json.JSONDecodeError, OSError, KeyError, TypeError, AttributeError):
        return None
    if isinstance(entry, dict) and entry.get("source") == "directory" and entry.get("path"):
        return Path(entry["path"]) / ".claude-plugin" / "marketplace.json"
    return None


def candidate_paths():
    """Yield plausible locations of the catalog manifest, best guess first."""
    override = os.environ.get("LLM_SHARE_CATALOG")
    if override:
        yield Path(override)

    declared = declared_source_path()
    if declared:
        yield declared

    plugins = config_dir() / "plugins"
    for base in (plugins / "marketplaces", plugins / "repos", plugins):
        yield base / MARKETPLACE_NAME / ".claude-plugin" / "marketplace.json"

    # Fall back to a scan: the cache layout has shifted across Claude Code versions.
    if plugins.is_dir():
        yield from plugins.glob("*/*/.claude-plugin/marketplace.json")
        yield from plugins.glob("*/.claude-plugin/marketplace.json")

    # Running from a checkout of the catalog itself (authoring / testing).
    yield Path(__file__).resolve().parents[3] / ".claude-plugin" / "marketplace.json"


def load_catalog():
    seen = set()
    for path in candidate_paths():
        if path in seen or not path.is_file():
            continue
        seen.add(path)
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (json.JSONDecodeError, OSError):
            continue
        if data.get("name") == MARKETPLACE_NAME and isinstance(data.get("plugins"), list):
            return data, path
    return None, None


def haystack(entry):
    """Flatten every searchable field of a catalog entry into one lowercase blob."""
    parts = [
        entry.get("name", ""),
        entry.get("displayName", ""),
        entry.get("description", ""),
        entry.get("category", ""),
    ]
    for key in ("keywords", "tags"):
        value = entry.get(key) or []
        if isinstance(value, list):
            parts.extend(str(v) for v in value)
    author = entry.get("author")
    if isinstance(author, dict):
        parts.append(author.get("name", ""))
        # Local part of the email often carries the name people actually use.
        parts.append(author.get("email", "").split("@")[0].replace(".", " "))
    elif isinstance(author, str):
        parts.append(author)
    return " ".join(parts).lower()


def score(entry, terms):
    """Count how many distinct query terms the entry matches."""
    blob = haystack(entry)
    return sum(1 for term in terms if term in blob)


def render(entry):
    name = entry.get("name", "<unnamed>")
    lines = [f"  {name}@{MARKETPLACE_NAME}"]
    if entry.get("description"):
        lines.append(f"      {entry['description']}")
    author = entry.get("author")
    who = author.get("name") if isinstance(author, dict) else author
    meta = []
    if who:
        meta.append(f"owner: {who}")
    if entry.get("version"):
        meta.append(f"version: {entry['version']}")
    tags = entry.get("tags") or entry.get("keywords") or []
    if isinstance(tags, list) and tags:
        meta.append("tags: " + ", ".join(str(t) for t in tags[:6]))
    if meta:
        lines.append("      " + " | ".join(meta))
    return "\n".join(lines)


def main():
    catalog, path = load_catalog()
    if catalog is None:
        print(
            f"Catalog '{MARKETPLACE_NAME}' is not available on this machine.\n"
            "Add it, then retry:\n"
            "  claude plugin marketplace add <catalog-git-url>\n"
            "If it was added already, refresh it:\n"
            f"  claude plugin marketplace update {MARKETPLACE_NAME}",
            file=sys.stderr,
        )
        return 2

    entries = catalog["plugins"]
    terms = [t.lower() for t in sys.argv[1:] if t.strip()]

    if not terms:
        print(f"{len(entries)} plugin(s) in '{MARKETPLACE_NAME}' ({path}):\n")
        for entry in entries:
            print(render(entry))
            print()
        return 0

    ranked = sorted(
        ((score(e, terms), e) for e in entries),
        key=lambda pair: (-pair[0], pair[1].get("name", "")),
    )
    hits = [(s, e) for s, e in ranked if s > 0]

    if not hits:
        print(
            f"No plugin in '{MARKETPLACE_NAME}' matches: {' '.join(terms)}\n"
            f"The catalog has {len(entries)} entries; run with no arguments to list them.",
            file=sys.stderr,
        )
        return 1

    best = hits[0][0]
    print(f"{len(hits)} match(es) for: {' '.join(terms)}\n")
    for matched, entry in hits:
        print(render(entry))
        if matched < best:
            print("      (weaker match)")
        print()
    print("Install with:  claude plugin install <name>@" + MARKETPLACE_NAME)
    return 0


if __name__ == "__main__":
    sys.exit(main())
