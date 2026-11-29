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

## Session 4 — day 2 and 3 features (same day, same setup)

Boot was clean: `boot ok PLAYTEST READY`, 0 blockers, 17 remotes, no error lines.

| Checked | Result |
|---|---|
| All twelve characters as Perfect figures | all rendered on pedestals, looked at in two screenshots; 28 parts counted for one figure |
| Dispenser | hub, 8 lanes and 24 slats present; slats moved 1.25 studs in 0.4 s |
| Belt slide | a new part started 7.6 studs from the centre and settled on its pad at 14.0 in about 1.1 s |
| HUD panel | `MANNEQUIN 2/3`, chips `HEAD:Kite`, `BODY:Witch`, `LEGS:empty` after two mounts |
| Remove a part | `Assembly_Discard("Body")` emptied the chip; `discard ok ember_body Body refund 32500` |
| Remove from an empty slot | nothing changed |
| Completion banner | visible, `PERFECT! x3 / Breezy Courier Kite` |
| Gold head on a Perfect | figure is Gold, nameplate `+22/s`; `incometick ok … +22/s` |
| Collection count | `COLLECTION 1/12` after the first assembled Perfect; figures granted by admin do not count |
| Leaderstats | `Figures=1, Rebirths=0, Coins=32824` |

Found and fixed after this session, so type-checked but not replayed: belt parts all faced the
same way (now each faces outward from the hub); the banner showed income before the mutation
bonus (now the same number as the nameplate).

Not run in this session either: anything with a second player, phone width, reduced motion,
and the chip buttons by actual taps (the discard was fired through the remote directly).

## Session 5 — fixes from the second code review

| Checked | Result |
|---|---|
| Belt parts face outward | all six on the belt faced away from the hub (five measured by eye or toe position, one body had no measurable front) |
| Rebirth clears the mannequin | a mounted head was gone after `/pfs rebirth`: `MANNEQUIN 0/3` |
| Rebirth inside the income marker's window | no `incometick` line at all (previously a false `fail`) |
| Buy one floor part after rebirth | 75 -> 50 Coins, `MANNEQUIN 1/3` |
| Remove that part with nothing earning | refused; mannequin stayed `1/3`, no `discard` marker |
| Top-up | an admin took 40 Coins (10 left, two slots empty, nothing earning); within 7 s `stipend ok 40`, back to 50 |
| Boot | `boot ok PLAYTEST READY`, no error lines |

Changed in the same round and not looked at in Studio: the banner's new position and width,
its name line shrinking to fit, the Duo tint color, and the gamer's hair color.

## Mesh kit - loader checked with stand-in parts (no upload yet)

Edit mode, calling the real `ChibiKit.ingest` on models built from empty MeshParts laid out the
way the Blender file lays them out, then distorted the way an importer might:

| Stand-in kit | Result |
|---|---|
| 1 unit = 1 stud, unrotated | 7 of 7 pieces recovered; position, size and rotation error 0.0000 |
| 100 times too big, turned and tilted, 500 studs away | same |
| 3.57 times too small, turned 180 degrees | same |
| one marker removed | refused: `markers for body are missing` |

This proves the arithmetic, not the import. The real kit has not been uploaded, so its piece
names, shading, glass and handedness in Roblox are all unseen. (After this run the refusal was
changed to leave no pieces behind; that change is type-checked only.)

## Session 6 (2026-11-28) - the real kit in Roblox

Uploaded `assets/out/chibi_kit.glb` through Studio's Open Cloud bridge as one Model:
asset `135806297922225`, moderation `Approved`, owner user `4744569863`. Synced the repo into
the dev place (`94751128579398`) with Rojo and played it in Studio.

| Checked | Result |
|---|---|
| What the importer made | 80 MeshParts, each inside a `<name>_Node` Model; piece names kept exactly; 1 unit = 1 stud; front at -Z, up at +Y |
| Mirroring | none: the body anchor sits at -12 X with front at -Z, a turn and not a flip; Quill's book is on the character's right as modelled |
| Load in a running server | `chibikit ok 71 pieces` before `boot ok PLAYTEST READY`, inside the 6 s wait, two runs |
| All 12 characters | built from kit meshes only (13 to 18 meshes each, 0 primitives); faces, hair, hats and outfits read correctly; the bubble helmet is see-through |
| Belt | eight pads showed mesh parts facing outward |
| Finished figures | a Perfect (Mochi) and a Mashup (Ember head, Quill body, Comet legs) stood on their pads on plot 1 |
| Nameplate height | sat about a stud too high over a witch hat (6.56); now measured from each piece's real box (6.06) |
| Console | no errors other than the DataStore-access lines Studio always prints for this place |

Captures (not in git): `build/chibi-kit-ingame/`.

Not looked at: phone-sized screens, low graphics quality, the mannequin up close, the
reveal banner with mesh figures, theft carrying a mesh figure, two players, a live server.

### After the code review of the kit loader (same day)

Three hardening changes to `ChibiKit` from the `luau-reviewer` pass, replayed in Studio:

| Checked | Result |
|---|---|
| Boot with the real kit | `chibikit ok 71 pieces`, `boot ok PLAYTEST READY`, 70 MeshParts in the world, no new errors |
| Stand-in kit, good markers | accepted, 3 of 3 pieces; `ready()` stays false until the loader says otherwise |
| Stand-in kit, front and up markers in one line | refused: `markers for head are missing`, no pieces kept |
| Stand-in kit, up marker 1.4 degrees off | accepted |
| Empty model after a good one | no pieces kept, `ready()` false |

Not exercised: `ingest` throwing part-way (the new `pcall`); that path is type-checked only.

## Session 7 (2026-11-28) - daily spin wheel

BloxBase's free Spin Wheel template: its menu and art mounted as they are, our `SpinService`
behind it. Played in a separate Studio window on `build/build-a-chibi.rbxl` (a local file, not
the dev place), one player.

| Checked | Result |
|---|---|
| Boot | `chibikit ok 71 pieces`, `boot ok PLAYTEST READY`, no errors beyond the usual DataStore-access lines |
| Rail button | "Free Spin READY" shows on the left, under the mannequin panel |
| Open, by a real click | menu opens with blur; HUD and mannequin panel hide; odds list reads 1, 4, 8, 10, 12, 15, 20, 30 percent |
| Spin, by a real click | wheel stopped on the slice the server chose (`spin ok slice5 +400`); "YOU WON 400 COINS!"; Coins 75 to 475 |
| Second request at once | refused: "Wait for the wheel to stop" |
| Request after the stop | refused: "No spins left. Next free spin in 23h 59m" |
| After the review fixes | same three results from the remote; attributes published on load |

Seen and left: a toast draws over the SPIN button while the menu is open. The screenshots have
black bands; that is the capture tool and the test window's size.

Not looked at: sound (none set), phones, gamepad, respawn with the menu open, a second player,
saving across sessions (in-memory profiles), the jackpot announcement, the in-world wheel (not
taken).
