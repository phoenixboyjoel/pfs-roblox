# Backlog — pfs-roblox

Requested core changes from the template build (Nov 1 2026). None blocking; worked around in the template.

- [ ] `Net.exists(name)` + a documented "re-declaring an event name is safe" note (template re-declares `Admin_Command`, `Leaderboard_Cash`, `LiveOps_State` for typed client access).
- [ ] `Admin.Hooks.addCash` should carry a sku/transaction channel so `Analytics.economy` tags admin grants consistently.
- [ ] `Monetization` funnel step for FirstRobux is hard-coded to 6; take the `AnalyticsEvents.FunnelStep` table through deps.
- [ ] `Leaderboards.define` option `read: (data) -> number` so boards on derived stats (income/sec, rebirths) don't need a manual submit loop.
- [ ] Core `Input.reducedMotion()` mirroring `GuiService.ReducedMotionEnabled` (ui `Theme.setReducedMotion` is the hook today).
- [ ] `DataService.beforeRelease(fn)` running inside release before `EndSession` (template stamps `LastSeen` at 1 Hz as a workaround).
- [ ] `Log.try(fn)` helper to remove the `pcall(function() … end)` boilerplate luau-lsp strict forces.
- [ ] Studio-verified items from the build reports: ProfileStore session-steal path (rejoin on a second server), `StarterPlayer.GameSettingsAvatar` readability in BuildHealth, AnalyticsService custom-field shape landing in Creator Hub, `Net.nonceFunction` round trip, ad-reward receipt carrying `ProductPurchaseChannel`, `Input` phone threshold (<660 px short edge), Blender 5.2 operator names in `scripts/assets/decimate.py`.
