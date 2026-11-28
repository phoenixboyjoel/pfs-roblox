---
name: pfs-roblox-studio
description: Use for any Roblox Studio, Rojo, Studio MCP, Luau build, playtest, QC or hotfix task in this repo. Covers build → sync → playtest → verify on the built-in Studio MCP, the nightly regression recipe, the QC checklist and the dated Learned rules that every past failure feeds.
---

# pfs-roblox-studio

Operate the built-in Roblox Studio MCP (official "Roblox Studio" plugin) against this repo. Read
`AGENTS.md` and `docs/ARCHITECTURE.md` first. Code on disk is the only source of truth.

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
start_stop_play            -- start; wait ~3 s for Bootstrap (BuildHealth attribute appears)
execute_luau datamodel_type="Server"   print("[PFS-MARK] boot ok", ServerScriptService:GetAttribute("BuildHealth"))
execute_luau datamodel_type="Server"   -- drive services directly; print one [PFS-MARK] per step
character_navigation / user_keyboard_input / user_mouse_input   -- only for client-side flows
get_console_output         -- grep [PFS-MARK] and "error"/"warn"; this is the evidence
screen_capture             -- one per HUD state (phone + desktop viewport when checking UI)
start_stop_play            -- stop; always stop before the next edit
```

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
| join | start play; wait for `BuildHealth` attribute | `boot ok <health>` |
| first-purchase | `execute_luau` Server: give cash via Admin, call ShopService buy for the cheapest spawn item | `purchase ok <item> <cash_after>` |
| income | wait one `SPAWN_PERIOD`; read income/sec from profile | `income ok <value>` |
| rebirth | set cash to `Economy.rebirthCost(1)`, call RebirthService | `rebirth ok <mult>` |
| theft-cycle | second client or server-side simulated thief: lock down → pick up → carrier slowed → deliver | `theft ok` / `defense ok` |
| lock | assert `Appointment.countdown` remaining > 0 after lock | `lock ok <remaining>` |
| mid-action-leave | kick the carrier mid-carry (`player:Kick()` in Server); assert item returned/dropped, no error | `leave ok` |
| late-joiner | add a second player after 60 s; assert plot assigned, HUD populated, remotes present | `latejoin ok` |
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
- 2026-11 (build-a-chibi): never yield in a `Start()` on a call that can hang; `MessagingService:SubscribeAsync` never returns in an unpublished local place, and because Bootstrap runs every Start in sequence, core `LiveOps.Start` left PlotService and every game service unstarted (no plot, empty belt, no boot marker). Subscribe inside `task.spawn`.
- 2026-11 (build-a-chibi): with `emitLegacyScripts: false` a `*.client.luau` under StarterPlayerScripts is a RunContext=Client Script and runs twice (in place and in the PlayerScripts copy), because every ScreenGui existed twice and every remote had two listeners; guard the client Bootstrap with `if not script:IsDescendantOf(Players) then return end`. `games/_template` still has this bug.
- 2026-11 (build-a-chibi): `CFrame.lookAt` points local -Z at the target, so a plot built with its door at local +Z opens AWAY from the plaza (door measured 100 studs from the centre, plot centre 78); multiply by `CFrame.Angles(0, math.pi, 0)` and measure distances in a playtest, because two code reviews could only guess. `games/_template` still has this bug.
- 2026-11 (build-a-chibi): `execute_luau` has its own module cache, so `require(ClientNet)` there is a different instance and `ClientNet.event(...)` errors; fire the raw instance under `ReplicatedStorage.Remotes` and read markers with `LogService:GetLogHistory()` on the Server datamodel instead of the full `get_console_output`.
- 2026-11 (build-a-chibi): a reset that returns a player to a fixed cash amount (rebirth) needs a guard at every spend that could strand them below the cheapest way back to income, because a boot-time "startingCash covers the cheapest figure" check only proves the best-case path.
- 2026-11 (studio-setup): install the Rojo plugin only with `rojo plugin install` from this repo after every rokit Rojo bump, and keep no Creator Store Rojo copy, because a stale 7.6.1 managed plugin sat beside a self-updating Creator Store 7.7.1 copy with two-way sync on and both loaded (one `rbxassetid://203785492` warning per Rojo copy at every start).
- 2026-11 (build-a-chibi): MCP Permissions (Assistant ⋯ → Settings → MCP Permissions) are greyed out with "Save to Roblox to manage MCP permissions" on an unpublished local place, and `open_cloud_invoke` cannot get a token there; save the place to Roblox first (Joel's step) or use an Open Cloud key with `scripts/assets/upload.py`, because per-place permissions need a place id.
- 2026-11 (build-a-chibi): `servePlaceIds: []` in a game's `default.project.json` makes the Rojo plugin refuse every saved place ("project is set to only be used with a specific list of places"); add the game's own dev place id once the place is saved to Roblox, because the template ships the list empty and it is not the same as leaving the key out.
- 2026-11 (build-a-chibi): open the Rojo plugin's Settings and check Two-Way Sync is off before Connect, because it was on in Studio while other MCP clients were attached to the same Studio, and any edit made there would have been written over the files on disk.
- 2026-11 (build-a-chibi): do not use computer-use `open_application` to focus Studio, because it starts a second Studio on the start page; bring the existing window forward by process id (`WScript.Shell.AppActivate`) and close the Assistant Settings dialog first, since it swallows clicks meant for the Rojo panel.
- 2026-11 (build-a-chibi): a glTF Model uploaded through Open Cloud arrives as one MeshPart per mesh inside a `<name>_Node` Model, names intact, 1 unit = 1 stud, turned so Blender -Y (front) is Roblox -Z; search descendants and match names by prefix, because the wrapper Models change the tree but not the names.
