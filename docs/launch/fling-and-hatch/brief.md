# Fling & Hatch (working title) — Prototype Brief (2026-11-28, revision 4a)

Status: **approved by the owner on 2026-11-28 (revision 4a) and built.** Branch
`proto/fling-and-hatch`, cut from `main` at `b120fa0`. Nothing is committed or pushed. Never
played in Studio.

Review history: revisions 1, 2 and 3 each got **FAIL** from `luau-reviewer`. Every round the new
blocking problems came from the same place: a hatchling left in the open for a rival to take.
On 2026-11-28 the owner chose to **drop rival claims**. This revision is that simpler design.

Revision 4 review: **PASS WITH CONDITIONS**, no blocking findings, five conditions (C1–C5) to
be written into the brief before any build. They are written in below ("Conditions from the
revision 4 review"). That section itself has not been re-reviewed.

Code on this branch: `games/fling-and-hatch` and `packages/core/src/shared/FlingMath.luau`
implement this revision, including conditions C1–C5. An earlier build against revision 2 was
reworked: its hatchling, claim, refund and charge-meter code is gone. `rbx_check` passes. See
the game's `README.md` for the file list.

Source of the idea: an Instagram account promoting a Roblox game in which you throw an object
down a themed lane, it gathers a luck multiplier in flight, and the landing rolls a collectible
at "1 in N" odds. Taken from it: the verb (throw, fly, land, roll). Not taken: its name, its
time-travel theme, its era zones, its roster of real historical and living people, its art, its
UI.

Fantasy (one line): "You fling eggs down the valley through the best line of warmth, to hatch
rarer critters for your burrow while rivals eye it."

Loop (text diagram):

    buy an egg at the Launch Pad -> look to aim across the valley -> fling
      -> egg flies a fixed distance, sweeping up the warmth motes on its line (each raises luck)
      -> swept motes are used up and new ones appear elsewhere, for everyone
      -> lands -> rolls a critter (rarity x luck, then mutation) -> reveal with the real "1 in N"
      -> the critter goes straight to your burrow -> income/sec
      -> [lock expires] -> steal/defend -> rebirth (x mult, +slots, +lock) -> back to the pad
      ; every 5 min each player gets one Golden charge: their next fling has double luck
        (same second on every server)

## What this revision gives up, stated plainly

- There is no hatchling waiting in the valley, no claim, no race and no rival taking it. The
  threat is the template's own lock-and-steal loop, unchanged.
- So the differentiator is weaker than the recipe asks for. The recipe's option is "physical
  verb + threat"; this is a **physical verb for acquisition**, with the template's threat
  beside it, not tied to it.
- It no longer answers the clone failure in `trend-prototype` §8, "nothing pulling players out
  of base". The Launch Pad sits at the plaza, where the belt was. Players leave base for the
  same reason as in the template: to steal.
- Whether flinging is more fun than buying off a belt cannot be settled on paper. That is the
  one question this prototype exists to answer.

## The one choice a fling has: aim

- Distance is fixed. There is no charge meter. (In revision 3 a longer throw was a risk; with
  no race it would simply always be better, so it is gone.)
- The egg's ground track is a straight line from the pad to its landing point. Aim picks the
  line. Motes within a set radius of that line are swept.
- Motes are shared and visible. Swept motes vanish for everyone and the same number reappear at
  new server-chosen spots. So the best line changes after every fling by anyone, and two
  players at the pad are picking over the same field.
- A modified client can read mote positions and always pick the best line. Luck is capped, so
  that buys the cap and nothing more. Accepted for a prototype.

## Where a hatched critter goes (one rule, one atomic profile update)

The belt let you choose what to buy. A fling does not, so the burrow needs a rule or it fills
with commons and stalls. The rule: **your burrow keeps your best critters.**

1. A free slot: it is placed there.
2. No free slot, and it out-earns your weakest placed critter: it takes that slot. The
   weakest one moves to your pocket if the pocket has room, and is released for nothing only
   if it does not. An upgrade, never a downgrade.
3. No free slot, and it does not out-earn anything: it is released for a consolation of 20% of
   what its egg cost.

- A hatch itself never goes to the pocket; only a displaced critter can.
- A sale is never refused because the burrow is full.
- This rule is told to the player in the goal banner. With a full pocket it still destroys an
  owned critter without a per-item confirmation, and that critter could be one from the
  Robux-bought Lucky Roll. Owner decision, listed at the bottom.
- All three cases are one `DataService.update`, so a theft or a pocket placement cannot land in
  the middle. This needs a new function next to `IncomeService.placeInData`
  (`IncomeService.luau:290`); the existing `giveItem` must **not** be used, because when there
  is no room it sells the item for half its belt price (`IncomeService.luau:312`), which is
  more than some eggs cost.
- The consolation is always less than the egg's price, so it cannot be farmed.

## No refunds, nothing lost

- The roll is decided on the server at the moment of sale. The flight only shows it.
- An egg's price is never refunded, except on a fault (an egg whose band has no items).
- If the flinger leaves or the server shuts down during the two-to-four-second flight, the
  critter is placed by the same rule inside that player's release, before the save. Nothing
  paid for is lost and nothing can be re-rolled.
- Death during the flight changes nothing.

## Conditions from the revision 4 review

- **C1, theft and the pocket must still work in a full burrow.** A fling fills every free slot,
  and in the template a stolen critter can only be delivered to a free slot
  (`TheftService.luau:580-587`), as can a pocket critter (`IncomeService.luau:483`). So
  delivering a stolen critter, and placing one from the pocket, go through the same
  keep-your-best rule: it takes the weakest slot if it out-earns it. If it does not, delivery
  is refused as today and the pocket critter stays in the pocket.
- **C2, the fling does not call `SpawnService.rollItem`.** That function multiplies live-ops
  luck a second time, passes luck to mutations, and uses the catalog's static flags
  (`SpawnService.luau:230-232`). The fling builds its own pool for the egg's band with the
  per-egg flag, rolls it with the capped luck, and rolls the mutation at luck 1.
- **C3, no rebirth while your egg is in the air.** A rebirth clears the burrow and resets cash
  (`RebirthService.luau:62-63`); a hatch landing after it would carry across the wipe. Rebirth
  is refused during the flight. A hard server crash inside the flight can still lose that one
  egg; accepted.
- **C4, motes and the Golden charge.** Motes are consumed at the moment of sale, not at
  landing, so two flingers cannot count the same mote. The Golden charge is a yes/no flag per
  player, granted only on the 5-minute tick to players present, never on join, and it does not
  stack; rejoining cannot farm it.
- **C5, the consolation tells the anti-exploit watch.** It is credited inside the placement
  update, which bypasses `addCash`. The fling calls `AntiExploit.expectCurrencyJump` for it,
  as `IncomeService.addCash` does for large credits (`IncomeService.luau:160`).
- Left undecided in revision 4, now decided: the `Place` remote's handler stays in
  `SpawnService.Start`; the belt's restock pillar and sign become the Golden timer sign at the
  Launch Pad; the HUD's two "RESTOCK" strings (`HUDController.luau:351`, `:364`) use the
  appointment's name.

## What changes against `games/_template`, each one decided

| Template piece | Decision |
|---|---|
| `SpawnService` belt (pads, period spawns, `buy`) | Removed |
| `SpawnService.rollItem`, `give`, `giveInData`, `luckyRollInData` | Kept as they are; `ShopService`, `CodesHook`, `AdminHooks`, `Bootstrap.server` keep calling them |
| FirstPurchase funnel, `purchase` marker, `Stats.purchases` | Fired on an egg sale |
| `place` marker | Fired when a hatch takes a slot (cases 1 and 2) |
| Restock appointment and HUD timer | Kept as the Golden charge timer; same `Appointment` |
| `/pfs restock` | Grants the Golden charge now |
| `/pfs spawnitem` | Removed |
| New `/pfs fling [egg]` | Runs the real server fling for the admin, skipping only the at-the-pad check, so the regression can drive it |
| Regression `first-purchase` step (`pfs-roblox-studio/SKILL.md:63`) | Becomes "give cash, `/pfs fling plain`"; same `purchase ok` marker |
| Regression `income` step (`SKILL.md:64`, "wait one `SPAWN_PERIOD`") | Becomes "wait one flight, then read income" |
| After editing the skill | Added as a per-game note under the table. `main` has no Codex mirror yet, so there is nothing to sync on this branch; when this branch meets the mirror commits, run `python scripts/checks/agent_mirror.py --fix` |
| `SpawnRevealController` | Replaced by a fling controller (flight, mote pops, reveal) |
| `Remotes.Buy` / `Spawn_Reveal` | Replaced by `Fling(eggIndex, aim)` / `Fling_Result` |
| Tutorial banner wording | Rewritten for fling and the keep-your-best rule |
| Plot, income, lock, theft, rebirth, shop, codes, group perk | Untouched |

## Table stakes

    [ ] verb+noun title (owner gate)  [x] income/sec per unit on HUD   [x] plot slots expand via rebirth
    [x] 6-9 rarity tiers              [ ] mutation x traits stack      [x] <=5-min appointment timer
    [x] offline accrual               [ ] weekly fixed-day update plan [x] milestone codes (template WELCOME)
    [x] group-join perk (template)    [x] server size 4-8 (6)          [ ] leaderstats visible

Ticked boxes are claims about the template, not observations of this game. Four are unticked,
and the recipe says all must be ticked before Tuesday:

- Title: the owner's.
- Leaderstats: in the build order.
- Weekly update plan: not written.
- Traits: the template never registers or assigns one (`GameState.luau:133`). Not planned.
  **This box stays unticked; the brief does not meet §2 on it.**

THE differentiator: **physical verb**, as qualified above. Implemented by a new `FlingService`
in `games/fling-and-hatch/src/server/services/`.

## Server authority

- The client sends one intent, `Fling(eggIndex, aim)`, aim in -1 to 1, through `Net` with a
  `Schema` and a rate limit. The server clamps aim again.
- The server owns the mote field, computes the line, the motes swept, the luck, and the roll.
- The player must be at the pad (`AntiExploit.wasNear`, server position history).
- One egg in flight per player. The in-flight mark is set before the spend can yield.
- The "1 in N" on the reveal is computed from the odds the server rolled with.

## Luck

`Rarity.roll` has no cap and multiplies only entries flagged `luckAffected`
(`Rarity.luau:95-111`).

- Fling luck is capped: 1.0, plus 0.25 per mote swept, to a ceiling of 2.0. A Golden charge
  doubles it for one fling. Pass, group and live-ops luck multiply it. The product stops at 6.
- It goes to the rarity roll only. Mutations roll at their normal odds.
- The flag is set **per egg**: inside one egg's pool the lowest tier is not luck-affected and
  everything above it is. So luck shifts weight upward in every egg, including the first.

## Economy (proposal; means, by hand from the template's ladder; **not tuned, not played**)

Eggs are gated by **price only**, and their bands **do not overlap** (revision 3's middle egg
hatched Uncommons more than half the time).

| Egg (placeholder name) | Price | Hatches | Top-tier share, luck 1 → 2 | Mean income per hatch | Mean belt value per hatch |
|---|---|---|---|---|---|
| Plain | 25 | Common, Uncommon | 36% → 53% | 4.6/s | 321 |
| Speckled | 4,000 | Rare, Epic | 36% → 53% | 78/s | 19,591 |
| Gilded | 250,000 | Legendary, Mythic | 33% → 50% | 1,233/s | 566,667 |

Prices are the template's own belt prices for the cheapest item of each band (25, 4,000,
250,000), so each egg costs what the belt charged for the band's floor.

Rough pacing with six slots, luck 1, no mutations, no passes:

| Burrow | Mean income | Time to afford the next step |
|---|---|---|
| Six Plain hatches | about 28/s | Speckled egg (4,000): about 2.4 min |
| Six Speckled hatches | about 470/s | first rebirth (500,000): about 18 min; Gilded egg (250,000): about 9 min |
| Any Gilded hatch | +1,233/s each | — |

The table leaves out the cost of the eggs themselves: six Speckled hatches are 24,000 Coins
of eggs before the 470/s row is true. These are means and the tails carry them; a median
burrow is slower. Eggs also pay back two to five times faster than the belt did. The keep-your-best rule
means later Plain eggs keep improving a starter burrow at 25 Coins each, which softens the
first step. All of it needs tuning in play.

Carried from the template unchanged (so the §2 table is complete): mutation odds are core
defaults; the rebirth ladder is `rebirthBase` 500,000 × `rebirthGrowth` 2.75 per level with
+0.5 multiplier per rebirth, and a rebirth clears the burrow; theft pays the thief the item
itself (100% of that slot's income, above the recipe's 25% floor); `theftBounty` 0.

Other numbers, all proposals: 14 motes on the field; valley half-width 40 studs at the
landing distance; sweep radius 3 studs; flight about 3 s. The first build used 16 and 5, and
one throw in the first Studio playtest swept 9 of the 14 motes, so aim did not matter.

Paid random (OG-2, Joel's to answer): the template's `luckyRoll` product is a declared paid
random roll. Eggs are bought with Coins, and Coins are sold for Robux, so an egg may itself
count as paid random. Current Roblox policy text was not checked. Safest reading until it is:
show every egg's odds in the UI.

## The rest of the §2 template

Pain points of the original we fix (2): **not established.** The recipe asks for one hour in
the original plus its Discord/DevForum complaints. Not done. The original's Roblox page was not
found in two web searches; only its Instagram posts were watched.

Scouting entry rule (§0): **not met**, and the skill says to skip when it is not.

- Age of the original (2–6 weeks past first chart appearance): unknown.
- No dominant second-mover, no reskin flood: not checked.
- Mash-up angle: yes. Throw-to-acquire crossed with the steal/base/lock loop.
- IP hazard: none in this design (below).
- One hour in the original: not done.

Proceeding is Joel's call, made with this stated.

IP check (A-6):

    creatures/names original? [x]   any character swappable? [x]   no creator-owned meme? [x]

The roster is the template's 12 original critters, unchanged. No eras, no historical figures,
no real people, living or dead.

Name candidates (3, title rules §6) — TODO(joel), proposals only. Not checked against existing
Roblox titles:

1. Fling & Hatch
2. Egg Fling
3. Toss a Critter

Not usable: anything containing "Throw Through" or "Time", or close to the source game's title.

Thumbnail briefs (3-5, §5): not written. No competitor thumbnails were looked at.

First 60 seconds script (the design, not an observation; never played):

    0-3 s sees:   own burrow, the Launch Pad, motes glowing down the valley, HUD income 0/s
    3-10 s does:  buys a Plain egg with starting Coins, turns to line up three motes, flings
    10-30 s gets: camera follows the egg, luck counter ticks, landing, reveal, critter in slot 1
    30-60 s:      first income popup; second fling; banner: your burrow keeps your best

Visual grammar: not chosen. Palette, Lighting, fonts and two named competitor references are
TODO. The valley needs three zones that differ in silhouette (§3). Nobody needs to walk the valley
in this revision; it is scenery, and nothing happens to a player who does.

Fun-moment beats to wire (from §4, plus one new one):

1. Flight — camera follows the egg; each mote pops and the luck counter ticks.
2. Rarity Reveal — landing flash in the tier colour, stinger per tier, "1 in N" label.
3. Upgrade — when a hatch replaces a weaker critter, the slot pulses in the new tier's colour.
4. Big Number Popup — on first income from the new critter.
5. Golden Bell — the 5-minute tick.
6. Lock Expiry Alarm, Theft Moment, Rebirth Flash — template.

All inside the template's juice budget and `MAX_FLASHES_PER_SECOND <= 3`, never white. FOV punch
stays rebirth-only.

Out of scope for the prototype: hatchlings in the world, rival claims, a charge meter, trading,
a second currency, traits, any time or history theme, store assets, publishing, ads.

## Build order (needs Joel's go)

1. Copy `games/_template` to `games/fling-and-hatch`; GameConfig pass. Gate green.
2. `FlingMath` as a pure module in `packages/core/src/shared` with a Lune spec in
   `packages/core/tests`, the way `TheftRules` is. **A core change**; its own commit and note.
3. The keep-your-best placement function beside `IncomeService.placeInData`, in the game's own
   `IncomeService`.
4. `FlingService`: pad, mote field, fling, placement at landing, banking on leave.
5. Client: aim, flight camera, reveal, banner wording.
6. Leaderstats.
7. `/pfs fling`, the two regression steps in `pfs-roblox-studio/SKILL.md`, then the mirror.
8. Studio playtest with `[PFS-MARK]` markers; `luau-reviewer` on the diff.

All eight steps are done in code except the Studio playtest in step 8.

## How earlier findings stand in this revision

| Finding | In revision 4 |
|---|---|
| R1-1 template carry cannot carry a hatchling | No carry |
| R1-2 luck saturation | Capped at 2 (4 with a Golden charge), rarity only, per-egg flag |
| R1-3 belt removal breaks other pieces | Each piece decided in the table above; still build work |
| R1-4 leaderstats and traits ticked but absent | Unticked; traits an unmet §2 box |
| R1-5 flat egg price | Three non-overlapping bands priced at the template's floor prices |
| R1-6 rules for a hatchling in the world | No hatchling in the world |
| N1 refund as free re-roll | No refunds |
| N2 / B1 the race is not a threat | No race; the lost differentiator is stated |
| N3 luck inert in most pools | Per-egg flag |
| N4 rebirth-gated eggs | Price only |
| N5 newbie rule | Not needed; template newbie rules unchanged |
| N6 Golden Egg unspecified | One charge per player per tick: double luck on one fling |
| N7 charge client-sent | No charge |
| N8 no economy table | Above, with the template's carried values named |
| N9 core change | Stated |
| B2 full burrow pays out cash | Own placement function; `giveItem` not used; consolation below egg price |
| B3 disconnect destroys paid eggs | Banked on leave and shutdown |
| R3-4 tier check cheap | No tier check needed |
| R3-5 swap destroys an item without consent | Still true; announced as the game's rule |
| R3-6 Speckled band overlaps Plain | Bands no longer overlap |

## Not verified

- Anything about the original beyond three Instagram clips and its profile.
- The conditions section (C1–C5) was written after the revision 4 review and not re-reviewed.
- The reviewer did not re-read the trend-prototype skill or ARCHITECTURE on the last pass.

## Owner decisions this brief leaves open

- Go ahead although the scouting rule (§0) is unmet and four §2 boxes are unticked.
- Accept the weaker differentiator, and that nothing new pulls players out of base.
- Accept that a full pocket lets the keep-your-best rule release a critter without asking,
  including a Lucky Roll one.
- The paid-random reading for eggs (OG-2). The title.
- Thumbnails, visual grammar and the original's pain points are still missing.
- Every income, pacing and percentage figure here is hand arithmetic from the template's table.
- Current Roblox paid-random policy.
- Every ticked table-stakes box, for this slug.
- Nothing has been played in Studio.
- `main` does not contain the pre-commit hook or Codex-copy commits that sit on
  `proto/build-a-chibi`; this branch therefore does not have them either.
