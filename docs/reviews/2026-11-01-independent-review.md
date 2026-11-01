# Independent review — pfs-roblox — 2026-11-01

Reviewer: independent (did not author any of this code). Scope: `packages/core`, `packages/ui`,
`games/_template`, `scripts/rbx_cloud.py`, `scripts/checks/safety_gate.py`, read in full against
`docs/ARCHITECTURE.md` §3–§6, `CLAUDE.md`, and the 22-check list in `.claude/agents/luau-reviewer.md`.
No file was modified. Line numbers are from the tree as reviewed. Lune/Roblox toolchain is not
installed in the review container, so Luau claims are from reading, not execution; the Python
tests (48) and `safety_gate.py --include-templates` were run and pass.

## Summary

| Severity | Count | Meaning |
|---|---|---|
| P0 | 3 | exploitable for free value, or data loss / duplication |
| P1 | 12 | bug that produces wrong behaviour in normal or adversarial play |
| P2 | 13 | hardening; works today, fragile or exploitable under a config change |
| P3 | 10 | nit / doc drift / script edge |
| **Total** | **38** | |

Luau-reviewer 22-check verdict for the template tree is at the end of this file: **FAIL** on
checks 3 and 11, WARN on 20/21/22, PASS on the rest.

---

## P0 — exploit / data loss

### P0-1  Client-controlled `Humanoid.WalkSpeed` is never re-asserted; the carry slowdown and the owner-touch drop are both defeated by a trivial speed hack
**File:** `games/_template/src/server/services/TheftService.luau:149-158, 471-502`

`Humanoid.WalkSpeed` on the player's own character is client-writable (standard Roblox). The
only server writes to it are `setCarrySpeed` (start/end of a carry) and `ShopService.applySpeedCoil`
(on spawn). Nothing samples or re-asserts it, and `AntiExploit` has no speed/teleport check even
though ARCHITECTURE §5 claims "teleport-speed check hooks". The owner-touch drop
(`checkTouches`, 4.5-stud radius sampled at 10 Hz) cannot catch a target moving 10 studs/frame.

**Repro:** `LocalPlayer.Character.Humanoid.WalkSpeed = 100` from an exploit console, then
`Steal` and run home. The victim can never tag you; `deliver` has no travel-time check.

**Fix (minimal):** in the existing 10 Hz `checkTouches` loop, keep the previous
`HumanoidRootPart.Position`/time per carrier; if displacement/dt > `(base or 16) * carrySpeedMult * 1.5`
then `returnToVictim(thief, "speed")` and `AntiExploit.flag`. Also set `humanoid.WalkSpeed` to the
intended value every tick while carrying. Longer term: a generic position-history check in
`AntiExploit` so `buy`/`steal`/`deliver` distances are not advisory (P2-1).

### P0-2  Newbie-aura currency grab has no cap, no log, no cooldown → any newbie can be drained to zero in ~2 minutes
**File:** `games/_template/src/server/services/TheftService.luau:268-288`; `Remotes.luau:58-61`

The newbie branch returns **before** the code that writes `TheftLog` (victim) and `LastStoleAt`
(thief). So:

- `theftsAgainst(victim)` never increments → the "3 per victim per 24 h" cap never applies to a newbie;
- the thief never forfeits their own underdog shield;
- the only precondition is that the slot holds *any* item and the thief is within 16 studs of the pad;
- `Steal` is rate-limited at 4 per 5 s = 48/min.

Each grab takes `floor(cash * 0.05)`; after `n` grabs the victim keeps `0.95^n`: 8.5 % after one
minute, 0.7 % after two. With < 3 players online `isUnderdog` returns false (line 122-124), so in a
2-player server the newbie has no shield at all. Every player in the first 24 h of a prototype's
life is in this state.

**Repro:** two accounts. Victim joins fresh, buys one item. Thief stands at the pad and fires
`Remotes.Steal:FireServer(plot, slot)` 4×/5 s. Victim cash → 0; no cap, no `TheftLog` entry.

**Fix (minimal):** in the newbie branch also `table.insert(vd.TheftLog, os.time())` and set the
thief's `LastStoleAt` so the existing cap/forfeit apply; add a per-(thief, victim) cooldown
(≥ 60 s) for currency grabs; consider a flat amount instead of a compounding fraction.

### P0-3  Receipt id is recorded before the grant and `isReceiptPersisted` only checks the id → a mid-grant save followed by a crash yields `PurchaseGranted` with nothing granted; the `player.Parent == nil` rollback yields a double grant
**File:** `packages/core/src/server/Monetization.luau:590-611`; `DataService.luau:487-521`

Flow: `record()` writes `Data.Receipts[id]` (598) → `grantProduct()` yields (every hook yields:
`cashSmall` → `addCash` → mutex; `rebirthSkip` → `DataService.save` + `renderAll`; `luckyRoll` →
`placeItem`) → `persist()`.

**Case A (lost grant):** during the grant's yield, any save flushes `Receipts[id]` into
`LastSavedData` (ProfileStore autosave, or `DataService.save` from `RebirthService`/`CodesService`
running for the same player — `Data` is one shared table). Server then crashes or the player
leaves before the hook finishes. On Roblox's retry: `alreadyRecorded()` → true → `persist()` →
`isReceiptPersisted()` → true → **`PurchaseGranted`**. Robux taken, nothing granted, no further
retry. The §5 contract ("PurchaseGranted only after persisted") is satisfied for the *receipt
id*, not for the *grant*.

**Case B (double grant):** line 602 `if not granted or player.Parent == nil then unrecord(...)`.
If the hook succeeded (cash already added to `Data`) and the player left, the receipt is
*forgotten* while `releasePlayer → EndSession` saves the cash. On rejoin Roblox retries,
`alreadyRecorded` is false, the grant runs again.

**Repro (B):** buy `cashSmall`, disconnect in the window between `grantProduct` returning and
line 602 (a slow `addCash` under the mutex makes this a real window). Rejoin → cash granted twice.

**Fix (minimal):** (1) never `unrecord` after a successful grant; drop the `player.Parent == nil`
clause from the rollback condition. (2) Store `Receipts[id] = { at, granted = false }`, set
`granted = true` *inside the same `DataService.update`* that applies the effect (make grant
hooks run under the mutex with `data` passed in), and have `alreadyRecorded` treat
`granted == false` as "re-run the grant, not confirm".

---

## P1 — bugs

### P1-1  `DataService.update` mutex leaks queued waiters on leave and hands the lock to a waiter without preventing a fresh caller from taking it
**File:** `packages/core/src/server/DataService.luau:414-441`

- `onProfileReleased` sets `state.locks[player] = nil`; coroutines parked in `lock.queue` are never
  resumed. Each becomes a permanently suspended thread holding its `fn` closure and the caller's
  frame (`spend`, `steal`, …). Silent leak per leave-during-write.
- `release` sets `held = false` **then** spawns the waiter. A fresh `acquire` that runs between those
  two lines (same frame, before the spawned waiter runs — `task.spawn` resumes immediately so the
  window is practically zero today, but the invariant is not enforced) sees `held == false`,
  takes the lock; the waiter then also sets `held = true` and runs → two `fn`s interleave.

**Fix:** in `release`, if a waiter exists keep `held = true` and spawn it (hand-off); in
`onProfileReleased`, drain the queue with `task.spawn` so each waiter wakes, sees the lock
object changed, and returns false.

### P1-2  Offline accrual is paid from `LastIncome`, which includes LiveOps and admin multipliers
**File:** `games/_template/src/server/services/IncomeService.luau:87-106, 310-338`

`recompute()` writes `data.LastIncome = rt.incomePerSec`, and `EventHooks.luau:118-121` calls
`recompute` whenever a LiveOps event starts/ends. A player who logs out during a 2× DoubleIncome
event (or with an admin `TempMult`) is paid offline at 2× for up to `offlineCapHours` (8 h)
after the event ended. **Fix:** compute offline income from `data.Slots` with `rebirthMult *
passMult` only, or persist a separate `BaseIncome`.

### P1-3  Distance checks on `buy`, `steal`, `deliver` use the client-reported root position with no history → teleport-for-one-frame bypasses all three
**File:** `SpawnService.luau:293`, `TheftService.luau:251, 351`

The server compares `root.Position` (client-owned, replicated) to the pad/floor at request time.
A client that teleports to the pad, fires `Buy`, and teleports back passes the check; the `+6`
slack and the `AntiExploit.flag(..., "buy:distance", 5)` only fire on a *failed* check. Same
root cause as P0-1; separate because the fix is a position history (P2-1), not a speed clamp.

### P1-4  Rebirth does `spend` and the slot wipe in two separate mutex sections → items placed or cash credited in between are destroyed with no refund
**File:** `games/_template/src/server/services/RebirthService.luau:52-71`

`IncomeService.spend` (update #1) yields; `SpawnService.buy`, `TheftService.deliver`, the 1 Hz
accrue tick, a code redeem or a dev-product grant for the same player can run; update #2 then does
`data.Slots = {}` and `data.Cash = startingCash`, discarding them. `inFlight[player]` only blocks a
second *rebirth*. This is also where a P0-3 `cashSmall` grant can be silently eaten.
**Fix:** affordability check, spend and wipe inside one `DataService.update`.

### P1-5  `returnToVictim` silently destroys the item when the victim's plot is full, and when the victim has left
**File:** `TheftService.luau:192-225, 550-557`

`IncomeService.placeItem(victim, carry.item, 0)` returns nil when full; the return is ignored and
the victim's toast still says "came back!". If the victim left, `GetPlayerByUserId` is nil and
the item is dropped with no write to either profile. There is no `PlayerRemoving` handler for the
*victim* side, and TheftService's `PlayerRemoving` connects after DataService's, so by the time
it runs `EndSession` has already been called for the leaver.
**Fix:** on nil from `placeItem` → `pocketAdd(victim, item)`; on victim leave, write the carried
item into the victim's `Pocket` from a hook that runs *before* `releasePlayer` (a
`DataService.beforeRelease` signal, or have `releasePlayer` call a registered list of
"flush carried state" functions).

### P1-6  `steal` checks the lock in `denyReason`, then yields on `removeItem` before taking the item → the victim can lock in the window and still lose the item
**File:** `TheftService.luau:255-290`

`LockService.requestLock` is a remote handler and can run between `denyReason` and the mutex
acquire inside `removeItem`. Combined with P1-1's queue the window is a whole `fn` body.
**Fix:** re-check `isPlotLocked(plotIndex)` inside the `removeItem` update callback and abort.

### P1-7  HUD state provider throws every 0.5 s per player until their profile loads
**File:** `TheftService.luau:508-515`

`isNewbie(player)` returns **true** when `data(player) == nil`; the provider then force-casts
`data(player) :: Profile` and indexes `.Meta.createdAt` on nil. `IncomeService.buildState` pcalls
it and logs a warn — two log lines per second per unloaded player, and `newbieUntil` is absent
from the state. **Fix:** guard `data(player)` before computing `newbieUntil`.

### P1-8  Lock state uses two clocks (`GetServerTimeNow` for `lockEndsAt`, `task.delay` wall-clock for the door) → a clock step forward lets a player re-lock with no cooldown
**File:** `LockService.luau:136-163, 166-186`

`requestLock` gates on `rt.lockEndsAt > now` and `rt.cooldownEndsAt > now` (synced clock);
the door open/close is a `task.delay(seconds)`. If server time steps forward past both values
while the thread has not fired, `setLock` cancels it and starts a fresh full lock with the
cooldown skipped. **Fix:** derive "locked" from the thread's existence (`expiryThreads[player] ~= nil`),
and set `cooldownEndsAt` inside the expiry thread rather than at lock time.

### P1-9  Single-shot server→client pushes race the client's deferred `OnClientEvent` (checklist 11)
**File:** `Bootstrap.client.luau:29`; `Net.luau:372-393`; `LiveOps.luau:455`; `Leaderboards.luau:458`

Client-side `Net.defineEvent` does not resolve the remote; `OnClientEvent` `task.spawn`s a
`WaitForChild` (≤ 30 s). `LiveOps` sends **one** snapshot at join+2 s and `Leaderboards` **one**
at join+3 s. On a slow client (asset streaming, low-end phone) those land before the connection
and are dropped; the client shows no event banner and an empty board until the next broadcast
(60 s refresh, or never if the event does not change). `HUD_State` is fine (2 Hz).
**Fix:** a client `Ready` intent at the end of `Bootstrap.client` that triggers
`LiveOps.snapshot` + `Leaderboards.sendTo` + `pushState`; or make the client resolve all remotes
synchronously in `ClientNet.load` before controllers start.

### P1-10  Speed Coil write ignores carry state → coil owners carry stolen loot at full speed
**File:** `ShopService.luau:48-61, 139-145`; `TheftService.luau:149-158`

`applySpeedCoil` (on `CharacterAdded` and on `onOwnershipChanged`, which fires on every join
refresh) sets `WalkSpeed = 24` unconditionally. If `rt.carrying ~= nil` at that moment the
slowdown is undone. **Fix:** `applySpeedCoil` reads `GameState.runtime(player).carrying` and
multiplies by `carrySpeedMult`, or TheftService owns a single `applyWalkSpeed(player)` that both call.

### P1-11  `CodesService.redeem` returns `"ok"` even when the `RedeemedCodes` stamp failed to write → reward granted, code reusable next session
**File:** `CodesService.luau:227-230`

`DataService.update` returns false when the profile was released mid-redeem; the return is
ignored, cash was already granted, the per-player stamp is lost. The global counter was
incremented so the cap still holds, but the player gets the code again next session.
**Fix:** stamp first, grant second (the existing `applyReward` failure path already un-stamps),
or check the update's return and `releaseGlobalUse` + return `"invalid"`.

### P1-12  Belt double-buy: two `Buy(i)` in one frame both pay and both receive the same item
**File:** `SpawnService.luau:279-345`

`buy()` reads `slot.item` (297) and `slot.price` before the yield at `IncomeService.spend` (303);
`clearSlot(slot)` is after (313). The rate limit allows 6 per 5 s. Two calls from one client in
the same frame both pass `slot.item ~= nil`, both yield in `spend` (the mutex serialises them;
both succeed if cash ≥ 2×price), then both `clearSlot` and both `placeItem(player, item, 0)` with
the **same** `item` table (same `uid`). Result: two profile entries, double charge, both earn
income. Two *different* players can race it the same way (each pays, each gets a copy).

**Repro:** cash ≥ 2×price; `for i=1,2 do Remotes.Buy:FireServer(1) end`.
**Fix:** claim the slot synchronously before yielding — `local item = slot.item; clearSlot(slot)`
before `spend`, and `fillSlot(slot, item)` back on failure (or a `slot.claimedBy` flag).

---

## P2 — hardening

### P2-1  No server-side position history
Root cause of P0-1/P1-3. The 10 Hz heartbeat in `TheftService.checkTouches` already iterates
carriers; extend it to all players, store last position + time, and reject actions where the
player moved more than `maxSpeed * dt * 2` since the last sample.

### P2-2  `IncomeService.placeItem` / `pocketAdd` trust whatever `OwnedItem` they are handed
Safe today only because every caller passes server-created items. Add a uid registry (or at
least `assert(string.find(item.uid, "^%d+_%d+$"))`) so a future remote cannot smuggle an item.

### P2-3  `Pocket` is unbounded → profile can grow past the DataStore key limit → save failures → data loss
`SpawnService.buy` pockets when full with no cap. Cap pocket (e.g. 64) and refuse the purchase
(refund) when full.

### P2-4  `Leaderboards.submit` floors `Cash` (up to `Economy.CAP = 1e30`) into an OrderedDataStore
OrderedDataStore values are integers ≤ 2^63; `math.floor(1e30)` fails `UpdateAsync` every flush
for any player past ~9.2e18, with `pending` re-queued forever. Clamp to `2^53 - 1` or submit a
scaled value.

### P2-5  `DataService.loadPlayer` keys `loading`/`profiles` by `Player` instance, not `UserId`
A leave + rejoin to the same server while `StartSessionAsync` is still waiting starts a second
session for the same key; ProfileStore steals the first, `onProfileReleased` fires for the old
instance and the *new* player is kicked with "loaded on another server". Key by `UserId`.

### P2-6  VIP lock bonus is applied twice
`GameConfig.luau:217` `vipBonusSeconds = 10` **and** `:263` `grant.lockBonusSeconds = 10`;
`LockService.durationFor` adds both when `grant.vip`. VIP gets +20 s, docs say +10 s.

### P2-7  `processReceipt` returns `NotProcessedYet` for unknown product ids forever
A product retired from the catalog becomes a permanent retry on every join for affected players.
Keep a `retiredProductIds` set that returns `PurchaseGranted` with a log line.

### P2-8  Nonce index is wrong when a nonce-protected remote has optional trailing args
`Net.luau:251` reads `args[#def.schema]`; if the client omits an optional arg the nonce sits at
`args[argCount]`. No remote uses `nonce = true` yet. Require `argCount == #def.schema` when
`def.nonce`.

### P2-9  `AntiExploit.kicked` is never pruned
One entry per kicked `UserId` for the server lifetime; `report()` walks it every 60 s. Prune in
the sweep loop.

### P2-10  `LiveOps.onMessage` trusts any `PFS_LiveOps` message
Fine in production (MessagingService is server-only) but a Studio Team Create session on the same
universe can start events on live servers. Gate on `game.PlaceId` or a config secret.

### P2-11  BuildHealth reports placeholder product ids as WARN only
A prototype promoted with any id still 0 ships a dead shop (`Monetization.prompt` returns false)
and reads PLAYTEST READY. Make it a BLOCKER when not in Studio.

### P2-12  Owner-touch drop is symmetric to P0-1
`checkTouches` uses both characters' client-reported positions; the victim can teleport onto the
thief. Acceptable (favours the defender), but falls out of P2-1 for free.

### P2-13  `defineFunction` with no handler is not caught by BuildHealth
`Net.ready()` verifies instances exist, not that `OnServerInvoke` was assigned. A game that
defines `Code_Redeem` in `Remotes.luau` but forgets `CodesHook` ships a hanging RemoteFunction.
Track handler assignment in `Function.OnServerInvoke` and report unset ones.

---

## P3 — nits

- **P3-1** `scripts/rbx_cloud.py:224-228` regex expects `UniverseId = n` (PascalCase); every
  GameConfig and `Config.defaults` use `universeId` (camelCase). `publish --game <slug>` will always
  say "UniverseId/PlaceId are 0" unless `--universe/--place` are passed. Tests only cover PascalCase.
  Verified: `parse_game_config(template)` → all `None`.
- **P3-2** `rbx_cloud.py:147-153` dry-run redacts only `x-api-key`; an `Authorization` header would
  print in full (verified). Redact by a name set.
- **P3-3** `rbx_cloud.py:166-168` honours `Retry-After` only when all-digits; the HTTP-date form falls
  back to exponential backoff (acceptable).
- **P3-4** `rbx_cloud.py:280-298` multipart `filename` is inserted unescaped; `a"b.glb` produces a
  malformed header (verified). Escape `"` and strip CR/LF.
- **P3-5** `safety_gate.py` known limitations (do not fix): `"dis" .. "cord"`, `string.char`,
  `utf8.char`, `string.reverse`, runtime `string.format` all bypass the literal scan. Also
  `rbx_check.sh` passes `--include-templates` only when asked, so `games/_template` is not scanned on
  a normal commit (packages are).
- **P3-6** Doc drift: ARCHITECTURE §5 claims `AntiExploit` has "teleport-speed check hooks" (none);
  §6 names a "Notifications" controller (it is `ToastController`); `DataService.getAsync` /
  `kickIfUnloaded` are undocumented.
- **P3-7** `Admin_Command`, `Leaderboard_Cash`, `LiveOps_State` are each defined in two places
  (`Remotes.luau` and the core module). `Net.register` returns the first and silently ignores the
  second's schema/rate. Assert equality on re-register.
- **P3-8** `EventHooks.nextSaturdayWindow` hard-codes EDT (UTC-4). US DST ended today
  (2026-11-01); "2 PM ET" is now UTC-5, so the window fires at 1 PM ET until March.
- **P3-9** `GameState.newUid()` = `os.time() .. "_" .. counter`; the counter is per-server so two
  servers can mint the same uid in the same second. Only used for model attributes today; if uids
  ever become a dedupe key (P2-2) use `HttpService:GenerateGUID`.
- **P3-10** `Economy.rebirthCost` clamps to `CAP` at n ≈ 31 while `rebirthMultiplier` keeps growing
  linearly; not exploitable (cash resets to 50 on rebirth) but the curve goes flat. Design note.

---

## Luau-reviewer 22-check list (template tree)

```
LUAU REVIEW — games/_template + packages — 2026-11-01
BLOCKING FAILS: 2
 1. FAIL §3.3  TheftService.luau:149-158 / SpawnService.luau:293 — server trusts client WalkSpeed and root Position with no velocity check (P0-1, P1-3)
 2. FAIL §3.11 Bootstrap.client.luau:29 + LiveOps.luau:455 + Leaderboards.luau:458 — single-shot server pushes can precede the client's deferred OnClientEvent (P1-9)
NON-BLOCKING: 3
 - WARN 20 OK: SPAWN_PERIOD 20 s, LOCK_BASE 60 + 10/rebirth, server size 6
 - WARN 21 games/_template — no `leaderstats` anywhere; theftBounty = 0 so the payout rule is unmeasurable
 - WARN 22 games/_template/src/shared/GameConfig.luau:248-326 — every pass/product id = 0 (expected for a template; BuildHealth only WARNs, see P2-11)
PASSES: 1,2,4,5,6,7,8,9,10,12,14,15,16,17,18,19   N/A: 13
VERDICT: FAIL (fix P0-1..3, P1-12, P1-9 and re-run)
```

---

## Top 10 things done right (do not regress these)

1. **`Schema.checkArgs` rejects extra arguments and counts trailing nils** (`Net.luau:349`,
   `Schema.luau:347-362`). Every number is finite-checked, tables are closed by default, depth is
   capped at 8, strings default to max 256. Better than most production Roblox nets.
2. **Rate limiter is a true sliding window keyed by `UserId`**, reset on leave via
   `DataService.releasePlayer → Net.forgetPlayer`; window arrays are bounded by `count`.
3. **Nonces are single-use, TTL'd, capped at 32/player, and `PFSNonce` is itself rate-limited**
   (10/5 s). The decayed-score model (half-life 60 s, threshold 100) means one schema violation
   (weight 10) never kicks anyone.
4. **The server never calls `InvokeClient`**, and client `InvokeServer` has a timeout and never
   throws — a hostile client cannot hang the server and a slow server cannot hang a controller.
5. **Every cash mutation goes through `IncomeService.addCash/spend` under the per-player mutex**,
   with `Economy.clampCurrency` on every write and `canAfford` rejecting NaN/inf;
   `expectCurrencyJump` is wired for grants > 1000.
6. **Receipt dedup reads `LastSavedData`, not `Data`**, and `PurchaseGranted` is withheld until the
   id is in the saved snapshot. The *direction* is right; P0-3 is about *what* is recorded.
7. **`ProcessReceipt` is assigned exactly once**; `paidRandom` is re-gated server-side at grant
   time regardless of how the prompt was reached; PolicyService fails closed; `RewardedVideo`
   verifies `ProductPurchaseChannel.AdReward` before paying.
8. **`PlotService.release` defers `clearRuntime`** so `TheftService`'s `PlayerRemoving` still sees
   `rt.carrying`; `LockService` cancels expiry threads on leave; `Init (no yields) → Start` is
   respected in every service I read; Bootstrap aborts on a failed `Init`.
9. **Pure modules are genuinely pure and tested**: `Rarity` (luck < 1 → 1, all-zero weights →
   uniform, empty → error, float tail handled), `Mutations` (odds normalised when the boosted sum
   > 1), `Appointment` (advances `_lastIndex` *before* dispatch so a yielding tick cannot
   double-fire; `skipped` reported; `countdown(-5)` clamps), `Format` (floors, never rounds up;
   ≥ 1e66 via `%.2e`; negatives and NaN handled), `RateLimiter`, `Economy` (CAP clamping on every
   path), `Schema`.
10. **UI kit never sets `TextScaled`**; every `ScreenGui` gets `DisplayOrder` from one ZIndex
    ladder; `Modal` restores `GuiService.SelectedObject` on close and clears it if it was inside;
    `Toast` queue is capped at 12 with `maxVisible = 3`; `SpawnRevealController` declares
    `MAX_FLASHES_PER_SECOND = 2` and enforces it with a real sliding window; every decorative
    tween checks `Theme.reducedMotion()`; `Responsive.textSize` floors at 14/18.

Also confirmed clean by grep + read: no `wait(`/`spawn(`/`delay(`; no `_G`/`shared`; no raw
`Instance.new("RemoteEvent")` outside Net; `DataStoreService` only in `CodesService`/`Leaderboards`
(ordered stores, not profiles); no legacy `Chat`; R15 in project json; `ChatVersion =
TextChatService`; no URLs/social strings anywhere including runtime-built ones (`Admin.sanitize`
strips links from `announce`/`kick` text before it reaches a toast); `.Parent` is set last in every
builder (`GameState.buildItemModel`, `PlotService.buildPlot`, `SpawnService.buildBelt`, every UI
component).

---

## Appendix — checked and found safe

- **Theft of own plot:** `denyReason` returns "That's your own base." `Steal` schema bounds
  `plotIndex` to server size; `ownerOf` nil → early return.
- **Theft while locked:** `isPlotLocked` in `denyReason` (modulo the P1-6 window).
- **Deliver without carrying:** `rt.carrying == nil` → return. Delivery into another player's plot
  is impossible (`plotOf(thief)` only).
- **Rebirth without affording:** `spend` under mutex; `inFlight` blocks a second rebirth.
- **Free pass via `grantPassLocally`:** admin-only; `Admin.isAdmin` checks `adminIds` or Studio; a
  non-admin firing `Admin_Command` is flagged +2 and ignored.
- **`HUD_State` leaking other players' data:** `buildState` is per-player, `FireClient` only.
  `Spawn_Reveal`/`Toast` broadcasts carry item names only. `Leaderboard_Cash` carries
  userId/name/value for top 25 — public by design.
- **Unreliable events:** supported by Net, unused. Fine.
- **Migrations:** sorted ascending, unique asserted, a failed `up` stops the chain and leaves
  `Meta.version` below it so the next load retries. `Reconcile` runs before migrations (ProfileStore
  semantics; acceptable).
- **`BindToClose` order:** DataService registers at `Start` (boot); ProfileStore registers inside a
  `task.spawn` that waits for `DataStoreState`, so DataService's handler (fires `onReleased`, marks
  intentional, `EndSession`) runs first and ProfileStore's then waits on all save jobs. Correct.
- **`forgetReceipt` on failure paths:** called on `not granted`; deliberately **not** called when
  `persist()` returns false (the record must stay so the duplicate branch confirms later). Correct —
  the flaw is P0-3, not a missing `forgetReceipt`.
- **`Place` remote atomicity:** `pocketTake` runs `table.remove` under the mutex; a second
  concurrent `Place(index)` gets nil. Safe.
- **`CodesService` in-flight guard:** `inFlight[player]` is set before any yield; a second
  concurrent redeem is rejected. Safe (P1-11 is the post-grant stamp, not the guard).
- **`GroupPerk` with `groupId = 0`:** every check returns false; no listener, no loop. Safe.
