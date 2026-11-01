# P0 verification: independent review 2026-11-01

Verifier: independent. I did not write the code or the fixes. I read the code and did not rely on
the fix log. The only repo file I wrote is this one. `lune run scripts/test` gives 142 passed,
0 failed. I also ran throwaway Lune probes of Movement, TheftRules and Receipts from the
scratchpad. Nothing here was run in Roblox Studio.

| P0 | Verdict |
|---|---|
| P0-1 speed hack | **PARTIALLY FIXED.** The original repro is blocked. One P0 variant and three P1 variants remain. |
| P0-2 newbie drain | **VERIFIED FIXED** |
| P0-3 receipts | **VERIFIED FIXED** for every template product. One P2 and two P3 notes. |

## P0-1: PARTIALLY FIXED

**What is blocked.** Holding `WalkSpeed = 100` and running home no longer works. Within about
0.3 s the carrier tick (`TheftService.luau:629-665`) measures path speed above
16 × 0.6 × 1.5 = 14.4 studs/s. It then drops the item back to the victim and adds a 10-point
flag. Teleporting in small steps does not help: path length is summed, so the average speed is
the same. These variants are safe:

- **Client-set `BaseWalkSpeed`.** Client attribute writes do not replicate, and the server reads
  its own copy (`GameState.luau:203-207`).
- **"60 s before watchMovement".** No such window exists. `watchMovement` starts on PlayerAdded
  (`Bootstrap.server.luau:273-281`).
- **Reset/respawn windows while carrying.** Dying drops the carry (`TheftService.luau:761-763`).

**Remaining variants:**

1. **P0: a teleport right after Steal is never seen by the carry check.**
   - `steal` starts the carry ring empty (`TheftService.luau:461`). The first sample is taken at
     the next 10 Hz tick (`:648`).
   - So the client fires `Steal` and teleports home on the next frame. The jump replicates before
     the tick, and every carry sample is already at home. Probe: never flagged.
   - The generic watch only adds a 5-point flag (`AntiExploit.luau:394-406`) and does not move
     the player back.
   - After 0.5 s at home, `deliver`'s `wasNear` check passes (`:503`). Result: a stolen item with
     no chase, which is the same impact as the original P0.
   - **Minimal fix:**
     - At steal time, seed `carryRings[thief]` with `{pad.Position, os.clock()}`. With that seed,
       the probe catches the jump.
     - Also store `carry.startedAt` and `carry.fromPos`. In `deliver`, reject when
       `dist(fromPos, floor) − 40 − pickup > carrierMaxSpeed × (now − startedAt)`. This minimum
       travel time does not depend on when samples happen to be taken.
2. **P1: fly or hover defeats the owner-touch drop.**
   - `Movement.pathSpeed` ignores Y (`Movement.luau:36-37`), and nothing checks height.
   - The owner-touch check uses a 3D 4.5-stud distance (`TheftService.luau:671`).
   - A carrier hovering about 10 studs up at legal horizontal speed can never be tagged. Probe:
     not flagged.
   - **Fix:** do the touch check on XZ with a vertical allowance of about 8 studs. Also drop
     carriers whose root stays more than about 10 studs above a downward raycast hit for more
     than 0.5 s.
3. **P1, new bug: honest carriers are dropped and flagged on replication stalls.**
   - The 5-sample ring is about 0.4 s. When the server sees a stale position and then a
     catch-up, the window counts movement from before it started.
   - Probe at a legal 9.6 studs/s: a 0.15 s stall passes. Stalls of 0.25, 0.35, 0.5 and 1.0 s all
     drop the item. Their peaks are about 14.4, 16.8, 19.2 and 31.2 against the 14.4 limit
     (0.25 s sits exactly on the limit and still trips).
   - Each drop adds 10 points; the kick is at 100. The spec's "burst" case passes only because its
     stall starts exactly at the start of the window.
   - **Fix:** use a 10-sample ring (about 1 s) and require two consecutive windows over the limit
     before dropping. Alternatively, allow about `maxSpeed × 0.3` studs of extra path length.
4. **P1/P2: a teleport and a short wait at the target passes `wasNear` for buy, steal and newbie
   grab.**
   - A speed flag never invalidates the position history (`AntiExploit.luau:394-406`).
   - Teleport to the pad, wait 0.5 s, then fire. It costs 5 points per jump, with a 1 s cooldown
     and decay.
   - After a reset, CharacterAdded opens a 1 s window with no flags (`AntiExploit.luau:362-365`
     and `:386-391`). During that window the ring holds only the latest sample, so a teleport
     there is free after about 0.15 s.
   - **Fix:**
     - On `move:speed`, set `watch.suspectUntil = now + 2` and make `wasNear` return false until
       then.
     - Shorten the respawn window, or judge it against the spawn part's position.

**Notes:**

- **P2: carry tolerance is generous.** With tolerance 1.5, a Speed Coil carrier may move at
  24 × 0.6 × 1.5 = 21.6 studs/s. That is faster than a victim without the coil (16). Use a
  carrier tolerance of about 1.2.
- **P3: the WalkSpeed re-assert does nothing against the hack.**
  - `applyWalkSpeed` compares the server's WalkSpeed value (`GameState.luau:231`). A client write
    never changes that value, so the server never writes again.
  - It is harmless, but the position check is the only real defence. The fix log's claim of
    "re-asserts WalkSpeed every tick" overstates it.

## P0-2: VERIFIED FIXED

Evidence is in `TheftService.luau` unless noted:

- **Victim cap is stored on the victim.** It is re-checked inside the victim's update (`:296`),
  and every grab is logged in the victim's `TheftLog` (`:308`). Rotating thieves, alts, rejoining
  or clearing the in-memory `newbieGrabs` cooldown cannot get past 3 grabs per victim per 24 h.
- **Each grab is capped.** It is at most 500 (`TheftRules.luau:11-20`). Probe: the worst case is
  1,500 per newbie per day.
- **The thief loses their shield.** `LastStoleAt` is set (`:324`).
- **Underdog check works in small servers.** It now applies with 2 or more players (`:129`).
- **Rotating among many victims.** Each newbie's loss stays bounded, which is the intended design.
- **Concurrent grabs are serialised.** The mutex orders them and each re-checks the cap.

**P3 (cosmetic):** the newbie branch does not re-check `LockService` inside the update. It
refunds the cash but not the cap slot when the thief's profile is gone (`:326-329`).

## P0-3: VERIFIED FIXED

**The fix.** One `DataService.update` writes a pending record, runs `applyGrant(data)` and sets
`granted = true` (`Monetization.luau:512-551`). Every template product has a non-yielding
`applyGrant` (`ShopService.luau:69-78` and `:114-193`). I checked each one for yields and for
re-entrant `DataService.update` calls:

- `luckyRollInData`, `placeInData` and `RebirthService.applyInData` are pure.
- `GroupPerk.isMember` only `task.spawn`s its refresh.
- `RewardedVideo.verifyReceipt` has no placement reward hook in the template.

So no save snapshot can hold the record without the effect, or the effect without the record.

| Case | Result |
|---|---|
| A: lost grant | Blocked. `isReceiptPersisted` requires `granted == true` in LastSavedData (`DataService.luau:607-616`). |
| B: double grant | Blocked. The `player.Parent == nil` rollback is gone. `forgetReceipt` drops only pending records (`DataService.luau:594-603`). `failed` happens only when `applyGrant` returned false before changing anything. |
| Crash between the update and the save | Both the effect and the record are lost, so the retry grants exactly once. |
| Player leaves before persist | `EndSession` saves both, and on rejoin the retry takes the duplicate branch (`:697-701`). |
| Effect runs twice on retry | Blocked by the per-server in-flight guard and the ProfileStore session lock. |
| Legacy bare-number receipts | Treated as granted (`Receipts.luau:29-31`). That means no re-grant; a grant lost under the old flow stays lost, which was already the case. |
| Mutex | No deadlock in the grant path. `Mutex.luau:56-68` hands the lock to the next waiter, and `close` wakes waiters with false. |

**Remaining:**

- **P2: unknown product ids get acknowledged.** After 3 NotProcessedYet answers on one server
  (`Monetization.luau:663-681`), a receipt for an id missing from the catalog is acknowledged with
  nothing granted. This can happen during a version rollout or with a mistyped product id.
  - It does not grant anything. It loses a real purchase.
  - **Fix:** always return NotProcessedYet and log an error. Only acknowledge ids that are on an
    explicit `retiredProductIds` list.
- **P3: an error inside `applyGrant` after a partial change keeps that change.** `unrecord` then
  forgets the pending record, so a retry grants again. No template hook can error that way today.
  To harden it, have `applyGrant` change a copy, or validate before changing anything.
- **P3: the legacy `onPurchase`/`setDefaultGrant` path is still not atomic.** A yielding hook can
  be saved while its record is pending, and the retry then grants again. The template does not
  use it; the path is documented. Consider making `Products.define` warn when a product has
  `onPurchase` and no `applyGrant`.
- **Not a bug, but a rule:** `DataService.update` is not re-entrant (`DataService.luau:502`). Any
  future `applyGrant` that calls `IncomeService.addCash`, `giveItem` or `placeItem` for the same
  player will deadlock that player's mutex. This would also block `beforeRelease`, and with it
  `EndSession`. Worth a guard: a `currentHolder` check that errors on a nested acquire.

## Fix order

1. P0-1 variant 1: seed the carry ring and add the deliver minimum-travel-time check.
2. P0-1 variants 2 and 3: the hover check and the stall-tolerant carry window.
3. P0-1 variant 4: make `wasNear` fail while the player is suspect.
4. P0-3: stop acknowledging unknown product ids.
