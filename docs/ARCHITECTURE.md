# pfs-roblox — architecture and conventions

Repo: `C:\PFS\projects\pfs-roblox` (one git repo; house rules in `C:\PFS\CLAUDE.md` apply).
Purpose: the shared machine behind every Phoenix Feather Roblox prototype — one `packages/core`
library, one game template, one set of scripts — so a new trend prototype is a 1–3-day build.
Strategy and gates: Project doc `00-Roblox-AI-Studio-Playbook.md` (assumptions A-1…A-12 are binding).

## 1. Layout

```
pfs-roblox/
  CLAUDE.md                 agent rules (<200 lines)        .claude/settings.json   permission rules + hooks
  rokit.toml wally.toml     pinned toolchain                .claude/skills/         pfs-roblox-studio, trend-prototype
  selene.toml stylua.toml .luaurc .vscode/settings.json
  packages/
    core/src/shared/        ModuleScripts usable on client AND server (pure logic, configs, Net schemas)
    core/src/server/        server-only ModuleScripts (data, monetization, admin, analytics)
    core/src/client/        client-only ModuleScripts (input, HUD glue)
    core/tests/             Lune tests for pure modules (`lune run scripts/test`)
    ui/src/                 Theme, Components, Responsive (client ModuleScripts)
  games/
    _template/              copy to games/<slug>/ to start a prototype (steal/base/lock loop)
    <slug>/                 one Rojo project per prototype; game-specific code only
  scripts/                  rbx_check, rbx_cloud, assets pipeline, scorecard, scout
  assets/ledger.csv         provenance ledger: one row per asset ID used anywhere
  docs/                     this file, decisions/ (ADRs), checkins/
  _import/                  raw copies of prior projects (gitignored; reference only)
```

Rules: lowercase-kebab file/dir names except Luau modules (PascalCase, `.luau`); no Windows
reserved names (`nul`, `con`, `aux`, `prn`, `com1-9`, `lpt1-9`); paths < 200 chars; binaries and
media never in git (Q:\PFS-Media + ledger row).

## 2. Rojo mapping (every game's default.project.json)

```
ReplicatedStorage.PFS.Shared   <- ../../packages/core/src/shared
ReplicatedStorage.PFS.UI       <- ../../packages/ui/src
ServerScriptService.PFS.Server <- ../../packages/core/src/server
ReplicatedStorage.PFS.Client   <- ../../packages/core/src/client
ReplicatedStorage.Game.Shared  <- src/shared        (game configs, schemas)
ServerScriptService.Game       <- src/server        (Bootstrap.server.luau + services/)
StarterPlayer.StarterPlayerScripts.Game <- src/client (Bootstrap.client.luau + controllers/)
ReplicatedStorage.Remotes      <- Folder, created by Net at runtime
```

Rojo file suffixes: `*.server.luau` = Script, `*.client.luau` = LocalScript, `*.luau` = ModuleScript,
`init.luau` = folder-as-module, `init.meta.json` for class/props. Roblox Script Sync is NOT used.

## 3. Luau conventions (enforced by rbx_check)

- First line `--!strict` in every file. Type every public function.
- `task.wait/spawn/delay/defer` only. `wait()`, `spawn()`, `delay()` are banned (selene + grep gate).
- Server authority: the server owns every number. Client sends intents; server validates, mutates,
  replicates. No client-side currency math is trusted.
- Every RemoteEvent/RemoteFunction goes through `Net` with a schema and a rate limit. No raw remotes.
- Set `.Parent` last when building instances. Never yield inside `ProcessReceipt` beyond data ops.
- Modules return a table; no `_G`, no `shared`, no global registries. Services are required by path.
- Service lifecycle: `Init(...)` (wire, no yields) then `Start()` (connect, loops). Core server modules
  take their dependencies through a `deps` table (DataService, Analytics, Log, Net, Config, AntiExploit,
  Schema) rather than requiring each other at load time (ADR-0002). Bootstrap calls
  Init on all, then Start on all, deterministic order from a list.
- Errors: `pcall` every Roblox service call that can fail (DataStore, MarketplaceService,
  AnalyticsService, AdService, MemoryStore, MessagingService); log via `Log`.
- Numbers: income values can exceed 2^53 — use `Format.abbrev` for display and keep arithmetic in
  plain doubles; cap stored currency with `Economy.CAP` (1e30).

## 4. Hard safety rules (playbook A-4) — rbx_check fails the build on violation

- R15 only (`StarterPlayer.AvatarType = R15`, `MorphToR15` in project json). No R6 toggle.
- No URL, no "discord", "dsc.gg", "youtube.com", "twitter", "x.com", "tiktok" in any string literal
  that reaches UI or chat. Social links live only in Roblox experience/community settings.
- No feed + autoscroll + reward mechanic (no "watch to earn" UI).
- No real-money or Robux prize contests in any UI text.
- Every VFX module declares `MAX_FLASHES_PER_SECOND <= 3` and no full-screen white flashes.
- TextChatService only; never `Chat` legacy.
- Never ship a game named or themed on a brainrot meme with an identifiable creator, Skibidi,
  Labubu, or any licensed IP (A-6). `scripts/rbx_check` has a banned-terms list.

## 5. packages/core API contracts (what each module exports)

### shared/
- `Net` — `Net.defineEvent(name, schema, opts) -> Event` (server: `FireClient/FireAllClients/FireExcept/
  OnServerEvent`; client: `FireServer/OnClientEvent`),
  `Net.defineFunction(name, reqSchema, resSchema, opts)`. `schema` is a validator table built from
  `Schema` (`Schema.number{min,max,integer}`, `Schema.string{max,pattern}`, `Schema.enum{...}`,
  `Schema.table{fields}`, `Schema.optional(v)`, `Schema.instanceOf(className)`). `opts.rate =
  {count, perSeconds}` is enforced per player on the server; violations are counted by
  `AntiExploit`. Remotes are created lazily under `ReplicatedStorage.Remotes`.
- `Schema` — validators above; `Schema.check(validator, value) -> ok, err`.
- `RateLimiter` — `RateLimiter.new(count, perSeconds)`; `:allow(key) -> boolean`; sliding window;
  `:reset(key)`. Pure, Lune-testable.
- `Economy` — `CAP`, `Economy.computeIncome(base, mutation, traits, rebirthMult, passMult)` =
  `base * (mutation + sum(traits)) * rebirthMult * passMult`; `Economy.rebirthMultiplier(n)`;
  `Economy.rebirthCost(n)` (geometric, config-driven); `Economy.canAfford`.
- `Rarity` — `Rarity.roll(table: {name, weight}[], luck: number) -> entry`; luck scales weights of
  entries flagged `luckAffected`; `Rarity.tiers` default 7-tier list with colors (Common…Secret).
- `Mutations` — `Mutations.rollNatural(odds)`: default Gold 10% ×1.25, Diamond 5% ×1.5, Rainbow 1%
  ×10; event tiers only via `LiveOps`. `Mutations.multiplier(name)`.
- `Appointment` — synced global timers: `Appointment.new(name, periodSeconds)`; `:remaining()`,
  `:onTick(fn)`, `:phase()`; server-authoritative clock via `workspace:GetServerTimeNow()`, epoch
  aligned so every server restocks in the same second. Lock timers: `Appointment.countdown(sec)`.
- `Format` — `abbrev(n)` (1.2K, 3.4M, 5.6B, T, Qa, Qi, Sx, Sp, Oc, No, Dc), `clock(sec)`,
  `percent`, `commas`.
- `Signal` — minimal typed signal (`new`, `:Connect`, `:Once`, `:Fire`, `:Wait`, `:Destroy`).
- `Trove` — cleanup helper (`:Add`, `:Connect`, `:Clean`).
- `Log` — `Log.info/warn/error(tag, msg, data?)` with prefix `[PFS]` and ring buffer for
  BuildHealth; `Log.setSink`.
- `Config` — `Config.get(path)`: reads the game's `src/shared/GameConfig.luau` merged over core
  defaults; typed accessors.
- `Codes` (shared half) — code string validation; server half in `server/CodesService`.

### server/
- `DataService` — wraps vendored `ProfileStore` (loleris, Apache-2.0; `server/vendor/`). `DataService.Init({
  storeName, template, migrations?, autosaveSeconds?, kickOnFail? })`, `DataService.get(player) -> Profile?`, `DataService.update(player, fn)`,
  `DataService.onLoaded(fn)`, `DataService.onReleased(fn)`. Session locking is ProfileStore's;
  autosave 300s; `BindToClose` release; `profile.Data.Meta.version` + ordered migrations;
  receipt dedup store `profile.Data.Receipts[purchaseId] = os.time()` pruned at 500.
- `AntiExploit` — `AntiExploit.flag(player, reason, weight)`, thresholds → kick; sliding windows
  for remote abuse, currency-jump EMA, teleport-speed check hooks; `AntiExploit.nonce()` for
  replay-protected remotes.
- `Monetization` — `Monetization.Init(products)` where `products` lists gamepasses
  `{id, key, kind="pass", onGrant}` and dev products `{id, key, kind="product", onPurchase}`;
  owns `ProcessReceipt` (dedup via DataService, returns `PurchaseGranted` only after persisted);
  `PromptGamePassPurchaseFinished` sync; `Monetization.owns(player, key)`;
  `PolicyService` paid-random-item gate; Premium detection; `Monetization.prompt(player, key)`.
- `RewardedVideo` — `RewardedVideo.Init(placements, deps)`; verified 2026 API: server calls
  `AdService:CreateAdRewardFromDevProductId(id)` + `AdService:ShowRewardedVideoAdAsync(player, reward,
  placementId?)` and the reward arrives through `MarketplaceService.ProcessReceipt` with
  `receiptInfo.ProductPurchaseChannel == Enum.ProductPurchaseChannel.AdReward`; client probes
  `AdService:GetAdAvailabilityNowAsync(Enum.AdFormat.RewardedVideo)`. 13+ only (PolicyService
  `AreAdsAllowed`), daily cap per placement; degrades to a logged no-op if the API is absent.
- `Leaderboards` — `Leaderboards.define(name, {statKey, topN, refreshSeconds, global=true})`;
  OrderedDataStore global (cached, throttled writes) or in-memory per-server; `Leaderboards.top(name)`.
- `Admin` — chat commands `!cmd` from `ADMIN_USER_IDS` + Studio (via `Player.Chatted`; `/` commands
  never reach the server under TextChatService, so the client forwards them on the `Admin_Command` Net event); commands: cash, give, mult,
  event <name> on/off, lock, save, offline, health, kick, announce; every command audited to
  Analytics; `Admin.register(cmd, fn)`.
- `LiveOps` — `LiveOps.schedule(event)` with `{name, startsAt, endsAt, mutationBoost, luckBoost,
  banner}`; cross-server broadcast via MessagingService; `LiveOps.active() -> {}`; reads the
  Roblox Event ID from `Players.PlayerAdded` join data (`GetJoinData().EventId`) for attribution.
- `Analytics` — thin pcall wrapper: `funnel(player, step, name)`, `economy(player, flowType,
  currency, amount, endingBalance, transactionType, sku)`, `custom(player, name, value)`,
  `progression(player, name, status, level)`; names from `AnalyticsEvents` table.
- `CodesService` — `CodesService.redeem(player, code)`; codes table `{code, reward, maxUses,
  expiresAt}`; global use counts via OrderedDataStore; per-player redeemed set in profile.
- `GroupPerk` — `GroupPerk.Init(groupId, perk)`; `GroupService:GetGroupsAsync` cached; re-checked
  every 5 min; grants a small evergreen perk (luck +10% / shop discount) when member.
- `BuildHealth` — self-check at boot: all services started, remotes defined, products resolve,
  `Log` ring buffer; writes a `BuildHealth` attribute on `ServerScriptService` for MCP playtests.

### client/
- `ClientNet` — same `Net` surface with `FireServer`/`InvokeServer`; input debouncers.
- `Input` — unified tap/click/gamepad A for "primary action"; device class detection
  (`phone`, `tablet`, `desktop`, `console`).
- `Audio` — `Audio.play(key, props?)` from the game's AudioConfig (asset IDs from the ledger).

### packages/ui
- `Theme` — palette tokens, fonts (Roblox built-in `Font.fromEnum` only), spacing, corner radius;
  no cyan/magenta default sludge (Forge anti-slop rules).
- `Responsive` — `Responsive.class()` (phone <660px wide, tablet, desktop, console), `scale(px)`,
  safe-area insets, `IgnoreGuiInset` handled, min hit target 44px, min text 14/18/36pt.
- `Components` — `Button`, `Panel`, `Toast`, `Countdown`, `CurrencyPill`, `RarityBadge`, `Modal`,
  `ShopGrid`, `HUD` scaffold (top-left currency, top-right timers, bottom action bar).
  Every component takes a props table and returns the root GuiObject + a Trove.

## 6. games/_template — the steal/base/lock loop (table stakes from the research)

Server services: `PlotService` (assign plot of N slots, expand by rebirth), `SpawnService`
(conveyor/nest: items appear every `SPAWN_PERIOD` seconds; purchase with cash → placed in a free
slot), `IncomeService` (per-slot income/sec via `Economy.computeIncome`, offline accrual capped at
`OFFLINE_CAP_HOURS`), `TheftService` (pick up an item from another plot when its lock is down;
carrier slowed; drop on hit; deliver to own slot; anti-grief: newbie aura 24h = currency-only theft,
theft cap 3/24h per victim, underdog shield), `LockService` (`LOCK_BASE=60s + 10s/rebirth +
VIP bonus`, Appointment countdown), `RebirthService`, `ShopService` (passes 2x Cash, VIP,
one utility item; dev products: cash packs, luck roll), `EventHooks` (LiveOps boosts).
Client controllers: HUD (cash, income/sec, lock timer, rebirth), SpawnReveal (rarity flash),
Shop, Notifications, Settings (reduced motion). Server size 6, R15, TextChatService.
`src/shared/GameConfig.luau` is the ONLY file a new prototype must edit to change theme names,
items, prices, odds, timers.

## 7. scripts contract

- `scripts/rbx_check` (bash + ps1): rojo sourcemap (`--absolute`) → selene → stylua --check → luau-lsp analyze
  (with `.luau/globalTypes.d.luau`) → lune tests → rojo build each game → safety greps (§4) →
  reserved-name/path-length check → mesh triangle gate on `assets/` → agent copies
  (`scripts/checks/agent_mirror.py`: `AGENTS.md`, `.agents/skills/` and `.codex/agents/` match
  their Claude originals) → exit non-zero on any failure.
- `scripts/hooks/pre-commit`: runs `rbx_check.sh` and stops the commit on FAIL. Git does not
  version `.git/hooks`, so each clone turns it on once with
  `git config core.hooksPath scripts/hooks`. It checks the files on disk, not only what is staged.
- `scripts/rbx_cloud.py`: subcommands `publish --game <slug> --mode saved|published`,
  `settings --universe <id> --patch <json>`, `restart --universe <id>`, `smoke --universe <id>
  --place <id> --script <file>` (Luau Execution task, poll, print logs), `logs`. API key from env
  `ROBLOX_OPEN_CLOUD_KEY` only; never from a file in the repo.
- `scripts/assets/`: `meshy_fetch.py`, `decimate.py` (Blender CLI, target ≤10k tris, hard fail
  >20k), `upload.py` (Open Cloud Assets API, polls moderation), `ledger.py` (append row).
- `scripts/scorecard.py`: reads Creator Hub CSV exports in `docs/checkins/exports/` + rbx_cloud
  logs → `docs/checkins/<date>-scorecard.md` with the gate verdicts from the playbook table.
- `scripts/scout.py`: Roblox omni-search + rowatcher/rotrends pages → `docs/scout/<date>.json`
  scored by the entry rule (2–6 weeks since first chart, no dominant 2nd mover, mash-up angle).

## 8. Ownership of IDs and secrets

Universe/place IDs, product IDs and group IDs live in each game's `src/shared/GameConfig.luau`
(committed). API keys live only in environment variables on artemis (never in the repo).
The old Launch a Lucky Block key is never reused.
