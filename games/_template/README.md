# games/_template — the steal / base / lock prototype

A complete, buildable, playable prototype of the loop the research identified as table stakes
(docs/ARCHITECTURE.md §6): buy creatures off a shared conveyor, place them in your plot, lock
your base, steal from open bases, rebirth for permanent multipliers, offline accrual, a globally
synced restock, codes, passes and dev products. Everything is procedural code: zero binary
assets, so `rojo build` works on a clean checkout.

## Start a prototype

```bash
cp -r games/_template games/<slug>          # lowercase-kebab slug, e.g. steal-a-sprout
# edit games/<slug>/src/shared/GameConfig.luau  (see below)
# edit games/<slug>/default.project.json      -> "name": "<slug>"
bash scripts/rbx_check.sh --game <slug>       # must PASS before the first commit
rojo serve games/<slug>/default.project.json  # then Rojo "Connect" in Studio
```

`GameConfig.luau` is the ONLY file a prototype must edit to change theme, items, prices,
odds, timers, products and codes:

| Block | What to change |
|---|---|
| `game` | `name`, `slug`, `universeId`, `placeId`, `groupId`, `serverSize` (also set `Players.MaxPlayers` in the project json), `adminUserIds` |
| `theme` | `creatureNoun`, `pluralNoun`, `currencyName`, `currencyIcon`, `spawnerName`, `baseNoun` — every HUD string reads these |
| `items` | the roster: `key`, `name`, `rarity` (core `Rarity.tiers` name), `income`/s, `price`, `weight`, `luckAffected`, placeholder `shape` + `rgb`. Original names only (A-6). |
| `spawn` | `itemPeriodSeconds` (belt roll), `restockSeconds` (synced Appointment), `restockMinRarity`, `beltPositions` |
| `plot` / `lock` / `theft` / `economy` | slots per rebirth, lock seconds, anti-grief knobs, rebirth cost curve, offline cap |
| `products` | pass/product ids from the Creator Hub (0 = placeholder; BuildHealth warns) |
| `codes` | `{ code, reward = { cash = n } or { item = key, mutation = name }, maxUses, expiresAt }` |
| `audio` | asset ids from `assets/ledger.csv`; id 0 is skipped (silent) |

Game-specific code that is not config goes in `games/<slug>/src/**`. Changes to core go in
`packages/core` with a Lune test.

## What is in here

```
default.project.json         ARCHITECTURE §2 mapping + Lighting/Atmosphere/StarterPlayer/Players props
src/shared/GameConfig.luau   the one config file
src/shared/Remotes.luau      every remote with Schema + rate (client and server both require it)
src/server/Bootstrap.server.luau       Init-all then Start-all, fixed order, BuildHealth wiring
src/server/services/
  GameState      profile template, runtime records, placeholder creature model builder
  PlotService    procedural map: baseplate, plaza, N plots (floor, walls, door, 16 slot pads, sign)
  IncomeService  wallet, 1 Hz income, offline accrual, item placement, 2 Hz HUD_State push
  SpawnService   shared conveyor (8 pads), 20 s rolls, 300 s synced Restock with a Rare+ guarantee
  LockService    base lock countdown, cooldown, door collision (owner passes, others bounce)
  TheftService   steal / carry / drop / deliver + newbie aura, theft cap, underdog shield
  RebirthService cost via Economy.rebirthCost, reset, +slot, +multiplier
  ShopService    Monetization + RewardedVideo wiring, product effects, Shop_Prompt
  CodesHook      CodesService + Code_Redeem function
  AdminHooks     real implementations behind /pfs commands (+ restock, pass, profile, wipe)
  EventHooks     event mutation tiers, weekly AdminAbuse window, LiveOps -> Toast
  Mark           [PFS-MARK] printer
src/client/Bootstrap.client.luau       config, remotes, audio, controller lifecycle
src/client/controllers/
  SettingsController   reduced motion + volumes (LocalPlayer attributes)
  ToastController      Toast host + `Toast` remote
  HUDController        UI.HUD + HUD_State sync + Codes/Pocket modals
  ShopController       UI.ShopGrid from Products.toClient
  LeaderboardController Leaderboard_Cash panel
  SpawnRevealController rarity highlight + particles (≤ 2 flashes/s, never white)
  ChatCommandController /pfs and /admin TextChatCommand -> Admin_Command
  TutorialController   no tutorial: one goal + threat banner for 6 s
src/workspace/          Map folder with a transparent neutral SpawnLocation (plots respawn players)
```

## Playtest and the regression markers

Server services print `[PFS-MARK] <step> ok <detail>` at the moments the Studio MCP recipe
(`.claude/skills/pfs-roblox-studio/SKILL.md` §3) greps for. Missing marker = fail.

| Marker | Printed when | How to trigger in Studio |
|---|---|---|
| `boot ok <health>` | 6 s after Bootstrap, with the BuildHealth status | start play |
| `join ok <n> players, <n> remotes` | same moment | start play |
| `data ok cash=… items=… rebirths=… loads=…` | profile loaded + rendered | start play (Studio uses ProfileStore mock without API access) |
| `purchase ok <item> <cash_after>` | first conveyor purchase this session | walk to a belt pad, press the prompt (give cash with `/pfs cash 100000` first) |
| `place ok <item> slot<n>` | first placement | happens with the first purchase (auto-place) |
| `income ok <value>` | income/sec first becomes > 0 | place anything |
| `lock ok <mm:ss> remaining` | lock activated | LOCK button or the door prompt |
| `lockexpired ok` | lock countdown hit zero | wait, or `/pfs lock 3` |
| `theftstart ok <item> from plot<n>` | item picked up from an open base | second client: steal prompt on an enemy pad |
| `theft ok <item> slot<n>` | carried item delivered | walk home, deliver prompt on your floor |
| `leave ok item returned` | carrier left mid-carry | kick the carrier from the Server datamodel |
| `rebirth ok x<mult>` | rebirth performed | REBIRTH button (`/pfs cash 1000000` first) or `/pfs rebirth` |
| `offline ok <cash> for <duration>` | offline accrual applied on join | `/pfs offline 3600` or rejoin after income |
| `code ok <CODE>` | code redeemed | CODES -> `WELCOME` |
| `pass ok <key>` | pass ownership changed | `/pfs pass vip` (session grant) |
| `shop ok <n> passes <n> products` | ShopService started | start play |

The recipe's `latejoin` and `console` markers are produced by the playtester, not by the game:
`latejoin` is a `[PFS-MARK] latejoin fail` only when PlotService finds no free plot.

Chat commands go through `/pfs <cmd>` (alias `/admin`). `!cmd` in chat also works for admins but
is visible to the room. `/pfs help` lists everything.

## Anti-grief defaults (GameConfig.theft)

- Newbie aura 24 h: thieves take 5% of cash, never creatures.
- Theft cap: 3 successful thefts per victim per 24 h (profile `TheftLog`).
- Underdog shield: bottom 25% of server net worth is immune unless they stole in the last 24 h.
- Drop on hit: the owner touching the carrier returns the item; death or leaving returns it too.

## Known placeholders

- All product/pass ids are 0 and `universeId`/`placeId`/`groupId` are 0 — BuildHealth reports
  `PLAYTEST READY` until they are filled.
- Creature models are colored primitives with eyes; swap `GameState.buildItemModel` for
  ledger'd meshes.
- Audio ids are 0 (silent). Fill from `assets/ledger.csv` rows.
