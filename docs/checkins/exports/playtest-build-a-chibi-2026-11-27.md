# Playtest record — build-a-chibi — 2026-11-27

Driven by the agent through the Studio MCP on `build/build-a-chibi.rbxl` (an unpublished local
place, one player, Studio's signed-in account). Three play sessions. This is not the nightly
regression: steps that need a second player or a published universe were not run.

## Markers seen

| Step | Marker | How it was driven |
|---|---|---|
| boot | `boot ok PLAYTEST READY` (0 blockers, 2 warnings: placeholder product ids, avatar type unreadable) | start play |
| join | `join ok 1 players, 15 remotes` | start play |
| data | `data ok cash=75 items=0 rebirths=0 loads=1` | start play |
| starter kit | `starterkit ok mochi parts=2`, `assembly ok parts=2 index=0 figures=0` | fresh profile |
| first purchase | `purchase ok mochi_legs 50` | walked to the pad, fired `Buy` |
| part | `part ok mochi_legs Legs 3/3` | same |
| figure | `figure ok fig:mochi+mochi+mochi Perfect slot1`, `perfect ok mochi x3`, `place ok … slot1` | same |
| income | `income ok 9`, `incometick ok 50->77 +9/s` | same |
| rebirth | `rebirth ok x1.5` | `/pfs rebirth` |

## Cases checked by reading state on the server

| Case | Result |
|---|---|
| Mashup: echo head + miso body + kite legs | `fig:echo+miso+kite`, "Breezy Chef Echo", Mythic, +2.5K/s |
| Duo: mochi head + mochi body + kite legs | "Breezy Baker Mochi", +6/s ((1+1+2) x 1.5) |
| Second head while one is mounted | refused, mannequin unchanged |
| Rainbow mochi legs on two echo parts | figure mutation None (the cheap part does not carry) |
| Gold taffy head, plain body and legs | Perfect, figure is Gold (tie on price) |
| `give fig:quill+quill+quill` | placed, "Tiptoe Librarian Quill", +27/s |
| `give fig:nobody+quill+quill` | refused as unknown |
| After rebirth, 135 Coins, nothing earning: buy a 120 part | refused, part stayed on the belt, no Coins moved |
| After rebirth: buy the three floor parts | Perfect rebuilt, +13/s; each floor pad refilled at once |
| Figure on a pedestal | base flush with the pad (gap 0.00); faces the door |
| Mannequin | parts at 1.70 and 3.45 above the stand; label `MANNEQUIN n/3`; faces the door |
| Client GUIs | one of each (was two of each before the client boot fix) |
| Plot direction | door 56 studs from the plaza centre, plot centre 78 (was 100 before the fix) |

## Problems found by playing, all fixed

1. Core `LiveOps.Start` blocked on `MessagingService:SubscribeAsync`, which never returns in an
   unpublished place. No game service started: no plot, empty belt, no boot marker.
2. The client Bootstrap ran twice. Every ScreenGui existed twice.
3. Every plot's door opened away from the plaza.
4. `incometick` printed `fail` when a rebirth wiped the figure inside its 3 s window. Changed
   after the last session, so this one fix has been type-checked but not replayed.

## Not run

- Theft, defense, lock expiry, mid-carry leave, late joiner: need a second player.
- Persistence across sessions: the local place uses ProfileStore's in-memory mock.
- Phone-width UI, the completion toast's look, and anything about how it feels to play.
- Console was read for errors after each step and none appeared, but the full `console ok`
  count from the regression recipe was not computed.
