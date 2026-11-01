# Backlog — pfs-roblox

Requested core changes from the template build (Nov 1 2026). None blocking; worked around in the template.

- [ ] `Net.exists(name)` + a documented "re-declaring an event name is safe" note (template re-declares `Admin_Command`, `Leaderboard_Cash`, `LiveOps_State` for typed client access).
- [ ] `Admin.Hooks.addCash` should carry a sku/transaction channel so `Analytics.economy` tags admin grants consistently.
- [ ] `Monetization` funnel step for FirstRobux is hard-coded to 6; take the `AnalyticsEvents.FunnelStep` table through deps.
- [ ] `Leaderboards.define` option `read: (data) -> number` so boards on derived stats (income/sec, rebirths) don't need a manual submit loop.
- [ ] Core `Input.reducedMotion()` mirroring `GuiService.ReducedMotionEnabled` (ui `Theme.setReducedMotion` is the hook today).
- [x] `DataService.beforeRelease(fn)` running inside release before `EndSession` — shipped 2026-11-01 (review P1-5); the template's LastSeen stamp is now a 30 s backup.
- [ ] `Log.try(fn)` helper to remove the `pcall(function() … end)` boilerplate luau-lsp strict forces.
- [ ] Studio-verified items from the build reports: ProfileStore session-steal path (rejoin on a second server), `StarterPlayer.GameSettingsAvatar` readability in BuildHealth, AnalyticsService custom-field shape landing in Creator Hub, `Net.nonceFunction` round trip, ad-reward receipt carrying `ProductPurchaseChannel`, `Input` phone threshold (<660 px short edge), Blender 5.2 operator names in `scripts/assets/decimate.py`.

## Contract changes from the 2026-11-01 independent review (shipped; see docs/reviews/2026-11-01-fix-log.md)

ARCHITECTURE.md §5 was not edited in this pass (owner-only file); these entries are the
authoritative description until it is updated.

- **Receipt contract 2026-11 (P0-3).** `Data.Receipts[purchaseId] = { at = os.time(), granted = bool }`
  (legacy bare-number entries are read as granted). Products should define
  `applyGrant(data, player, product, receipt) -> boolean` (runs INSIDE the DataService.update that
  writes `{granted=false}` and flips it to `true`; must not yield or call DataService; validate
  first, mutate last) and optional `afterGrant(player, product, receipt)` (render/toast after the
  commit). `onPurchase` / `setDefaultGrant` still work as a legacy, non-atomic path (pending record →
  hook → granted record). A `granted=false` record on retry re-runs the grant. `PurchaseGranted` only
  when `LastSavedData` holds the id with `granted=true`. `forgetReceipt` only after a definitive
  failure (policy block, no handler, hook false/error), never after success and never because the
  player left; it refuses to drop a granted record. Prune stays at 500 (pending entries pruned last).
  New: `DataService.receiptStatus(player, id) -> "none"|"pending"|"granted"`; pure helpers in
  `shared/Receipts.luau`.
- **Unknown product ids (P2-7).** `NotProcessedYet` at most 3 times per receipt id (in-memory, per
  server), then `Log.error` + `PurchaseGranted` so a retired product cannot loop forever. A product
  removed from the catalog while receipts are outstanding is therefore acknowledged without a grant;
  keep retired products in the catalog until their receipts drain if they must still be honoured.
- **DataService (P1-1, P2-5, P1-5).** Sessions keyed by UserId with Player-identity checks; the update
  lock is `shared/Mutex.luau` (hand-off on release, `close()` wakes queued updates with false on
  release). `update(fn)` must not call `update` for the same player (not re-entrant).
  `beforeRelease(fn(player, profile)) -> unregister` runs inside release before EndSession, errors
  isolated.
- **CodesService.Init(definitions, applyReward, afterReward?) (P1-11).** `applyReward` is now
  `(data, player, reward, code) -> boolean` and runs inside the update that stamps `RedeemedCodes`;
  any failure decrements the global count and returns `"invalid"` (or `"used"` on a race).
- **AntiExploit movement (P0-1, P1-3).** `watchMovement(player, { maxSpeed })` (10 Hz, 10-sample ring,
  horizontal path speed), `expectTeleport(player, seconds?)`, `wasNear(player, position, radius)`,
  `maxSpeedOf(player)`, `speedExceeded` (= `Movement.speedExceeded`). ARCHITECTURE §5's
  "teleport-speed check hooks" is now true.
- **Net (P1-9, P2-8).** Core `PFS_Ready` event (rate 1/10 s, deduped per Player); server
  `Net.onClientReady(fn) -> unsubscribe`, `Net.isClientReady`; client `Net.resolveAll()`,
  `Net.signalReady()`, `ClientNet.ready()`; `ClientNet.load` now resolves every remote before
  returning. Nonce-protected calls must carry exactly `#schema` args with the nonce last.
- **New pure core modules:** `Movement`, `TheftRules`, `Receipts`, `Mutex`; `Economy.orderedValue`
  (`Leaderboards` clamps to 2^53-1, P2-4); `Appointment.nextWeeklyUtc`.
- **BuildHealth (P2-11).** Placeholder product ids are a BLOCKER when `GameConfig.game.placeId ~= 0`,
  WARN otherwise.

### Follow-ups found while fixing (not done)

- [ ] ARCHITECTURE.md §5/§6: fold in the contract changes above (owner edit).
- [ ] P2-2 uid registry / P3-9 GUID uids (needed before uids become a dedupe key).
- [ ] P2-10 gate `LiveOps.onMessage` on a config secret; P2-13 BuildHealth check for `defineFunction` without a handler; P3-7 assert equal schema on Net re-register.
- [ ] Studio-verify: same-server rejoin while a session is still ending (`StartSessionAsync` "already loaded" retry path), `PFS_Ready` ordering on a throttled client, movement false-positive rate on high-ping mobile (tune `GameConfig.movement.tolerance`).
