# games/build-a-chibi — the figure-factory prototype

A copy of `games/_template` with one new idea: belt items are figure **parts**, and three parts
make a figure. Brief: `docs/launch/build-a-chibi/brief.md`. Decisions and the A-6 exception:
`docs/decisions/ADR-0003-build-a-chibi-style-exception.md`.

State on 2026-11-27: passes `rbx_check` (format, lint, strict typecheck, Lune tests, rojo build,
safety gates) and was played in Studio by the agent, single player, on an unpublished local place:
`docs/checkins/exports/playtest-build-a-chibi-2026-11-27.md`. Not yet played by a person, and
never with two players. Sound added 2026-11-28 from the Creator Store, chosen unheard. Launch package drafts: `docs/launch/build-a-chibi/`.

Characters draw two ways. The mesh kit modelled in Blender (`assets/out/chibi_kit.glb`,
71 pieces, built by `scripts/assets/chibi_kit/build_kit.py`) is uploaded as Model asset
`135806297922225` (owner: Joel's user; row in `assets/ledger.csv`) and
`GameConfig.assets.chibiKit` points at it, so the game draws meshes. If the asset fails to load
the game falls back to the primitive version and BuildHealth says so. Seen in a Studio
playtest on 2026-11-28: all 12 characters, belt parts, two finished figures.

## The loop

1. Parts (Head, Body, Legs) roll onto the shared belt. Each belongs to a character.
2. Buying a part mounts it on the mannequin in your plot. A slot that is already filled refuses
   the purchase before any Coins move.
3. The third part completes a figure, which stands on a pedestal and earns like any template item.
4. Perfect (one character) x3 and a collection-index entry; Duo x1.5; Mashup x1.
5. Finished figures can be stolen from an unlocked plot. Parts on the mannequin cannot.
6. A mounted part can be removed from the HUD panel (tap its chip twice) for half its price.

A rebirth resets cash to `startingCash`, wipes every pedestal and clears the mannequin, so a
player can be left with nothing earning. Four rules keep that from being a dead end:

- The belt always carries a **floor**: one un-mutated part of the cheapest character per slot,
  refilled the moment one is bought. `economy.startingCash` equals three floor parts.
- While nothing is earning and the pocket is empty, a **purchase** is refused if it would leave
  less than the floor price of the slots still empty.
- In the same state, **removing** a part is refused if the half-price refund would leave less
  than the floor price of every slot that would then be empty.
- A backstop: every 5 seconds, a player with nothing earning who holds less than the floor
  price of their empty slots is topped up to exactly that (`stipend ok <n>`). It covers what
  the guards cannot see, such as the only figure being stolen, and it can never lift cash above
  the price of one floor figure.

## What differs from the template

| File | Change |
|---|---|
| `src/shared/Roster.luau` | NEW. The 12 characters and the tier multipliers. Pure data. |
| `src/shared/FigureRules.luau` | NEW. Pure rules: figure keys, tiers, scoring, names, mutation rule, roster validation. |
| `src/shared/FigureCatalog.luau` | NEW. Derives a finished figure's definition from its three parts. |
| `src/server/services/AssemblyService.luau` | NEW. Mannequins, mounting, completion, starter kit, markers. |
| `src/shared/GameConfig.luau` | Roster turned into 36 belt items; `figure` block; `plot.maxSlots = 12`; no paid lucky roll. |
| `src/server/services/GameState.luau` | Profile gains `Workbench` and `Index`; `itemDef` resolves figures; greybox part and figure models. |
| `src/server/services/SpawnService.luau` | Buying a part routes to the mannequin; the belt floor; the no-soft-lock guard. |
| `src/server/services/NameDenylist.luau` | NEW. The word denylist, server-only so the words never replicate. |
| `src/server/services/PlotService.luau` | Plots turned to face the plaza (the template's door opens away from it); pedestals face the door. |
| `src/server/services/IncomeService.luau` | `pocketCount`, for the guard. |
| `src/client/Bootstrap.client.luau` | Runs once (the template's runs twice and doubles every GUI). |
| `src/server/Bootstrap.server.luau` | AssemblyService step; a `roster` BuildHealth check. |
| `AdminHooks`, `HUDController`, `TutorialController` | Wipe clears the mannequin; pocket rows name figures; goal text. |
| `tests/FigureRules.spec.luau` | NEW. Run by `lune run scripts/test`. |
| `src/server/services/FigureArt.luau` | NEW. Draws a slot from kit meshes when the kit is loaded, else from primitives. Looks are data in `Roster.luau`. |
| `src/server/services/ChibiKit.luau` | NEW. Loads the one uploaded kit Model, recovers its scale and facing from marker parts, hands out pieces. |
| `src/server/services/LeaderstatsService.luau` | NEW. Figures, Rebirths, Coins in the player list. |
| `src/client/controllers/BeltMotionController.luau` | NEW. Parts slide down a lane from the dispenser; moving slats. Presentation only. |
| `src/client/controllers/FigureRevealController.luau` | NEW. Tint on mount; banner, tint and burst on completion. |
| `src/client/controllers/WorkbenchController.luau` | NEW. HUD panel: three slot chips, two-tap remove, collection count. |
| `src/shared/Remotes.luau` | `Assembly_Discard` (client intent) and `Assembly_Event` (server push). |

A finished figure is an ordinary owned item with the key `fig:<head>+<body>+<legs>` (character
keys). Nothing about its value is stored; income, price, rarity, name and tier are derived from
the parts every time, so retuning `Roster.luau` retunes every figure already owned.

## Edit points

- Characters, name fragments, themes, multipliers: `src/shared/Roster.luau`. Every name is
  placeholder copy marked `TODO(joel)`; the spec re-checks all 1,728 composed names.
- Everything else: `src/shared/GameConfig.luau`, as in the template.
- A character's look (skin, hair, hat, outfit, shoes, accent): the `look` block in
  `Roster.luau`. Style names are listed above the `Look` type; an unknown name draws nothing.
- New hair, hat, outfit or shoe styles: model the piece in
  `scripts/assets/chibi_kit/build_kit.py` (name it `<S>_<group>_<style>__<role>`) and add the
  primitive fallback in `FigureArt.luau`. Then rebuild and re-upload the kit: see
  `scripts/assets/README.md`.

## Markers added to the regression recipe

| Marker | Means | How to trigger |
|---|---|---|
| `starterkit ok <character> parts=<n>` | one-time starter parts granted | first join on a fresh profile |
| `assembly ok parts=<n> index=<n> figures=<n>` | mannequin restored on load | join |
| `part ok <key> <slot> <n>/3` | a part mounted | buy at a belt pad, or `/pfs give mochi_legs` |
| `figure ok <figKey> <tier> slot<n>` | a figure completed and placed | mount the third part |
| `perfect ok <character> x<mult>` | all three parts matched | `/pfs give echo_head`, `echo_body`, `echo_legs` |
| `incometick ok <before>-><after> +<rate>/s` | the first figure is earning 3 s later | complete a figure |
| `discard ok <key> <slot> refund <n>` | a mounted part was removed | tap a filled chip twice |

`/pfs give fig:mochi+ember+pixel` grants a finished figure directly. `/pfs wipe` also clears the
mannequin and the index.

## Known and open

- The mesh kit loads in a Studio playtest of the dev place (`chibikit ok 71 pieces`). It has
  not been loaded by a live Roblox server, on a phone, or at low graphics quality.
- The kit is owned by Joel's user, as is the dev experience. Published under a group it will
  not load; it would need uploading again to that group and a new id here.
- Rojo only serves this project into place `94751128579398` (`servePlaceIds` in
  `default.project.json`). Add any other place id there before serving into it.
- `scripts/checks/mesh_gate.py` reports the kit as one mesh of 19,020 triangles (a warning).
  It is 80 meshes of at most 1,000. Adding many more pieces would trip the 20,000 fail line
  for the wrong reason.

- A finished figure whose character is later removed from the roster stays as a grey block
  earning nothing until it is stolen or a rebirth clears it. Parts on the mannequin are cleaned
  up on load; owned figures are not. Do not remove a character once profiles exist without a
  migration.
- A mutation on a part that is not the figure's most valuable part is paid for and then ignored
  (the figure keeps its most valuable part's mutation). Untuned.
- Buying a part is three profile updates (spend, stat, mount), safe only while nothing between
  them yields. One update would be sturdier.
- The first character in `Roster.luau` is both the starter kit and the belt floor; BuildHealth
  blocks the build if it stops being the cheapest or `startingCash` stops covering three of it.
- `games/_template` still has the two bugs fixed here (door direction, client boot running
  twice) on this branch; a separate branch, `fix/template-plot-facing-client-boot`, fixes them.
- A part granted for free (admin `give`, the starter kit, a code reward) refunds half its list
  price when removed. The starter kit is worth 24 Coins once per profile; no code grants a part
  today. Do not add a code that grants an expensive part without changing this.
- `StreamingEnabled` is not set (inherited from the template's project file). A figure is 25 to
  36 parts plus base, so 72 full pedestals is about 2,200 to 2,900 parts. Not measured on a
  phone. `BeltMotionController` finds its lanes once at start and would need changing first.
- Looks worth Joel's eye before publishing: the singer (long purple hair, star clip, stage
  jacket, microphone) is the closest to a familiar idol look. The gamer's hair was changed from
  cyan to orange for the same reason.

## Not built yet

Product and pass ids, an odds panel (so no paid lucky roll), a
world event beyond the restock, mesh art if the code-built characters are not enough, and the
store images. Anti-grief defaults, data contracts and the template's own markers are unchanged:
see `games/_template/README.md`.
