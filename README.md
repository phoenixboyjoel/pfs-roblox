# pfs-roblox

Phoenix Feather Studios' Roblox monorepo. One shared Luau core, one UI kit, one game template, and
the scripts that build, check, publish and score a trend prototype a week. Code on disk is the
source of truth; Roblox Studio is a render and playtest target reached through Rojo and the
built-in Studio MCP.

Strategy, assumptions (A-1…A-18), owner gates (OG-1…7) and the kill gates live in the Project doc
`00-Roblox-AI-Studio-Playbook.md`. Agent rules are in `CLAUDE.md`.

## Layout

```
packages/core/     shared / server / client ModuleScripts (Net, Schema, Economy, DataService, …)
packages/ui/       Theme, Responsive, Components
games/_template/   the steal / base / lock loop; copy to games/<slug>/ to start a prototype
games/<slug>/      one Rojo project per prototype; only game-specific code and GameConfig.luau
scripts/           rbx_check (lint/type/test/build), rbx_cloud.py (Open Cloud), assets/, scorecard, scout
assets/            ledger.csv (provenance, one row per asset ID) and LICENSES.md
docs/              ARCHITECTURE.md (binding), decisions/ (ADRs), checkins/ (Tue/Fri reports)
.claude/           settings.json (permissions + hooks), skills/, agents/
```

## Quick start (Windows control machine)

1. Install [Rokit](https://github.com/rojo-rbx/rokit), then in the repo root: `rokit install`.
2. Open Roblox Studio → Assistant → … → Manage MCP Servers → enable "Studio as MCP server".
3. In Claude Code: `/plugin` → search "Roblox Studio" → install. `/mcp` should list the server.
   Then confirm the tool prefix against `.claude/README.md`.
4. Check the repo: `.\scripts\rbx_check.ps1` (Git Bash: `bash scripts/rbx_check.sh`). All green.
5. Open a game in Studio and sync: `rojo serve games/<slug>/default.project.json` → Rojo plugin → Connect.

## Start a prototype

```
git checkout -b proto/<slug>
cp -r games/_template games/<slug>
# edit games/<slug>/src/shared/GameConfig.luau only (names, items, prices, odds, timers)
bash scripts/rbx_check.sh
rojo serve games/<slug>/default.project.json
```

Then follow `.claude/skills/trend-prototype/SKILL.md` (Mon–Fri recipe, Prototype Brief, launch
package, gates) and `.claude/skills/pfs-roblox-studio/SKILL.md` (Studio MCP procedure, nightly
regression, QC checklist, learned rules).

## Checks and publishing

- `bash scripts/rbx_check.sh` — sourcemap, selene, stylua, luau-lsp, Lune tests, rojo build per
  game, safety greps. Required before every commit.
- `lune run scripts/test` — pure-Luau unit tests only.
- `python scripts/rbx_cloud.py publish --game <slug> --mode saved|published` — needs
  `ROBLOX_OPEN_CLOUD_KEY` in the environment; never a key file in the repo.

## Docs

- `docs/ARCHITECTURE.md` — layout, Rojo mapping, Luau conventions, safety rules, API contracts.
- `docs/decisions/` — ADR-0001 fresh repo over Forge; ADR-0002 core contracts.
- `docs/checkins/TEMPLATE.md` — Tuesday and Friday one-page formats.
- `assets/LICENSES.md` — what may be used and the ledger requirement.
