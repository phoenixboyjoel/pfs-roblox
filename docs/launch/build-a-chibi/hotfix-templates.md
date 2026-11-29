# Hotfix templates — build-a-chibi

Three things most likely to need doing in the first days. None of these has been run for this
game: there is no universe yet. Commands are from `scripts/rbx_cloud.py --help` and the
repo's admin commands. `<universe>` is the UniverseID minted when Joel first publishes.

Every hotfix: fix on disk, `bash scripts/rbx_check.sh`, publish, restart. Never edit a live
place through the Studio MCP without the same change on disk.

```powershell
$env:ROBLOX_OPEN_CLOUD_KEY = "<from your password manager, never from a file>"
python scripts/rbx_cloud.py publish --game build-a-chibi --mode published
python scripts/rbx_cloud.py restart --universe <universe>
```

## 1. A remote is rate-limiting real players

Symptom: `AntiExploit flag {reason="net:<Remote>:rate"}` in the logs for ordinary players, or
a button that seems to ignore taps.

Every remote's limit is one line in `games/build-a-chibi/src/shared/Remotes.luau`:

```lua
Remotes.Buy = Net.defineEvent("Buy", { Schema.integer({ min = 1, max = BELT }) }, {
	rate = { count = 6, perSeconds = 5 },
})
```

Raise `count`, check, publish, restart. The ones this game added: `Assembly_Discard` (3 per
5 s). Do not raise a limit to hide a client that fires twice; find the double fire.

## 2. Take a developer product off sale

1. Creator Hub: set the product off sale. This is the step that stops new purchases.
2. Remove its entry from `products` in `games/build-a-chibi/src/shared/GameConfig.luau`,
   check, publish, restart. A receipt for an id that is no longer in the catalog gets
   `NotProcessedYet`, so a purchase made in the gap is retried rather than lost.
3. Only after every live server runs the new build, add the id to
   `GameConfig.monetization.retiredProductIds`, so late retries are acknowledged instead of
   retrying forever.

Never do step 3 first: an id on that list is acknowledged without being granted.

## 3. A one-hour double-income event

In game, as an admin (the user ids in `GameConfig.game.adminUserIds`):

```
/pfs event DoubleIncome on 3600
/pfs event DoubleIncome off
```

`/pfs event` with no name lists the events (`LuckRush`, `DoubleIncome`, `AdminAbuse`). The
event reaches every server only when MessagingService is reachable; otherwise it is this
server only, and the boot log says `messaging=false`.

## Also useful

| Need | Command |
|---|---|
| Server health | `/pfs health` |
| Refill the parts line now | `/pfs restock` |
| Give a part or a figure | `/pfs give mochi_legs`, `/pfs give fig:mochi+ember+pixel` |
| One player's state | `/pfs profile <name>` |
| Make it private | `python scripts/rbx_cloud.py settings --universe <universe> --patch '{"visibility":"PRIVATE"}'` |
