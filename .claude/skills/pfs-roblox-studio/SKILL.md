---
name: pfs-roblox-studio
description: Use for any Roblox Studio, Rojo, Studio MCP, Luau build, playtest, QC or hotfix task in this repo. Covers build → sync → playtest → verify on the built-in Studio MCP, the nightly regression recipe, the QC checklist and the dated Learned rules that every past failure feeds.
---

# pfs-roblox-studio

Operate the built-in Roblox Studio MCP (official "Roblox Studio" plugin) against this repo. Read
`CLAUDE.md` and `docs/ARCHITECTURE.md` first. Code on disk is the only source of truth.

## 0. Preconditions (every session)

1. `rokit install` once per machine; `bash scripts/rbx_check.sh` is green on `main`.
2. Studio is open on the target place with Assistant → … → Manage MCP Servers → "Enable Studio as
   MCP server" on. The setting silently turns itself off after Studio updates; re-check it.
3. `/mcp` shows the Roblox Studio server connected. On "unknown tool" errors, re-list the tools:
   names have been renamed once (`run_code` → `execute_luau`, `insert_model` → `insert_asset`).
4. `list_roblox_studios` → copy the `studio_id` whose place name matches `games/<slug>`. Put that
   `studio_id` in every call. Two Studio windows open = double-check; wrong id edits the wrong place.
5. `git status` clean or committed. There is no undo for MCP writes; `/rewind` does not reach Studio.

## 1. Build → sync

- Edit on disk under `games/<slug>/src/**` or `packages/**`. Never edit scripts in Studio.
- `rojo serve games/<slug>/default.project.json` (default port 34872). One serve per machine; a
  second serve on the same port collides and syncs the wrong project.
- In Studio: Rojo plugin → Connect. Verify with `script_read` on a path you just changed; a stale
  read means the plugin is disconnected, not that the file is wrong.
- `multi_edit` is for emergency hotfixes only (ask-gated): one script per call, exact-string
  matches, Edit datamodel. Mirror the same change to disk in the same turn or Rojo will revert it.
- Map/geometry built by code only rebuilds when its root folder is absent. Delete the root in Edit
  mode and replay, or Ctrl+S bakes the current workspace; editing the builder alone does nothing.

## 2. Playtest recipe (manual drive)

```
start_stop_play            -- SOLO play only; wait ~8 s for Bootstrap (BuildHealth attribute appears)
execute_luau datamodel_type="Server"   PFS_TestHook:Invoke(...) for setup and live reads (below)
execute_luau datamodel_type="Client"   real inputs: prompt:InputHoldBegin()/InputHoldEnd(), remotes
character_navigation       -- walk a client's character; speed 1 respects the server's WalkSpeed
get_console_output         -- grep [PFS-MARK] and "error"/"warn"; this is the evidence
screen_capture             -- one per HUD state (phone + desktop viewport when checking UI)
start_stop_play            -- stop; always stop before the next edit
```

- **Live state only through the test hook.** `require(service)` inside `execute_luau` returns a
  fresh copy with no live state. Use
  `game:GetService("ServerStorage").PFS_TestHook:Invoke(name, ...)` → `{ ok, result }` or
  `{ ok = false, err }`. Template hooks (`games/_template/src/server/services/TestHarness.luau`):
  `state(userId)`, `age(userId, hours)`, `give(userId, key)`, `cash(userId, n)`,
  `admin(userId, line)`, `hooks()`. The hook exists in Studio only (core `TestHooks`).
  - With Studio API access ON, `age`, `cash` and `give` write the universe's real DataStore, just
    like `/pfs cash`. `age` cannot be undone. Use them only on a test universe.
- **Two or more players** (theft, defense, mid-carry leave, late-join): `start_stop_play` cannot
  start them. In the main window set the play-mode dropdown left of Play to "Server & Clients",
  set the client count to 2, and press Play (computer-use).
  - `list_roblox_studios` then shows one instance whose focused DataModel is Server, plus one per
    client (focused Client).
  - Map each client with `Players.LocalPlayer`; UserIds are -1, -2, …
  - Late joiner: the **Server** window's Test menu → Add Clients. It adds the configured count
    again.
  - End with the main window's Test → End Session. `start_stop_play false` on a test instance
    does not close the session (it left three Studio processes, ~6 GB, running).
- **A theft needs a non-newbie victim.** A fresh profile only loses currency for 24 h; run
  `age(victimId, 25)` first. Victim and thief need ≥ 2 loaded players for the underdog rule.
- `execute_luau` with `datamodel_type="Edit"` runs in plugin context: no players, no running
  services. Inspect a running server with `"Server"`, the local player with `"Client"`.
- Print then read. A "request timed out" reply from `execute_luau` often ran anyway; recover output
  with `get_console_output` before retrying, or you run the step twice.
- `tostring()` every boolean and nil before concatenating into a print payload.
- `subagent` (`explore` / `playtest`) is beta: 50 turns, daily cap, false passes, cannot do reflex
  tasks, fails at camera tilting and UI role picks. Use it to explore; never as sole evidence.
- Device checks: Studio Device emulator phone preset (`skill` tool: device simulation) + a
  `screen_capture` at 390×844 and 1920×1080. UI that clips at phone width is a FAIL.

## 3. Nightly regression (the `playtester` subagent runs this per live game)

Each step prints `[PFS-MARK] <step> <ok|fail> <detail>`; missing marker = fail.

| Step | Drive | Marker |
|---|---|---|
| join | start play; wait for `BuildHealth` attribute (in Server & Clients the 6 s `join` marker fires before players connect) | `boot ok <health>` |
| first-purchase | hook `cash(id, 100000)`; client walks to the cheapest belt pad and holds its BuyPrompt | `purchase ok <item> <cash_after>` |
| income | wait one `SPAWN_PERIOD`; read `state(id)` / `HUD_State` | `income ok <value>` |
| rebirth | hook `cash` up to `Economy.rebirthCost(rebirths)` (500K for the first), client clicks REBIRTH | `rebirth ok <mult>` |
| theft-cycle | 2 clients. Hook `give(victim, key)` + `age(victim, 25)`; thief `character_navigation` to the victim's slot pad, holds StealPrompt; `state(thief).carrying` set; walks home, holds DeliverPrompt | `theftstart ok` → `theft ok` |
| defense | steal again; victim `character_navigation` to the thief's character | `defense ok <victim> caught <thief>` |
| lock | client clicks LOCK; `state(id).locked`, remaining > 0 | `lock ok <remaining>` |
| mid-action-leave | steal again (cap is 3/victim/24 h), move the victim away, `player:Kick()` the carrier from Server | `leave ok item returned` |
| late-joiner | > 60 s in: Server window Test → Add Clients; `state(new).plotIndex > 0`, client has one of each `PFS_*` GUI, HUD cash, 15 remotes | `latejoin ok` (playtester prints it) |
| data | release + reload profile; assert cash/items/rebirth persisted (test universe DataStores) | `data ok` |
| console | zero `error` lines, warn count ≤ 3 | `console ok <warns>` |
| screenshot | one `screen_capture` per HUD state | file names in the report |

Output: `docs/checkins/exports/regression-<slug>-<date>.md` with markers found/missing, console
excerpt, screenshot list. Any missing marker is a ticket, not a note.

## 4. QC checklist (condensed Forge rubric A–H; H gates ship)

- **A Visual grammar** — palette from GameConfig, not default cyan/magenta/yellow; Lighting block
  set (ClockTime ≠ 12, Ambient/Fog); ≥ 2 named competitor references in the Prototype Brief; themed
  textures beyond `whitePixel.png`; two fonts (display + body) via `Font.fromEnum`; no neon walls.
- **B UI / device** — every button ≥ 44 px on its short axis; text ≥ 14 / 18 (CTA) / 36 (currency);
  `IgnoreGuiInset` handled; `TextScaled` + `UITextSizeConstraint` not fixed `TextSize`;
  `ClipsDescendants` on every panel; one ZIndex ladder owned by `Components`; panels never cover
  the HUD; no hover-only interactions; modals scale under 660 px wide.
- **C First 60 s** — goal + threat visible at 0–3 s, first action by 10 s, first payout by 60 s,
  no tutorial beyond blocking prompts; income/sec visible on the HUD from the first item.
- **D Juice** — number popup on every credit, affordability pulse, 3-layer SFX on big moments,
  rarity reveal flash (≤ 3 flashes/s, no full-screen white), toasts on ≥ 3 event types.
- **E Economy sanity** — `Economy.computeIncome` matches the Brief's table; rebirth cost ladder
  geometric; theft payout ≥ 25 % of the victim slot's income/min so leaving base is worth it;
  leaderstats present; codes/group-perk/offline accrual wired and reachable.
- **F Performance budgets** — ≤ 24 lights and ≤ 16 ParticleEmitters enabled at once per server;
  zero Neon on walls/floors (accents only); meshes ≤ 10K tris (hard fail 20K); drops/items
  despawn ≤ 30 s; no per-frame Players loops; autosave 300 s staggered by UserId; StreamingEnabled.
- **G Data safety** — ProfileStore session lock, `BindToClose` release, migrations versioned;
  `ProcessReceipt` dedup and `PurchaseGranted` only after persist; every remote schema + rate
  limit; `AntiExploit` thresholds live; `PolicyService` gate on paid random.
- **H Release gates** — `rbx_check` green; nightly regression all markers; A-4 greps clean; R15;
  TextChatService; no placeholder IDs (`Id = 0`) in GameConfig; no stale free-model scripts in
  Workspace (they throw on every join); ledger row for every asset; 3–5 custom 16:9 thumbnails
  exist before the Friday soft-launch.

## 5. Hotfix path (live title)

1. Reproduce with the recipe in §2 against the published place version in a test universe.
2. Fix on disk → `rbx_check` → `python scripts/rbx_cloud.py publish --game <slug> --mode published`
   → `restart` with bleed-off. Never `multi_edit` a live place without the disk mirror.
3. Append the Learned rule below.

## Learned rules (append one dated line per failure; newest last)

- 2026-05 (LALB): `execute_luau`/`run_code` runs in Edit context during a playtest; use `datamodel_type="Server"` to see live players, because Edit has none.
- 2026-05 (LALB): print markers then `get_console_output`; a "timed out" MCP reply often still ran, because the bridge times out before Studio replies.
- 2026-05 (LALB): `tostring()` booleans before `..`/`table.concat` in print payloads, because Luau throws on boolean concat.
- 2026-05 (LALB): run exactly one MCP bridge/serve per machine; two processes on one port silently target the wrong instance.
- 2026-05 (LALB): a code-built map rebuilds only when its root folder is absent; delete the root and replay, because the builder guards against overwriting hand edits.
- 2026-05 (LALB): rotated `Shape=Cylinder` uses X as length and min(Y,Z) as diameter; a `(D,1,D)` size is a 1-stud pole and players fall through, so raycast down from every spawn/launch pad.
- 2026-05 (LALB): stale free-model packs in Workspace throw on every server start (`Mesh is not a valid member`, unapproved `rbxasset://` sounds); strip them before publish, because every join logs errors and moderation reads them.
- 2026-05 (LALB): never reuse one audio ID for several events; each rarity needs its own reveal stinger, because players hear tiers before they read them.
- 2026-05 (LALB): displayed odds must be the real roll path's odds and reachable from every purchase card; a leaked ~142 % table is a paid-random compliance risk.
- 2026-05 (LALB): placeholder `Id = 0` passes/products/badges silently no-op; BuildHealth must flag them, because a quiet shop is a zero-revenue launch.
- 2026-05 (LALB): stagger autosave by `UserId % interval`, because a synchronized herd trips DataStore budgets on 6-player servers.
- 2026-05 (Forge): pre-create every remote at server boot and connect client listeners before firing requests; the first `FireClient` into an unconnected client is dropped and the loading screen never dismisses (Bug 9).
- 2026-05 (Forge): loading screens need a 25 s safety dismiss, because a server fault must not strand the player on a splash.
- 2026-05 (Forge): set `TextChatService.ChatVersion = TextChatService` in the project json, because the default is the deprecated legacy chat (Bug 10).
- 2026-05 (Forge): assets referenced in code must be mounted by the project json (`$path`), never "drag into Studio later"; the manual step never happens (Bug 11).
- 2026-05 (Forge): build `.rbxl` not `.rbxlx`; XML bloats 30× once models are mounted.
- 2026-05 (Forge): default cyan/magenta/yellow, `ClockTime=12`, single font and bare Frames are the four tells of agent slop; the Brief must name competitor references and a palette.
- 2026-05 (Forge): the theme verb needs its own service (throw/kick/launch), not a renamed TAP button, because a renamed button is an empty shell.
- 2026-05 (Forge): one `ProcessReceipt` per place, owned by `Monetization`; a second handler steals receipts.
- 2026-03 (CaptureClash): 254 Neon parts + golden-hour lighting + bloom = unplayable glare; Neon is for ≤ 1 % of parts, never floors or walls.
- 2026-03 (CaptureClash): 125 lights and 48 emitters all enabled at boot caused the lag; cap per-server lights/emitters and enable by distance from the start, not after 15 s of bad FPS.
- 2026-03 (CaptureClash): fixed `TextSize` and fixed-pixel panels overflow on phones; use `TextScaled` + size constraints and `ClipsDescendants`, with one ZIndex ladder.
- 2026-03 (CaptureClash): enemy/wild spawns must exclude the hub radius; a zone centred on spawn puts hostiles in the lobby.
- 2026-03 (CaptureClash): a hover-FX pass that scans buttons once at boot misses dynamically created ones; wire FX inside the component factory.
- 2026-03 (CaptureClash): sound hooks that no controller calls are silence; the Audio module must be invoked from the component layer, not left for "later".
- 2026-11 (research): `Playtest Agent` returns false passes and aborts at 50 turns; it is exploration, not evidence.
- 2026-11 (research): `SetAsync` where `UpdateAsync` is needed and a missing RemoteEvent were the two most common agent bugs in public write-ups; `DataService` and `Net` exist so neither can happen here.
- 2026-11 (review): never trust client `WalkSpeed` or `HumanoidRootPart.Position` for gameplay rules; re-assert speed server-side while it matters and judge movement/distance from `AntiExploit.watchMovement` history (`wasNear`, `speedExceeded`), because a one-line exploit sets WalkSpeed 100 or teleports for one frame (P0-1, P1-3).
- 2026-11 (review): every anti-grief branch must write the same bookkeeping (TheftLog, LastStoleAt, cooldown, cap) as the main branch and take flat, capped amounts, because an early `return` before the log let a newbie be drained to zero in two minutes (P0-2).
- 2026-11 (review): apply a paid or code reward and stamp its receipt/code in ONE `DataService.update` (`applyGrant` / `applyReward`, no yields inside), confirm only `granted == true` in LastSavedData, and never forget a receipt after success, because a save between "record" and "grant" lost purchases and a forget after a successful grant double-granted (P0-3, P1-11).
- 2026-11 (review): a coroutine mutex must hand the lock directly to the next waiter and wake every waiter on close, because releasing then spawning leaves a window for a fresh caller and dropping the queue leaks suspended threads (P1-1).
- 2026-11 (review): offline accrual pays from the base rate (slots × rebirth × passes), never a cached live rate, because a rate cached during an event keeps paying the event bonus for 8 h (P1-2).
- 2026-11 (review): a check-then-act that yields between the check and the write (rebirth spend → wipe, steal deny → remove, belt read → spend) must re-check inside the writing update or claim the resource synchronously first, because another handler runs in the yield (P1-4, P1-6, P1-12).
- 2026-11 (review): carried/in-flight state must be flushed to a profile in `DataService.beforeRelease`, not `PlayerRemoving`, and a "return to owner" that cannot place must fall back to the pocket, because PlayerRemoving runs after EndSession and a full plot silently destroyed items (P1-5).
- 2026-11 (review): HUD/state providers run before the profile loads; guard every `data(player)` instead of casting, because a nil cast threw twice a second per joining player (P1-7).
- 2026-11 (review): derive timed state from one clock (`Appointment.syncedNow()` vs stored `endsAt`) and keep `task.delay` threads cosmetic and re-validated, because two clocks let a clock step skip the lock cooldown (P1-8).
- 2026-11 (review): send one-shot join snapshots from `Net.onClientReady`, never a fixed `task.delay` after PlayerAdded, because a slow client connects its listener after the single fire and shows an empty board until the next broadcast (P1-9).
- 2026-11 (review): one owner per Humanoid property (`GameState.applyWalkSpeed` from `BaseWalkSpeed` + carry state), because two services writing WalkSpeed let the Speed Coil undo the carry slowdown (P1-10).
- 2026-11 (verify): a movement check must start its evidence when the gameplay state starts: seed the carry history with the pickup position and time, and back it with a sampling-independent minimum-travel-time check (`Movement.reachable` from `carry.fromPos`/`startedAt`), because an empty ring at steal time let "Steal, teleport home next frame" pass with zero samples in between (P0-1 #1).
- 2026-11 (verify): a horizontal-only speed check needs its own vertical rules: do touch/tag tests on X/Z with a vertical allowance (`Movement.touching`) and drop sustained hovering (`Movement.hoverCheck`), because a carrier 10 studs up at legal speed could never be tagged (P0-1 #2).
- 2026-11 (verify): anything that punishes on server-sampled speed must be tested against replication stalls; use ~1 s windows, two consecutive over-limit windows and stall credit (`since` stamps), because a stale first sample turned a 0.25–1 s honest stall into a drop and 10 flag points (P0-1 #3).
- 2026-11 (verify): after any movement flag, and during every teleport/respawn grace window, position-history checks must fail (`suspectUntil`, end-of-grace anchor check), because wiping the history on respawn or ignoring a flag made "teleport, wait 0.5 s, fire" pass `wasNear` (P0-1 #4).
- 2026-11 (verify): size a punishment tolerance against the slowest legitimate opponent, not only the player's own intended speed, because 1.5 × a Speed Coil carry speed was faster than an un-coiled victim (carrier tolerance is 1.2).
- 2026-11 (verify): the server cannot see a client's `Humanoid.WalkSpeed` write, so a server "re-assert" that compares its own value never fires; do not claim it as a defence, and judge only server-sampled positions (supersedes the earlier "re-assert speed server-side" wording).
- 2026-11 (verify): never acknowledge a receipt for an unknown product id unless the id is on the explicit `monetization.retiredProductIds` list, because a rollout or a typo would otherwise silently eat a real purchase (P0-3 P2).
- 2026-11 (verify): a non-re-entrant lock must error on a same-thread nested acquire (`Mutex.holder`, `DataService.update` guard), because a nested `DataService.update` from an `applyGrant` would deadlock that player's lock and with it `beforeRelease` and `EndSession`.
- 2026-11 (_template): never ship `"servePlaceIds": []`; omit the key until the place exists, then list its id, because Rojo reads an empty list as "no place allowed" and refused the only Studio place, so nothing ever synced.
- 2026-11 (_template): the Rojo plugin needs Studio's Script Injection permission (Plugins → Manage Plugins → Rojo); granting it is Joel's call, because a denied grant fails the whole initial sync with "denied script injection permission" and applies nothing.
- 2026-11 (_template): `execute_luau` on Server gets its own require cache, so `require(service)` returns a fresh copy with no live state (`GameState.allRuntimes()` = 0 with a player in game); read and set up live state through `ServerStorage.PFS_TestHook` (core `TestHooks`, Studio only) and drive gameplay through client inputs, because direct service calls silently test nothing.
- 2026-11 (_template): with `emitLegacyScripts: false` a `*.client.luau` under StarterPlayerScripts becomes a `RunContext=Client` Script that runs twice, because the original and the PlayerScripts copy both execute (duplicate GUIs, duplicate `PFS_Ready` → AntiExploit flag on every join); keep `"emitLegacyScripts": true` in every game project (ARCHITECTURE §2 mapping).
- 2026-11 (_template): `rbx_check` (sh and ps1) now includes `games/_*` automatically when no non-template game exists, because the old default skipped them and built, type-checked and R15-gated no game at all.
- 2026-11 (_template): `start_stop_play` always starts solo Play, whatever the play-mode dropdown says; start "Server & Clients" with the UI Play button, because the MCP has no multi-client start.
- 2026-11 (_template): end a Server & Clients session with the main window's Test → End Session, because `start_stop_play false` on the test server's id answered "Game Stopped" and left the server and both clients running (~6 GB).
- 2026-11 (_template): Add Clients is only enabled in the Server window's Test menu and adds the configured client count again, so expect two late joiners when the count is 2.
- 2026-11 (_template): setting `TextWrapped = false` after `TextScaled = true` silently turns TextScaled off; the UI kit fits text explicitly instead (Button steps `TextSize` down until `TextFits`), because the code said TextScaled and the runtime read false.
- 2026-11 (_template): `Responsive.onChanged` fires only on a device-CLASS change; size-based layout uses `Responsive.onResize` and re-fits on open, because the camera viewport is ~0×0 at join and the shop modal stuck at its 200×160 floor.
- 2026-11 (_template): cancel a button's running color tween whenever its enabled state changes, because a release tween still running after `setEnabled(false)` left a disabled button in its variant color with grey text.
- 2026-11 (_template): under the Device Simulator, `user_mouse_input` with `instance_path` lands offset by the device's safe-area inset (iPhone 17 Pro: −62, −20); click with explicit x/y = AbsolutePosition center + inset, because the instance_path click missed MENU and the touch arrived 62 px left.
- 2026-11 (_template): code-built plots treat local +Z as the front, so their CFrame looks AWAY from the plaza (`CFrame.lookAt` points −Z at its target), because `lookAt(center, origin)` mirrored every plot and put the door on the far side.
