# scripts/ - the pfs-roblox tool belt

Everything here is stdlib Python 3.11+ or plain shell. Nothing installs anything. Tools
(rojo, luau-lsp, selene, stylua, lune) come from `rokit install` at the repo root (shims on PATH
inside the repo); on Windows use PowerShell, elsewhere bash / Git Bash / WSL. `python3` below is
`python` on Windows.

| Script | What it is | Needs |
|---|---|---|
| `rbx_check.sh` / `rbx_check.ps1` | the gate: lint, format, typecheck, tests, build, safety greps, mesh gate, agent copies | rokit tools, Python |
| `hooks/pre-commit` | runs the gate on every commit and stops a failing one; turn on once per clone with `git config core.hooksPath scripts/hooks` | bash, the gate's tools |
| `checks/agent_mirror.py` | fails when the Codex copy (`AGENTS.md`, `.agents/skills/`, `.codex/agents/`) differs from the Claude original; `--fix` regenerates it | Python 3.11+ |
| `checks/safety_gate.py` | the grep-based safety rules (ARCHITECTURE section 4) | Python |
| `checks/mesh_gate.py` | triangle counts for OBJ/GLB/GLTF (FBX via Blender) | Python (Blender optional) |
| `rbx_cloud.py` | Open Cloud: publish, settings, restart, smoke (Luau Execution), logs, assets upload, game-info | `ROBLOX_OPEN_CLOUD_KEY` |
| `assets/` | Meshy fetch -> Blender decimate -> upload -> ledger (see `assets/README.md`) | `MESHY_API_KEY`, Blender, `ROBLOX_OPEN_CLOUD_KEY` |
| `scorecard.py` | check-in scorecard + gate verdicts from Creator Hub CSV exports | nothing |
| `scout.py` | Phase 1 trend scouting from Roblox omni-search + games API | network, no key |
| `test.luau` | Lune test runner (`lune run scripts/test`) | lune |
| `tests/` | Python unit tests (`python3 -m unittest discover scripts/tests`) | nothing |

Env vars: `ROBLOX_OPEN_CLOUD_KEY` (Open Cloud; never in a file in the repo), `MESHY_API_KEY`
(Meshy Pro+), `BLENDER` (optional path override for decimate/mesh gate).

---

## rbx_check - run before every commit and every publish

```
bash scripts/rbx_check.sh                      # everything, all games except games/_*
bash scripts/rbx_check.sh --fast               # skip rojo build
bash scripts/rbx_check.sh --game steal-eggs    # one game (+ packages)
bash scripts/rbx_check.sh --include-templates  # also lint/build games/_template
bash scripts/rbx_check.sh --fix                # stylua writes instead of --check

.\scripts\rbx_check.ps1                        # PowerShell twin, same semantics
.\scripts\rbx_check.ps1 -Fast -Game steal-eggs -IncludeTemplates -Fix
```

Steps, in order, each printed as `PASS | FAIL | SKIP <step> <note>`; exit 1 if any step FAILs.
SKIP means the inputs do not exist yet (empty tree) and is never a failure.

| Step | What it means when it fails |
|---|---|
| tools | a rokit tool or Python is not on PATH: run `rokit install` |
| stylua --check | a `.luau` file is not formatted: run with `--fix`. `vendor/` is excluded; `.styluaignore` lines are honored |
| selene (roblox std) | lint errors in `packages/core/src`, `packages/ui/src`, `games/*/src` with the root `selene.toml`. `vendor/` warnings are ignored |
| selene scripts / core tests (lune) | lint errors in Lune scripts, using `scripts/selene.toml` + `scripts/lune.yml` (cd into the dir) |
| luau-lsp core+ui | type errors with the Roblox defs (`.luau/globalTypes.d.luau`) and the dev sourcemap from `packages/core/default.project.json` |
| luau-lsp `<slug>` | type errors in `games/<slug>/src` with that game's own sourcemap (run from inside the game dir so relative paths resolve) |
| lune tests | `lune run scripts/test` found a failing `*.spec.luau` under `packages/core/tests` |
| rojo build `<slug>` | `rojo build games/<slug>/default.project.json -o build/<slug>.rbxl` failed (bad project json, unknown property) |
| safety gates | `checks/safety_gate.py` found a violation; each prints as `file:line: rule: excerpt` |
| mesh gate | a mesh under `assets/` is over 20,000 triangles (WARN above 10,000 or unverified FBX) |

### Safety gate rules (ids as printed)

| Rule | Fails on |
|---|---|
| `strict-header` | a `.luau` under `packages/` or `games/` not starting with `--!strict` (`vendor/` exempt) |
| `legacy-wait` | bare `wait(`, `spawn(`, `delay(` (use `task.*`) |
| `banned-url` | `http://` or `https://` inside a Luau/JSON string literal (comments are fine) |
| `banned-social` | discord, dsc.gg, youtube.com, youtu.be, twitter, x.com, tiktok, instagram in a string literal, project json, or a game's markdown |
| `banned-ip` | brainrot meme character names (tralalero, tung tung, sahur, bombardiro, ...), skibidi, labubu, licensed IP (pokemon, minecraft, fortnite, sonic, mario, disney, marvel, squid game, blue lock, stranger things, mrbeast); whole-word, case-insensitive, anywhere in code. "brainrot" alone as a loot label is allowed |
| `legacy-chat` | `game:GetService("Chat")` (TextChatService only) |
| `r6-avatar` | `"R6"`, `MorphToR6` or `AvatarType: PlayerChoice` in a `.project.json` / `.meta.json` |
| `feed-reward` (WARN) | "watch to earn", "infinite scroll", "autoplay", "doomscroll" in a string (the banned feed+autoscroll+reward mechanic) |
| `reserved-name` | Windows reserved names (nul, con, aux, prn, com1-9, lpt1-9) anywhere in a path |
| `path-length` | repo-relative path over 200 chars |
| `file-case` | file not lowercase-kebab, except `.luau` modules (PascalCase, `init`, `_private`, with `.server/.client/.spec/.meta` suffixes), Rojo sidecars, and CLAUDE.md / README.md / SKILL.md / LICENSE* |

Run the gate alone: `python3 scripts/checks/safety_gate.py [--game slug] [--include-templates] [--json] [--strict]`.

---

## rbx_cloud.py - Open Cloud

```
export ROBLOX_OPEN_CLOUD_KEY=...            # PowerShell: $env:ROBLOX_OPEN_CLOUD_KEY="..."

python3 scripts/rbx_cloud.py publish --game <slug> --mode saved|published [--file build/<slug>.rbxl]
python3 scripts/rbx_cloud.py publish --universe U --place P --mode saved --file build/x.rbxl
python3 scripts/rbx_cloud.py settings --universe U --patch '{"visibility":"PRIVATE"}'
python3 scripts/rbx_cloud.py settings --universe U --patch '{"ageRating":"AGE_RATING_ALL","desktopEnabled":true,"mobileEnabled":true,"tabletEnabled":true,"consoleEnabled":true,"vrEnabled":false,"privateServerPriceRobux":0}'
python3 scripts/rbx_cloud.py restart --universe U [--close-all-versions] [--bleed-off-minutes 5]
python3 scripts/rbx_cloud.py smoke --game <slug> --script scripts/smoke/boot.luau [--version V] [--timeout 300]
python3 scripts/rbx_cloud.py logs --task universes/U/places/P/luau-execution-session-tasks/<id>
python3 scripts/rbx_cloud.py assets upload --file x.glb --type Model --name "..." --description "..." --creator-user-id ID
python3 scripts/rbx_cloud.py game-info --universe U [U2 ...] [--json]
python3 scripts/rbx_cloud.py --dry-run <any subcommand>        # prints the request, sends nothing
```

PowerShell quoting for `--patch`: `--patch '{\"visibility\":\"PRIVATE\"}'` (PowerShell 5.1) or
`--patch '{"visibility":"PRIVATE"}'` (PowerShell 7).

- `publish` reads `UniverseId = <n>` / `PlaceId = <n>` from `games/<slug>/src/shared/GameConfig.luau` unless `--universe/--place` are given; `0` means the place has not been minted in Studio yet (owner step). Prints `versionNumber`.
- `settings` builds `updateMask` from the JSON's top-level keys and validates them against the Universe model (`displayName`, `description`, `visibility`, `*SocialLink` as `{"title","uri"}`, `voiceChatEnabled`, `ageRating`, `privateServerPriceRobux`, `desktopEnabled`, `mobileEnabled`, `tabletEnabled`, `consoleEnabled`, `vrEnabled`).
- `smoke` creates a Luau Execution task (5 tasks/min, 10 concurrent, 5-minute cap; no physics, Scripts do not auto-run), polls `state` until COMPLETE/FAILED/CANCELLED, prints logs, then `return` values. Non-zero exit on FAILED.
- `assets upload` builds the multipart body by hand (`request` JSON + `fileContent`), polls `/assets/v1/operations/{id}` and prints `assetId` and `moderationState`; the `RESULT|id|state|type|name` line is what `assets/upload.py` consumes.
- All calls retry 429/5xx with backoff (max 5) and explain 401/403 (bad or under-scoped key). Mutating calls write `build/logs/<ts>-<cmd>.json`, which `scorecard.py` reads.

Key scopes: `universe-places:write` (publish), `universe:write` (settings, restart),
`universe.place.luau-execution-session:write` (smoke/logs), `asset:read` + `asset:write` (assets).

---

## scorecard.py - check-in scorecard and gate verdicts

```
python3 scripts/scorecard.py                        # docs/checkins/<today>-scorecard.md
python3 scripts/scorecard.py --date 2026-11-04 --genre trend|obby [--event-planned] [--print]
python3 scripts/scorecard.py --sample               # fixture CSVs in a temp dir, prints the markdown
```

Reads every `docs/checkins/exports/*.csv` (Joel's Creator Hub exports; DAU/retention are
dashboard-only so this is the human-assisted step), matching headers fuzzily (date, DAU, visits,
new users, CCU, D1/D7/D28, avg session, play-through / qualified play rate, first-play bounce, play
days, co-play days, spend days, Robux, HEP, likes, errors, ad credits/plays). A `game` / `experience`
column splits titles; otherwise the slug comes from the file name. If the export has an acquisition
source column, only Home/organic rows feed the verdict (ads, share-link, search cohorts never do).
It also reads `build/logs/*.json` for last publish / smoke / public CCU.

Verdicts follow the playbook gate table: T+48h kill on <60s bounce > 50% or 5-min survival < 30%,
continue on avg session >= 5 min and D1 >= 15% (25% obby); T+7d D7 < 8% archive, 8-15% iterate,
>= 15% with D1 >= 20% promote-recommend (queues OG-4); T+14-28d organic CCU >= 50% of week-1 ->
double-down, day 10-14 cliff flagged; live >= 60% CCU fall over 30 days with no event -> archive
(OG-7 when trading is on or the group > 50K). The three-line summary (what changed / what the agent
decided / what needs Joel) is always first.

---

## scout.py - Phase 1 trend scouting

```
python3 -I scripts/scout.py                          # docs/scout/<today>.json + .md
python3 -I scripts/scout.py --prefix steal --prefix egg --pages 2
```

Queries Roblox omni-search for `steal, +1, egg, kick, grow, escape, tower, pop, break, ride`, then
`games.roblox.com/v1/games` (batches of 50) + votes. Per game: days since creation, CCU per 1M
visits, server size, avatar type, like ratio, 7-day CCU delta against the newest snapshot in
`docs/scout/` at least 5 days old, reskin flag (MODDED / 999X / ADMIN PANEL / OP), IP hazard flag
(A-6 terms). Per prefix: leader, second-mover share, reskin share of the live top-20 and the
"trailing phase" flag. Scores 0-100 against the entry rule (2-6 weeks old with CCU, no second mover
> 20% of the leader, prefix not trailing, sticky, rising, 4-8 server size, no IP hazard, not a
reskin). The markdown lists the top 15 with a one-line rationale, a free-text mash-up-angle slot per
candidate, and the differentiator checklist. Run it Tuesday and Friday; RoWatcher/Rotrends pages
are JS-rendered and are read by the agent in a browser, not by this script.

---

## assets/ - see `scripts/assets/README.md`

```
python3 scripts/assets/meshy_fetch.py text "low poly wooden crate" --name crate        # MESHY_API_KEY
python3 scripts/assets/decimate.py assets/raw/crate.glb --target 8000 --out-dir assets/out
python3 scripts/checks/mesh_gate.py assets/out/crate.decimated.glb
python3 scripts/assets/upload.py assets/out/crate.decimated.glb --type Model --name "PFS Crate" --source meshy --license "Meshy (customer-owned, Pro+)" --creator-user-id ID --used-in <slug>
python3 scripts/assets/ledger.py validate | list | find <id>
```

---

## Tests

```
python3 -m unittest discover scripts/tests       # rbx_cloud, scorecard, scout pure logic
lune run scripts/test                            # Luau specs under packages/core/tests
```
