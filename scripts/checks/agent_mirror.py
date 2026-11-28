#!/usr/bin/env python3
"""Keeps the Codex copy of the agent setup level with the Claude original.

The Claude files are the source. The Codex files are copies with Codex's own paths:

    CLAUDE.md                          -> AGENTS.md
    .claude/skills/<name>/<file>       -> .agents/skills/<name>/<file>
    .claude/agents/<name>.md           -> .codex/agents/<name>.toml  (name, description, body)

Pure stdlib, no network. Called by scripts/rbx_check.sh and scripts/rbx_check.ps1, but
runnable on its own:

    python3 scripts/checks/agent_mirror.py          # check; exit 1 when a copy differs
    python3 scripts/checks/agent_mirror.py --fix    # rewrite the Codex copies from the originals

A copy that differs prints as   <codex file>: differs from <claude file>   followed by the
lines only one side has. `--fix` overwrites the Codex side, so text that exists only there
(a learned rule Codex appended to its own copy) is lost: it is printed first, and belongs in
the Claude original before regenerating. An agent file that already says the same thing is left
alone; one that is rewritten comes out in this script's own TOML layout.

Not covered: .codex/config.toml and .codex/hooks.json have no generated counterpart, and the
fields a Claude agent file has that Codex's format lacks (tools, disallowedTools, model, skills,
maxTurns) are not carried over. A Codex agent is NOT restricted the way its Claude twin is.
"""

from __future__ import annotations

import argparse
import difflib
import io
import json
import re
import sys
import tomllib
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

# Text swaps applied to every derived file, in order.
COMMON_SWAPS: list[tuple[str, str]] = [
    (".claude/skills/", ".agents/skills/"),
]
# Skills and agent bodies name the rules file; AGENTS.md is that file for Codex.
RULES_FILE_SWAP = ("`CLAUDE.md`", "`AGENTS.md`")
# One line of CLAUDE.md is only true for Claude Code. AGENTS.md says what is true for Codex.
# If CLAUDE.md's wording changes, this stops matching and the check says so.
AGENTS_REWORDS: list[tuple[str, str]] = [
    (
        "  are denied by `.claude/settings.json`; use them only when a task explicitly enables them, and\n",
        "  are denied by `.claude/settings.json` for Claude Code and nothing in `.codex/` blocks them, so\n"
        "  treat them as denied: use them only when a task explicitly enables them, and\n",
    ),
]


class Problem(Exception):
    pass


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8").replace("\r\n", "\n")


def rel(path: Path) -> str:
    return path.relative_to(REPO).as_posix()


def derive(text: str, *, rules_file: bool) -> str:
    for old, new in COMMON_SWAPS:
        text = text.replace(old, new)
    if rules_file:
        text = text.replace(*RULES_FILE_SWAP)
    return text


def expected_agents_md() -> str:
    text = read(REPO / "CLAUDE.md")
    for old, new in AGENTS_REWORDS:
        if text.count(old) != 1:
            raise Problem(
                "CLAUDE.md no longer contains the line agent_mirror.py rewords for Codex "
                f"(found {text.count(old)} times): {old.strip()!r}. Update AGENTS_REWORDS."
            )
        text = text.replace(old, new)
    return derive(text, rules_file=False)


def split_agent_md(path: Path) -> tuple[str, str, str]:
    match = re.match(r"---\n(.*?)\n---\n(.*)\Z", read(path), re.S)
    if match is None:
        raise Problem(f"{rel(path)}: no front matter block")
    front, body = match.group(1), match.group(2)
    fields: dict[str, str] = {}
    for line in front.split("\n"):
        if line and not line.startswith((" ", "\t")) and ":" in line:
            key, value = line.split(":", 1)
            fields[key.strip()] = value.strip()
    for key in ("name", "description"):
        if not fields.get(key):
            raise Problem(f"{rel(path)}: front matter has no {key}")
    return fields["name"], fields["description"], derive(body, rules_file=True).strip("\n")


def agent_toml(name: str, description: str, body: str) -> str:
    if "'''" not in body:
        block = f"'''\n{body}\n'''"
    else:
        escaped = body.replace("\\", "\\\\").replace('"""', '\\"\\"\\"')
        block = f'"""\n{escaped}\n"""'
    text = (
        f"name = {json.dumps(name, ensure_ascii=False)}\n"
        f"description = {json.dumps(description, ensure_ascii=False)}\n"
        f"developer_instructions = {block}\n"
    )
    back = tomllib.loads(text)
    if (back["name"], back["description"], back["developer_instructions"].strip("\n")) != (name, description, body):
        raise Problem(f"could not write agent {name} as TOML without changing it")
    return text


def only_lines(a: str, b: str) -> list[str]:
    """Lines of `a` that `b` does not have, in order."""
    out = []
    for line in difflib.ndiff(b.split("\n"), a.split("\n")):
        if line.startswith("+ ") and line[2:].strip():
            out.append(line[2:])
    return out


def show(lines: list[str], label: str, limit: int = 12) -> None:
    if not lines:
        return
    print(f"    {label}:")
    for line in lines[:limit]:
        print(f"      {line[:150]}")
    if len(lines) > limit:
        print(f"      ... and {len(lines) - limit} more")


def main() -> int:
    # Paths and quoted lines may hold characters a Windows console code page cannot print.
    for stream in (sys.stdout, sys.stderr):
        if isinstance(stream, io.TextIOWrapper):
            stream.reconfigure(encoding="utf-8", errors="replace")
    parser = argparse.ArgumentParser(description=(__doc__ or "").split("\n")[0])
    parser.add_argument("--fix", action="store_true", help="rewrite the Codex copies from the Claude originals")
    args = parser.parse_args()

    # (claude source, codex target, expected text or None when compared by fields, compare fn)
    drifted = 0
    checked = 0
    notes: list[str] = []

    def text_pair(source: Path, target: Path, expected: str) -> None:
        nonlocal drifted, checked
        checked += 1
        actual = read(target) if target.exists() else None
        if actual == expected:
            return
        drifted += 1
        if actual is None:
            print(f"{rel(target)}: missing (copy of {rel(source)})")
        else:
            print(f"{rel(target)}: differs from {rel(source)}")
            show(only_lines(actual, expected), "only in the Codex copy (lost by --fix unless moved to the original)")
            show(only_lines(expected, actual), "only in the Claude original")
        if args.fix:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(expected, encoding="utf-8", newline="\n")
            print(f"    rewrote {rel(target)}")

    try:
        text_pair(REPO / "CLAUDE.md", REPO / "AGENTS.md", expected_agents_md())

        claude_skills = REPO / ".claude" / "skills"
        codex_skills = REPO / ".agents" / "skills"
        sources = sorted(p for p in claude_skills.rglob("*") if p.is_file()) if claude_skills.is_dir() else []
        for source in sources:
            target = codex_skills / source.relative_to(claude_skills)
            try:
                expected = derive(read(source), rules_file=True)
            except UnicodeDecodeError:
                notes.append(f"{rel(source)}: not text, skipped")
                continue
            text_pair(source, target, expected)
        if codex_skills.is_dir():
            known = {(codex_skills / s.relative_to(claude_skills)) for s in sources}
            for extra in sorted(p for p in codex_skills.rglob("*") if p.is_file() and p not in known):
                checked += 1
                drifted += 1
                print(f"{rel(extra)}: has no original under .claude/skills/ (move it there, or delete it)")

        claude_agents = REPO / ".claude" / "agents"
        codex_agents = REPO / ".codex" / "agents"
        agent_sources = sorted(claude_agents.glob("*.md")) if claude_agents.is_dir() else []
        for source in agent_sources:
            target = codex_agents / (source.stem + ".toml")
            name, description, body = split_agent_md(source)
            checked += 1
            if target.exists():
                data = tomllib.loads(read(target))
                actual = (data.get("name"), data.get("description"), str(data.get("developer_instructions", "")).strip("\n"))
            else:
                actual = None
            if actual == (name, description, body):
                continue
            drifted += 1
            if actual is None:
                print(f"{rel(target)}: missing (copy of {rel(source)})")
            else:
                print(f"{rel(target)}: differs from {rel(source)}")
                if actual[0] != name:
                    print(f"    name: {actual[0]!r} should be {name!r}")
                if actual[1] != description:
                    print("    description differs")
                show(only_lines(actual[2], body), "only in the Codex copy (lost by --fix unless moved to the original)")
                show(only_lines(body, actual[2]), "only in the Claude original")
            if args.fix:
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(agent_toml(name, description, body), encoding="utf-8", newline="\n")
                print(f"    rewrote {rel(target)}")
        if codex_agents.is_dir():
            stems = {s.stem for s in agent_sources}
            for extra in sorted(p for p in codex_agents.glob("*.toml") if p.stem not in stems):
                checked += 1
                drifted += 1
                print(f"{rel(extra)}: has no original under .claude/agents/ (add one, or delete it)")
    except Problem as problem:
        print(f"agent_mirror.py: {problem}")
        print("agent_mirror: could not compare")
        return 1

    for note in notes:
        print(note)
    if drifted and not args.fix:
        print("The .claude side is the source. Put any newer text there, then run:")
        print("    python scripts/checks/agent_mirror.py --fix")
    verb = "rewritten" if args.fix else "differ"
    print(f"agent_mirror: {checked} copies checked, {drifted} {verb}")
    return 0 if (drifted == 0 or args.fix) else 1


if __name__ == "__main__":
    sys.exit(main())
