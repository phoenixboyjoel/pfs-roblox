# games/build-a-chibi — the figure-factory prototype

A copy of `games/_template` with one new idea: belt items are figure **parts**, and three parts
make a figure. Brief: `docs/launch/build-a-chibi/brief.md`. Decisions and the A-6 exception:
`docs/decisions/ADR-0003-build-a-chibi-style-exception.md`.

State on 2026-11-27: passes `rbx_check` (format, lint, strict typecheck, Lune tests, rojo build,
safety gates) and was played in Studio by the agent, single player, on an unpublished local place:
`docs/checkins/exports/playtest-build-a-chibi-2026-11-27.md`. Greybox art only. Not yet played by
a person, and never with two players.

## The loop

1. Parts (Head, Body, Legs) roll onto the shared belt. Each belongs to a character.
2. Buying a part mounts it on the mannequin in your plot. A slot that is already filled refuses
   the purchase before any Coins move.
3. The third part completes a figure, which stands on a pedestal and earns like any template item.
4. Perfect (one character) x3 and a collection-index entry; Duo x1.5; Mashup x1.
5. Finished figures can be stolen from an unlocked plot. Parts on the mannequin cannot.

Two rules keep a player from getting stuck. The belt always carries a **floor**: one un-mutated
part of the cheapest character per slot (refilled the moment one is bought), and
`economy.startingCash` equals three floor parts. And while nothing is earning and the pocket is
empty, a purchase is refused if it would leave less than the floor price of the slots still
empty. A rebirth resets cash to `startingCash` and wipes every pedestal, so both matter.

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

A finished figure is an ordinary owned item with the key `fig:<head>+<body>+<legs>` (character
keys). Nothing about its value is stored; income, price, rarity, name and tier are derived from
the parts every time, so retuning `Roster.luau` retunes every figure already owned.

## Edit points

- Characters, name fragments, themes, multipliers: `src/shared/Roster.luau`. Every name is
  placeholder copy marked `TODO(joel)`; the spec re-checks all 1,728 composed names.
- Everything else: `src/shared/GameConfig.luau`, as in the template.
- Real art: replace `pieceHead`, `pieceBody` and `pieceLegs` in `GameState.luau`.

## Markers added to the regression recipe

| Marker | Means | How to trigger |
|---|---|---|
| `starterkit ok <character> parts=<n>` | one-time starter parts granted | first join on a fresh profile |
| `assembly ok parts=<n> index=<n> figures=<n>` | mannequin restored on load | join |
| `part ok <key> <slot> <n>/3` | a part mounted | buy at a belt pad, or `/pfs give mochi_legs` |
| `figure ok <figKey> <tier> slot<n>` | a figure completed and placed | mount the third part |
| `perfect ok <character> x<mult>` | all three parts matched | `/pfs give echo_head`, `echo_body`, `echo_legs` |
| `incometick ok <before>-><after> +<rate>/s` | the first figure is earning 3 s later | complete a figure |

`/pfs give fig:mochi+ember+pixel` grants a finished figure directly. `/pfs wipe` also clears the
mannequin and the index.

## Known and open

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
- `games/_template` still has the two bugs fixed here (door direction, client boot running twice).

## Not built yet

Moving belt presentation, completion reveal, HUD workbench chips, a discard button for a mounted
part, leaderstats, real art, store assets. Anti-grief defaults, data contracts and the template's
own markers are unchanged: see `games/_template/README.md`.
