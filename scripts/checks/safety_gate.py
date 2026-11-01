#!/usr/bin/env python3
"""Static safety gates for pfs-roblox (docs/ARCHITECTURE.md section 4, playbook A-4/A-6).

Pure stdlib, no network. Called by scripts/rbx_check.sh and scripts/rbx_check.ps1,
but runnable on its own:

    python3 scripts/checks/safety_gate.py            # whole repo
    python3 scripts/checks/safety_gate.py --game steal-eggs
    python3 scripts/checks/safety_gate.py --include-templates
    python3 scripts/checks/safety_gate.py --json      # machine-readable

Every violation prints as   file:line: rule: excerpt   and the exit code is 1 when
any FAIL-level rule fires. WARN-level rules (feed/autoscroll phrases) print but do
not fail unless --strict is passed.

Rules (ids are stable; CLAUDE.md and README reference them):
  strict-header      every .luau under packages/ and games/ begins with --!strict (vendor/ exempt)
  legacy-wait        bare wait( / spawn( / delay( calls (task.* is fine)
  banned-url         http:// or https:// inside a Luau/JSON string literal
  banned-social      discord, dsc.gg, youtube.com, youtu.be, twitter, x.com, tiktok, instagram
  banned-ip          brainrot meme character names and licensed IP (A-6); whole-word, case-insensitive
  legacy-chat        game:GetService("Chat")
  r6-avatar          "R6"/MorphToR6 in a Rojo project json, or an AvatarType/GameSettingsAvatar
                     value that is not R15 (PlayerChoice, 0, 2, {"Enum": n != 1})
  feed-reward        watch to earn / infinite scroll / autoplay phrases (WARN)
  reserved-name      Windows reserved file names (nul, con, aux, prn, com1-9, lpt1-9)
  path-length        repo-relative path longer than 200 chars
  file-case          lowercase-kebab names except .luau PascalCase and well-known files
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

SCAN_ROOTS = ("packages", "games")
# Directories that are never scanned (vendor is exempt from strict-header and lint only;
# it IS still scanned for banned terms because vendored code ships to players too).
SKIP_DIRS = {".git", "node_modules", "build", "_import", ".rokit", "toolbin", "__pycache__"}

# --- banned term lists --------------------------------------------------------------
# A-4: no links / social handles in any string that can reach UI or chat.
SOCIAL_TERMS = [
    "discord",
    "dsc.gg",
    "youtube.com",
    "youtu.be",
    "twitter",
    "x.com",
    "tiktok",
    "instagram",
]
# A-6: no brainrot characters with an identifiable creator, no Skibidi/Labubu, no licensed IP.
# "brainrot" alone as a loot label is allowed by the playbook, so it is NOT listed.
IP_TERMS = [
    "skibidi",
    "labubu",
    "tralalero",
    "tung tung",
    "sahur",
    "bombardiro",
    "cappuccina",
    "lirili",
    "larila",
    "chimpanzini",
    "brr brr",
    "patapim",
    "squid game",
    "blue lock",
    "pokemon",
    "pikachu",
    "minecraft",
    "fortnite",
    "sonic",
    "mario",
    "disney",
    "marvel",
    "stranger things",
    "mrbeast",
]
FEED_TERMS = ["watch to earn", "infinite scroll", "autoplay", "doomscroll"]

WELL_KNOWN_FILES = {
    "CLAUDE.md",
    "README.md",
    "SKILL.md",
    "AGENTS.md",
    "LICENSE",
    "LICENSE.md",
    "LICENSE.txt",
    "ARCHITECTURE.md",
    "Makefile",
    "Dockerfile",
}
WELL_KNOWN_PREFIXES = ("LICENSE",)
RESERVED_NAMES = {"con", "prn", "aux", "nul"} | {f"com{i}" for i in range(1, 10)} | {f"lpt{i}" for i in range(1, 10)}

KEBAB_RE = re.compile(r"^[a-z0-9]+(?:[-.][a-z0-9]+)*$")
# PascalCase module names; Rojo suffixes .server/.client/.spec/.meta are allowed between.
# A leading underscore marks a private helper (packages/core/tests/_harness.luau) and is allowed.
PASCAL_LUAU_RE = re.compile(r"^(?:[A-Z][A-Za-z0-9]*|init|_[a-z][A-Za-z0-9]*)(?:\.(?:server|client|spec|meta))?\.(?:luau|json)$")
LEGACY_WAIT_RE = re.compile(r"(?<![\w.:])(wait|spawn|delay)\s*\(")
LEGACY_CHAT_RE = re.compile(r"""GetService\s*\(\s*["']Chat["']\s*\)""")
STRING_LITERAL_RE = re.compile(
    r'"(?:\\.|[^"\\])*"'  # double quoted
    r"|'(?:\\.|[^'\\])*'"  # single quoted
    r"|`(?:\\.|[^`\\])*`"  # backtick interpolation
    r"|\[(=*)\[.*?\]\1\]",  # long bracket (single line only; multi-line handled by raw scan)
    re.S,
)


def word_re(term: str) -> re.Pattern:
    # whole word, case-insensitive; dots inside the term are literal
    return re.compile(r"(?<![A-Za-z0-9])" + re.escape(term) + r"(?![A-Za-z0-9])", re.I)


# R15 only (A-4): StarterPlayer.GameSettingsAvatar / AvatarType must be R15 in every form Rojo
# accepts: the enum name, its number (GameAvatarType.R15 = 1) or the explicit {"Enum": 1}.
AVATAR_KEY_RE = re.compile(r'"(?:AvatarType|GameSettingsAvatar)"\s*:\s*(.*)$')
AVATAR_R15_RE = re.compile(r'^(?:"R15"|"Enum\.GameAvatarType\.R15"|1|\{\s*"Enum"\s*:\s*1\s*\})\s*,?$')

SOCIAL_RES = [(t, word_re(t)) for t in SOCIAL_TERMS]
IP_RES = [(t, word_re(t)) for t in IP_TERMS]
FEED_RES = [(t, word_re(t)) for t in FEED_TERMS]


class Violation:
    __slots__ = ("file", "line", "rule", "excerpt", "level")

    def __init__(self, file: str, line: int, rule: str, excerpt: str, level: str = "FAIL"):
        self.file = file
        self.line = line
        self.rule = rule
        self.excerpt = excerpt.strip()[:120]
        self.level = level

    def __str__(self) -> str:
        return f"{self.file}:{self.line}: {self.rule}: {self.excerpt}"

    def as_dict(self) -> dict:
        return {"file": self.file, "line": self.line, "rule": self.rule, "excerpt": self.excerpt, "level": self.level}


_ROOT = REPO


def rel(p: Path) -> str:
    try:
        return p.relative_to(_ROOT).as_posix()
    except ValueError:
        return p.as_posix()


def iter_files(root: Path, include_templates: bool, game: str | None):
    """Yield files under packages/ and games/ honoring the template and --game filters."""
    for top in SCAN_ROOTS:
        base = root / top
        if not base.is_dir():
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            dp = Path(dirpath)
            dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
            if top == "games" and dp.parent == base:
                slug = dp.name
                if slug.startswith("_") and not include_templates:
                    dirnames[:] = []
                    continue
                if game and slug != game and not (include_templates and slug.startswith("_")):
                    dirnames[:] = []
                    continue
            for fn in sorted(filenames):
                yield dp / fn


def strip_comments_luau(line: str) -> str:
    """Remove a trailing -- comment that is not inside a string (good enough for one line)."""
    out = []
    i = 0
    in_str: str | None = None
    while i < len(line):
        ch = line[i]
        if in_str:
            out.append(ch)
            if ch == "\\" and i + 1 < len(line):
                out.append(line[i + 1])
                i += 2
                continue
            if ch == in_str:
                in_str = None
        else:
            if ch in ('"', "'", "`"):
                in_str = ch
                out.append(ch)
            elif line.startswith("--", i):
                break
            else:
                out.append(ch)
        i += 1
    return "".join(out)


def check_luau(path: Path, text: str, out: list[Violation]) -> None:
    r = rel(path)
    is_vendor = "/vendor/" in f"/{r}"
    lines = text.splitlines()
    if not is_vendor:
        first = lines[0].strip() if lines else ""
        if first != "--!strict":
            out.append(Violation(r, 1, "strict-header", first or "<empty file>"))
    in_block_comment = False
    for i, raw in enumerate(lines, 1):
        line = raw
        # crude block comment tracking: --[[ ... ]]
        if in_block_comment:
            if "]]" in line:
                in_block_comment = False
                line = line.split("]]", 1)[1]
            else:
                continue
        if "--[[" in line or re.search(r"--\[=*\[", line):
            m = re.search(r"--\[=*\[", line)
            head = line[: m.start()]
            tail = line[m.end():]
            if "]]" in tail:
                line = head + tail.split("]]", 1)[1]
            else:
                in_block_comment = True
                line = head
        code = strip_comments_luau(line)
        if not code.strip():
            continue
        if not is_vendor and LEGACY_WAIT_RE.search(code):
            out.append(Violation(r, i, "legacy-wait", raw))
        if LEGACY_CHAT_RE.search(code):
            out.append(Violation(r, i, "legacy-chat", raw))
        for lit in STRING_LITERAL_RE.finditer(code):
            s = lit.group(0)
            if "http://" in s or "https://" in s:
                out.append(Violation(r, i, "banned-url", raw))
            for term, rx in SOCIAL_RES:
                if rx.search(s):
                    out.append(Violation(r, i, "banned-social", f"{term}: {raw}"))
            for term, rx in FEED_RES:
                if rx.search(s):
                    out.append(Violation(r, i, "feed-reward", f"{term}: {raw}", level="WARN"))
        # IP terms are banned anywhere in code (identifiers included), not only strings
        for term, rx in IP_RES:
            if rx.search(code):
                out.append(Violation(r, i, "banned-ip", f"{term}: {raw}"))


def check_json(path: Path, text: str, out: list[Violation]) -> None:
    r = rel(path)
    lines = text.splitlines()
    for i, raw in enumerate(lines, 1):
        low = raw.lower()
        if "http://" in low or "https://" in low:
            out.append(Violation(r, i, "banned-url", raw))
        for term, rx in SOCIAL_RES:
            if rx.search(raw):
                out.append(Violation(r, i, "banned-social", f"{term}: {raw}"))
        for term, rx in IP_RES:
            if rx.search(raw):
                out.append(Violation(r, i, "banned-ip", f"{term}: {raw}"))
        for term, rx in FEED_RES:
            if rx.search(raw):
                out.append(Violation(r, i, "feed-reward", f"{term}: {raw}", level="WARN"))
        if path.name.endswith(".project.json") or path.name.endswith(".meta.json"):
            if re.search(r'"R6"', raw) or re.search(r'"MorphToR6"', raw):
                out.append(Violation(r, i, "r6-avatar", raw))
            # Any avatar-type property that is not plainly R15 fails (PlayerChoice lets players
            # pick R6). Fails closed: a value this cannot read (e.g. split across lines) fails too.
            key = AVATAR_KEY_RE.search(raw)
            if key and not AVATAR_R15_RE.match(key.group(1).strip()):
                out.append(Violation(r, i, "r6-avatar", raw))


def check_md(path: Path, text: str, out: list[Violation]) -> None:
    # Markdown under games/ and packages/ui is player-facing-adjacent (store copy drafts).
    r = rel(path)
    for i, raw in enumerate(text.splitlines(), 1):
        for term, rx in SOCIAL_RES:
            if rx.search(raw):
                out.append(Violation(r, i, "banned-social", f"{term}: {raw}"))
        for term, rx in IP_RES:
            if rx.search(raw):
                out.append(Violation(r, i, "banned-ip", f"{term}: {raw}"))
        if "http://" in raw or "https://" in raw:
            # allow Roblox's own domains in docs
            if not re.search(r"https?://(?:[a-z0-9.-]*\.)?roblox\.com", raw):
                out.append(Violation(r, i, "banned-url", raw))


def check_name(path: Path, root: Path, out: list[Violation]) -> None:
    r = rel(path)
    if len(r) > 200:
        out.append(Violation(r, 0, "path-length", f"{len(r)} chars"))
    for part in Path(r).parts:
        stem = part.split(".")[0].lower()
        if stem in RESERVED_NAMES:
            out.append(Violation(r, 0, "reserved-name", part))
    name = path.name
    if name in WELL_KNOWN_FILES or name.startswith(WELL_KNOWN_PREFIXES) or name.startswith("."):
        pass
    elif name.endswith(".luau"):
        if not PASCAL_LUAU_RE.match(name):
            out.append(Violation(r, 0, "file-case", f"expected PascalCase module name: {name}"))
    elif name.endswith(".meta.json") or name.endswith(".model.json"):
        # Rojo sidecars take the instance's PascalCase name
        if not PASCAL_LUAU_RE.match(name) and not KEBAB_RE.match(name):
            out.append(Violation(r, 0, "file-case", name))
    else:
        if not KEBAB_RE.match(name):
            out.append(Violation(r, 0, "file-case", f"expected lowercase-kebab: {name}"))
    # directories
    for part in Path(r).parts[:-1]:
        if part.startswith("_") or part.startswith("."):
            continue
        if not KEBAB_RE.match(part) and not re.match(r"^[A-Z][A-Za-z0-9]*$", part):
            out.append(Violation(r, 0, "file-case", f"directory not lowercase-kebab: {part}"))


def run(root: Path, include_templates: bool, game: str | None) -> list[Violation]:
    global _ROOT
    _ROOT = root
    out: list[Violation] = []
    seen_dirs: set[str] = set()
    for path in iter_files(root, include_templates, game):
        check_name(path, root, out)
        suffix = path.suffix.lower()
        if suffix not in (".luau", ".lua", ".json", ".md"):
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError as e:
            out.append(Violation(rel(path), 0, "read-error", str(e)))
            continue
        if suffix in (".luau", ".lua"):
            check_luau(path, text, out)
        elif suffix == ".json":
            check_json(path, text, out)
        elif suffix == ".md" and ("/games/" in f"/{rel(path)}" or rel(path).startswith("packages/ui")):
            check_md(path, text, out)
        seen_dirs.add(rel(path.parent))
    # de-duplicate (same file/line/rule)
    uniq: dict[tuple, Violation] = {}
    for v in out:
        uniq.setdefault((v.file, v.line, v.rule, v.excerpt), v)
    return sorted(uniq.values(), key=lambda v: (v.file, v.line, v.rule))


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--root", default=str(REPO), help="repo root (default: auto)")
    ap.add_argument("--game", help="only scan games/<slug> (packages are always scanned)")
    ap.add_argument("--include-templates", action="store_true", help="also scan games/_* templates")
    ap.add_argument("--json", action="store_true", help="print JSON instead of file:line lines")
    ap.add_argument("--strict", action="store_true", help="treat WARN-level rules as failures")
    args = ap.parse_args(argv)

    root = Path(args.root).resolve()
    violations = run(root, args.include_templates, args.game)
    fails = [v for v in violations if v.level == "FAIL" or args.strict]
    warns = [v for v in violations if v.level == "WARN" and not args.strict]

    if args.json:
        print(json.dumps({"violations": [v.as_dict() for v in violations], "fail": len(fails), "warn": len(warns)}, indent=2))
    else:
        for v in violations:
            tag = "WARN " if v.level == "WARN" and not args.strict else "FAIL "
            print(f"{tag}{v}")
        scanned = sum(1 for _ in iter_files(root, args.include_templates, args.game))
        print(f"safety_gate: {scanned} files scanned, {len(fails)} violations, {len(warns)} warnings")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
