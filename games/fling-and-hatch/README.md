# games/fling-and-hatch — throw-to-acquire on the steal / base / lock loop

Prototype on branch `proto/fling-and-hatch`. Design, review history and open owner decisions:
`docs/launch/fling-and-hatch/brief.md` (revision 4a). Copied from `games/_template`; the conveyor
belt is replaced by the fling. Everything is procedural code: zero binary assets.

## Loop

Buy an egg at the Launch Pad → turn the camera to aim across the valley (a strip on the ground
shows the line) → fling → the egg flies a fixed distance and sweeps up the motes on its line,
each raising a capped luck multiplier → it lands, shows the real "1 in N", and the critter goes
straight to your burrow. Lock, steal and rebirth are the template's.

Your burrow keeps your best: a hatch takes a free slot; with none free it takes the weakest
slot if it out-earns it (the displaced critter moves to the pocket, or is released if the
pocket is full); if it beats nothing it is released for `fling.consolationFraction` of the
egg's price. Theft delivery and pocket placement use the same rule in a full burrow.

## What differs from the template

| File | Change |
|---|---|
| `src/server/services/FlingService.luau` | new: pad, valley, mote field, the fling, settlement at landing, banking on leave, `/pfs fling` drive |
| `src/server/services/IncomeService.luau` | `placeBestInData` / `afterPlacedBest` / `giveBest` (keep-your-best); `placeFromPocket` falls back to it |
| `src/server/services/TheftService.luau` | `deliver` falls back to keep-your-best when no slot is free |
| `src/server/services/RebirthService.luau` | rebirth refused while an egg is in the air |
| `src/server/services/SpawnService.luau` | belt removed; keeps `rollItem`, `give`, `giveInData`, `luckyRollInData`, the `Place` remote and the 5-minute appointment (`onRestock`) |
| `src/server/services/LeaderstatsService.luau` | new: player-list columns |
| `src/server/services/AdminHooks.luau` | `/pfs spawnitem` removed; `/pfs fling [egg]` added; `/pfs restock` grants the Golden charge |
| `src/server/services/GameState.luau` | runtime flag `eggInFlight` |
| `src/client/controllers/FlingController.luau` | new: aim strip, flight, reveal (replaces `SpawnRevealController`) |
| `src/shared/Remotes.luau` | `Buy` → `Fling(eggIndex, aim)`; `Spawn_Reveal` → `Fling_Result` |
| `src/shared/GameConfig.luau` | `eggs` (three non-overlapping bands) and `fling` (range, motes, luck, consolation); `spawn` keeps only `restockSeconds` |
| `packages/core/src/shared/FlingMath.luau` | new pure module + `packages/core/tests/FlingMath.spec.luau` (a core change) |

## Markers (`[PFS-MARK]`)

| Marker | When |
|---|---|
| `purchase ok <egg> <cash_after>` | first egg bought this session |
| `hatch ok <item> <slot\|swap\|none>` | a hatch was settled at landing |
| `place ok <item> slot<n>` | first hatch that took a slot this session |
| `leavebank ok <item>` | a leaver's in-flight hatch was banked into their save |
| `leaderstats ok <player>` | first leaderstats folder built |

The template's other markers (`boot`, `join`, lock, theft, rebirth) are unchanged. The
regression's two changed drive steps are in `.claude/skills/pfs-roblox-studio/SKILL.md` §3.

## Run

```bash
bash scripts/rbx_check.sh --game fling-and-hatch
rojo serve games/fling-and-hatch/default.project.json
```

Never played in Studio as of 2026-11-28. See the brief's "Not verified".
