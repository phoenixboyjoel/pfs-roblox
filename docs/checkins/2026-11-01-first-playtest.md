# First Studio playtest — `_template` — 2026-11-01

**Summary**
1. What changed: Rojo now syncs the template into Studio (empty `servePlaceIds` removed, `f8e80d4`), and the first full regression ran: **FAIL**, 5 of 10 marker steps pass on the real game path.
2. What the agent decided: served from the worktree on port 34873 instead of killing the hand-started 34872 serve; counted unrunnable and mock-only steps as `fail`, never `ok`.
3. What needs Joel: close the old Rojo serve on 34872; decide whether to enable Studio API access on the test universe so the data step can run against real DataStores (T10). No OG item, no P0.

## Setup

| | |
|---|---|
| Studio | studio_id `35a209fc-853f-4b91-8bc6-a240ae9f2286`, place "experinece1" (placeId 107570691886020), Team Create |
| Code | branch `claude/studio-regression-playtest-cff4b0` @ `f8e80d4` = `main` (`b120fa0`) + the `servePlaceIds` fix |
| Rojo | 7.7.1, `games/_template/default.project.json`, port 34873, connected; 73 scripts synced, `Mark` source matches disk |
| Driver | `playtester` subagent, Studio MCP, single client, desktop viewport 1126×764 |
| `rbx_check --include-templates` | PASS (stylua, selene, luau-lsp core+ui+_template, 155 Lune tests, rojo build, safety and mesh gates) |

Rojo had never connected. Two blockers, in order:
1. `"servePlaceIds": []` in the template project. Rojo reads an empty list as "no place allowed" and refused place 107570691886020. Fixed in `f8e80d4`; the template README now says to list `[<placeId>]` after publish.
2. Studio had denied the Rojo plugin **Script Injection**, so the initial sync failed atomically. Joel granted it in Plugins → Manage Plugins.

## Regression result — FAIL

| Step | Driven by | Marker (verbatim) | Mode |
|---|---|---|---|
| join / boot | start play | `boot ok PLAYTEST READY` · `join ok 1 players, 15 remotes` | real |
| first-purchase | `Admin_Command "cash 100000"`, walk to `Conveyor.Belt4`, BuyPrompt | `purchase ok button_beetle 99.9K` · `place ok button_beetle slot1` | real |
| income | one 20 s spawn period, read `HUD_State` | `income ok 3` (cash +60.5 in 19.8 s, expected 59.4) | real |
| rebirth | admin cash to 500,160, HUD REBIRTH | `rebirth ok x1.5` | real |
| theft-cycle / defense | — | `theft fail not run` · `defense fail not run` | not run |
| lock | HUD LOCK, then `lock 3` for the alarm | `lock ok 01:09 remaining` · `lockexpired ok` | real |
| mid-action-leave | — | `leave fail not run` | not run |
| late-joiner | — | `latejoin fail not run` | not run |
| data | set rebirths=1 and items=1, stop play, start play | `data ok … loads=1` on load; `data fail not persisted … (ProfileStore mock, Studio API access off)` | real, mock store |
| console | LogService, post-play lines only | `console fail session1 errors=13 warns=21` | real |
| screenshots | 5 captures, desktop only | listed below | partial |

Why three steps could not run: Studio MCP drives one client, and `execute_luau` on the Server datamodel gets its **own require cache**. Requiring a service returns a fresh copy with no live state. I reproduced this myself: 1 player in the server and Plot1 owned, but `GameState.allRuntimes()` returned 0. So TheftService, a mid-carry kick and a second player cannot be driven the way SKILL.md §3 describes (T2).

### Follow-up run (same day, after T2): the four missing steps pass

Setup: Server & Clients with 2 clients, started from Studio's UI. The MCP sees one Server instance and one instance per client. A Studio-only `ServerStorage.PFS_TestHook` handled setup and live reads (core `TestHooks` `3761802`, template `TestHarness` `456b2e5`). Gameplay used real client inputs: `character_navigation`, then `StealPrompt` / `DeliverPrompt` via `InputHoldBegin`/`InputHoldEnd`.

| Step | Driven by | Marker (verbatim, server console) | Mode |
|---|---|---|---|
| theft-cycle | hook `give(-2, button_beetle)` + `age(-2, 25)`; Player1 walks to Plot2 Slot1, holds StealPrompt; walks home at the server-set 9.6 WalkSpeed; DeliverPrompt | `theftstart ok button_beetle from plot2` · `theft ok button_beetle slot1` | real, 2 clients |
| defense | steal again; Player2 walks into Player1 | `defense ok Player2 caught Player1` (item back in Player2's Slot1) | real |
| mid-action-leave | steal a third time (`thefts24h` 2 → 3), victim moved away, `Player1:Kick()` from Server | `leave ok item returned` (item back in Slot1) | real |
| late-joiner | > 60 s in, Server window Test → Add Clients | `latejoin ok Player3 plot1` (Plot1, freed by the kick, reassigned; client has 6 `PFS_*` GUIs ×1, HUD cash 50, 15 remotes, ClientBootstrap ×1) | real |

Combined with the first run, 9 of 10 marker steps have now passed on real paths. Still open:
- **data:** mock store only (T10).
- **console:** the 13 Studio API-access errors.

Neither run covered every step in one session, so this is not yet a single green nightly.

**Console (post-play, session 1).**
- All 13 errors are Studio API-access denials: 1 is ProfileStore's `SetAsync` probe; 12 are the `PFS_LB_Cash` leaderboard's `UpdateAsync` / `GetSortedAsync`, about every 60 s.
- The 21 warns are: placeholder product ids and `groupId 0` (expected in the template), the leaderboard failures, `rbxassetid://203785492` failing ×5 (T9), and Roblox's double-run warning for the client `Bootstrap` (T1).
- One info-level line matters: every join raises `[PFS][AntiExploit] flag {reason="net:PFS_Ready:rate", score=4}` against the real player.
- The edit-session lines from the failed Rojo connects were excluded.

**Screenshots** (desktop 1126×764; images 1592×1080; session artifacts, not in git):
- ScreenCapture_1: idle HUD.
- ScreenCapture_2: rebirth toast. There is no rebirth modal.
- ScreenCapture_3: base locked, 00:59.
- ScreenCapture_4: lock-expiry alarm toast.
- ScreenCapture_5: shop open, cards clipped.

All are saved under `~/.claude/projects/C--PFS-projects-pfs-roblox--claude-worktrees-studio-regression-playtest-cff4b0/e8ddc073-…/tool-results/`. No phone capture was taken.

## Tickets (every missing marker is a ticket)

| # | Pri | Finding | Evidence |
|---|---|---|---|
| T1 | ~~P1~~ fixed `ed80f74` | Client `Bootstrap` runs twice. Effects: two copies of every PFS GUI, and a duplicate `PFS_Ready` that flags the real player in AntiExploit on every join. **Fixed:** `emitLegacyScripts: true`. A re-run in Studio showed ClientBootstrap started ×1, no RunContext warning, one copy of each `PFS_*` GUI, and 0 AntiExploit flags. | `default.project.json:3` `emitLegacyScripts: false` makes `Bootstrap.client.luau` a `RunContext=Client` Script under StarterPlayerScripts; Roblox warns it "will run multiple times"; `[PFS][ClientBootstrap] started` printed twice (seen in my own console read) |
| T2 | ~~P1~~ fixed `3761802` `456b2e5` `bfbef57` | The regression cannot cover theft, defense, mid-carry leave or late-join. It needs a Studio-only test hook inside the game's own VM, or a multi-client local-server run. **Fixed:** `PFS_TestHook` plus a Server & Clients session; all four steps pass (follow-up run above). The recipe and playtester procedure are updated. | require-cache reproduction above; SKILL §3 "call ShopService buy" from Server cannot work |
| T3 | ~~P2~~ fixed `d2440a0` | The plot door faces away from the plaza. **Fixed:** the plot CFrame now looks away from the origin, and slot attachments turn 180° so creatures face the door. In Studio: door x=100 → 56, creatures face the plaza. | `PlotService.luau:117` aims the plot's −Z at the origin; `:163` places the door at +Z (Plot1 door at x=100, floor centre x=78) |
| T4 | ~~P2~~ fixed `2dd3274` | The shop modal is clipped at desktop 1126×764: card text cut to "G…", buy buttons cut off. QC-B fail; phone is untested and is likely worse. **Root cause:** the modal fit itself at join (viewport ~0×0) and stuck at its 200×160 floor. **Fixed:** `Responsive.onResize`, and Modal re-fits on open. In Studio: 760×520 on desktop, 718×283 on iPhone 17 Pro, no truncation. | ScreenCapture_5 |
| T5 | ~~P2~~ fixed `4bef195` | HUD labels: "LOCK…" truncated in a 104×44 button; "REBIRTH 2" and "LOCKED" are low-contrast. **Root causes:** fixed TextSize with truncation; a release colour tween landing after the disabled look. **Fixed:** shrink-to-fit text and cancelled tweens. In Studio: "LOCK 01:00" fits at 15, and LOCKED is grey on grey. On iPhone 17 Pro with the action bar open, all six buttons are 104×44 at size 14 and fit. | ScreenCapture_1–5 |
| T6 | P3 | Rebirth has no confirmation. One click spent 500K and wiped every slot. | `HUDController.luau:275-278` fires `Rebirth` straight from the button |
| T7 | P3 | BuildHealth cannot read `GameSettingsAvatar`, so the R15 gate is blind at runtime. | BuildHealth WARN "lacking capability RobloxScript" |
| T8 | P3 | `Players.MaxPlayers` is 60 in the place, but the project sets 6. The Rojo sync did not apply it, so the README's "also set it in the project json" holds for `rojo build` only. | BuildHealth WARN `Players.MaxPlayers 60 != serverSize 6` |
| T9 | P3 | `rbxassetid://203785492` fails ("asset type does not match"). It is not referenced in the repo, so it comes from place content outside Rojo's tree. | grep: no match; fails in edit and play |
| T10 | P3 | Real persistence is untested. It needs "Enable Studio Access to API Services" on a test universe (Joel's settings change), or a Console gate that discounts `StudioAccessToApisNotAllowed` while access is off. | data and console steps above |
| T11 | ~~P3~~ fixed `eadb00c` | Plain `rbx_check` skips `games/_*`, so the only game in the repo is never built or type-checked by default. **Fixed:** both scripts auto-include templates when no non-template game exists. | `rbx_check.sh:80-82`; summary said `SKIP rojo build — no games` |
| T12 | ~~doc~~ fixed `bfbef57` | SKILL §3 table: the first rebirth costs `rebirthCost(0)` = 500K, not `rebirthCost(1)`, and the Server-driven steps need rewriting for T2. | marker run |
| T13 | ~~P2~~ fixed `969857b` | The R15-only safety gate misses `"GameSettingsAvatar": "PlayerChoice"`: it matches a literal `"R6"` or an `AvatarType` key, but the template uses `GameSettingsAvatar`. Not exploited today, since the value is `R15`. | `scripts/checks/safety_gate.py:269`; flagged by `luau-reviewer` on `f8e80d4` (PASS, 0 blocking) |
| T14 | P3 | In a Server & Clients session the `join` marker reads `join ok 0 players`. It fires on a fixed 6 s timer after Bootstrap, before any client connects, so it proves nothing about joins there. | follow-up run server console |

## Not verified

- Theft, defense, mid-carry leave, late-joiner, real DataStore persistence, the phone viewport, and Robux/code purchase flows.
- I re-read only session 2's console myself (boot, join, data, shop, the fail markers, the double Bootstrap, the AntiExploit flag). The session-1 lines for purchase, income, rebirth and lock are quoted from the playtester's report: Studio replaced that log when session 2 started. Screenshots 2–5 corroborate the rebirth and lock steps visually.
- Error and warn counts come from the playtester's LogService read; I checked their types, not the totals.
- The Team Create place now holds the synced template, and Rojo is still connected. The 34872 serve started from Windows Terminal is still running.
