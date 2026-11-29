--!strict
-- Bootstrap (server): the one Script in the game. Loads config, defines every remote, builds
-- the deps table, then runs Init on every core + game service and Start on every one, in the
-- fixed order below. BuildHealth records each Start so the MCP playtest can read the verdict.
--
-- Order matters: DataService before anything that reads profiles; ChibiKit before anything
-- that builds a model (its Start waits a few seconds, at most, for the mesh kit); PlotService before
-- IncomeService (plot assignment on join); AssemblyService after both (mannequins stand in the
-- plots, figures are placed through IncomeService) and before SpawnService (buying a part
-- mounts it); LockService before TheftService (lock checks);
-- Admin last among core so every hook target exists; BuildHealth last of all.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage.PFS.Shared
local Server = ServerScriptService.PFS.Server

local Config = require(Shared.Config)
local Log = require(Shared.Log)
local Net = require(Shared.Net)
local Schema = require(Shared.Schema)
local RateLimiter = require(Shared.RateLimiter)
local Mutations = require(Shared.Mutations)
local AnalyticsEvents = require(Shared.AnalyticsEvents)

local DataService = require(Server.DataService)
local AntiExploit = require(Server.AntiExploit)
local Analytics = require(Server.Analytics)
local Monetization = require(Server.Monetization)
local RewardedVideo = require(Server.RewardedVideo)
local Leaderboards = require(Server.Leaderboards)
local Admin = require(Server.Admin)
local LiveOps = require(Server.LiveOps)
local CodesService = require(Server.CodesService)
local GroupPerk = require(Server.GroupPerk)
local BuildHealth = require(Server.BuildHealth)

local TAG = "Bootstrap"

-- 1. Config first: every core default read after this sees the game's values.
local GameConfigModule = ReplicatedStorage.Game.Shared.GameConfig
Config.load(GameConfigModule)
local GameConfig = require(GameConfigModule)
local FigureRules = require(ReplicatedStorage.Game.Shared.FigureRules)
local FigureCatalog = require(ReplicatedStorage.Game.Shared.FigureCatalog)
local Roster = require(ReplicatedStorage.Game.Shared.Roster)

-- 2. Remotes: defining on the server creates the instances before any client can join.
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)

-- 3. Game services (required after Config.load so their module-level reads are correct).
local Services = ServerScriptService.Game.services
local GameState = require(Services.GameState)
local ChibiKit = require(Services.ChibiKit)
local PlotService = require(Services.PlotService)
local IncomeService = require(Services.IncomeService)
local AssemblyService = require(Services.AssemblyService)
local NameDenylist = require(Services.NameDenylist)
local LeaderstatsService = require(Services.LeaderstatsService)
local SpawnService = require(Services.SpawnService)
local LockService = require(Services.LockService)
local TheftService = require(Services.TheftService)
local RebirthService = require(Services.RebirthService)
local SpinService = require(Services.SpinService)
local ShopService = require(Services.ShopService)
local CodesHook = require(Services.CodesHook)
local AdminHooks = require(Services.AdminHooks)
local EventHooks = require(Services.EventHooks)
local Mark = require(Services.Mark)

-- 4. One deps table for everything (ADR-0002).
local deps = {
	DataService = DataService,
	Analytics = Analytics,
	Log = Log,
	Net = Net,
	Schema = Schema,
	Config = Config,
	AntiExploit = AntiExploit,
	RateLimiter = RateLimiter,
	Monetization = Monetization,
	RewardedVideo = RewardedVideo,
	Leaderboards = Leaderboards,
	LiveOps = LiveOps,
	GroupPerk = GroupPerk,
	CodesService = CodesService,
	Admin = Admin,
	BuildHealth = BuildHealth,
	Mutations = Mutations,
}

type Step = { name: string, init: () -> (), start: () -> () }

local steps: { Step } = {
	{
		name = "DataService",
		init = function()
			DataService.Init({
				storeName = GameConfig.data.storeName,
				template = GameState.PROFILE_TEMPLATE,
				migrations = {},
			})
		end,
		start = DataService.Start,
	},
	{ name = "AntiExploit", init = AntiExploit.Init, start = AntiExploit.Start },
	{ name = "Analytics", init = Analytics.Init, start = Analytics.Start },
	{
		name = "Leaderboards",
		init = function()
			Leaderboards.Init(deps :: any)
		end,
		start = Leaderboards.Start,
	},
	{
		name = "LiveOps",
		init = function()
			LiveOps.Init(deps :: any)
		end,
		start = LiveOps.Start,
	},
	{
		name = "GroupPerk",
		init = function()
			GroupPerk.Init({
				groupId = GameConfig.game.groupId,
				perk = GameConfig.group.perk :: any,
				deps = deps :: any,
			})
		end,
		start = GroupPerk.Start,
	},
	{
		name = "ChibiKit",
		init = function()
			ChibiKit.Init(deps :: any)
		end,
		start = ChibiKit.Start,
	},
	{
		name = "PlotService",
		init = function()
			PlotService.Init(deps :: any)
		end,
		start = PlotService.Start,
	},
	{
		name = "IncomeService",
		init = function()
			IncomeService.Init(deps :: any)
		end,
		start = IncomeService.Start,
	},
	{
		name = "AssemblyService",
		init = function()
			AssemblyService.Init(deps :: any)
		end,
		start = AssemblyService.Start,
	},
	{
		name = "SpawnService",
		init = function()
			SpawnService.Init(deps :: any)
		end,
		start = SpawnService.Start,
	},
	{
		name = "LockService",
		init = function()
			LockService.Init(deps :: any)
		end,
		start = LockService.Start,
	},
	{
		name = "TheftService",
		init = function()
			TheftService.Init(deps :: any)
		end,
		start = TheftService.Start,
	},
	{
		name = "RebirthService",
		init = function()
			RebirthService.Init(deps :: any)
		end,
		start = RebirthService.Start,
	},
	{
		name = "SpinService",
		init = function()
			SpinService.Init(deps :: any)
		end,
		start = SpinService.Start,
	},
	{
		name = "LeaderstatsService",
		init = function()
			LeaderstatsService.Init(deps :: any)
		end,
		start = LeaderstatsService.Start,
	},
	{
		-- ShopService owns Monetization.Init/Start and RewardedVideo.Init/Start.
		name = "ShopService",
		init = function()
			ShopService.Init(deps :: any)
		end,
		start = ShopService.Start,
	},
	{
		-- CodesHook owns CodesService.Init/Start.
		name = "CodesHook",
		init = function()
			CodesHook.Init(deps :: any)
		end,
		start = CodesHook.Start,
	},
	{
		name = "EventHooks",
		init = function()
			EventHooks.Init(deps :: any)
		end,
		start = EventHooks.Start,
	},
	{
		name = "Admin",
		init = function()
			Admin.Init({ adminUserIds = GameConfig.game.adminUserIds, deps = deps :: any })
			AdminHooks.Init(deps :: any)
		end,
		start = function()
			Admin.Start()
			AdminHooks.Start()
		end,
	},
	{ name = "BuildHealth", init = BuildHealth.Init, start = BuildHealth.Start },
}

-- 5. BuildHealth expectations before any Start.
local expectedServices = {}
for _, step in steps do
	table.insert(expectedServices, step.name)
end
BuildHealth.expectServices(expectedServices)
BuildHealth.expectRemotes(Remotes.names)
local expectedProducts = {}
for _, pass in GameConfig.products.passes do
	table.insert(expectedProducts, { key = pass.key, id = pass.id })
end
for _, product in GameConfig.products.products do
	table.insert(expectedProducts, { key = product.key, id = product.id })
end
BuildHealth.expectProducts(expectedProducts)
BuildHealth.addCheck("plots", function(addIssue)
	local plots = workspace:FindFirstChild("Plots")
	local count = if plots then #plots:GetChildren() else 0
	if count ~= GameConfig.game.serverSize then
		addIssue("BLOCKER", `Plots built: {count}, expected {GameConfig.game.serverSize}`)
	end
	if Players.MaxPlayers ~= GameConfig.game.serverSize then
		addIssue(
			"WARN",
			`Players.MaxPlayers {Players.MaxPlayers} != serverSize {GameConfig.game.serverSize}`
		)
	end
end)
BuildHealth.addCheck("items", function(addIssue)
	if #GameConfig.items < 6 then
		addIssue("WARN", `Only {#GameConfig.items} items; the loop wants 8+`)
	end
end)
-- The roster is the game: a bad one (duplicate key, a denylisted word, a slot with no parts)
-- must stop a publish, not surface as a nil figure mid-session.
BuildHealth.addCheck("roster", function(addIssue)
	for _, issue in FigureRules.validateRoster(Roster.characters, NameDenylist) do
		addIssue("BLOCKER", `Roster: {issue}`)
	end
	for _, character in Roster.characters do
		for _, slot in FigureRules.SLOTS do
			if FigureCatalog.part(character.key, slot) == nil then
				addIssue("BLOCKER", `Roster: {character.key} has no {slot} part on the belt`)
			end
		end
		local key = FigureRules.encode(character.key, character.key, character.key)
		local def = FigureCatalog.resolve(key)
		if def == nil or def.tier ~= "Perfect" then
			addIssue("BLOCKER", `Roster: {key} does not resolve to a Perfect figure`)
		end
	end
	-- No-soft-lock invariant: startingCash buys one of each floor part, and the floor character
	-- is the cheapest, so a player reset to startingCash with nothing else can always rebuild.
	local floorCharacter = GameConfig.figure.starterKit.character
	local floorCost = 0
	for _, slot in FigureRules.SLOTS do
		local def = FigureCatalog.part(floorCharacter, slot)
		if def ~= nil then
			floorCost += def.price
			for _, other in GameConfig.items do
				if other.slot == slot and other.price < def.price then
					addIssue("BLOCKER", `Floor: {other.key} is cheaper than {def.key}`)
				end
			end
		end
	end
	if GameConfig.economy.startingCash < floorCost then
		addIssue(
			"BLOCKER",
			`startingCash {GameConfig.economy.startingCash} cannot buy a floor figure ({floorCost})`
		)
	end
	if AssemblyService.standCount() ~= GameConfig.game.serverSize then
		addIssue(
			"BLOCKER",
			`Mannequins built: {AssemblyService.standCount()}, expected {GameConfig.game.serverSize}`
		)
	end
end)

-- 6. Init all, then Start all. A failing Init is fatal (a half-wired server is worse than none);
--    a failing Start is logged and leaves the service unmarked so BuildHealth reports it.
for _, step in steps do
	local okInit, err = pcall(function()
		step.init()
	end)
	if not okInit then
		Log.error(TAG, "Init failed", { service = step.name, err = tostring(err) })
		error(`Bootstrap: {step.name}.Init failed: {tostring(err)}`)
	end
end
Log.info(TAG, "init complete", { services = #steps })

for _, step in steps do
	local okStart, err = pcall(function()
		step.start()
	end)
	if okStart then
		BuildHealth.markStarted(step.name)
	else
		Log.error(TAG, "Start failed", { service = step.name, err = tostring(err) })
	end
end
local missing = Net.ready()
if #missing > 0 then
	Log.error(TAG, "remotes missing after Start", { names = missing })
end

-- 7. Join funnel, server-side movement watch, and the boot marker the regression recipe waits for.
-- Movement ceiling: the fastest legitimate walk speed (Speed Coil) × tolerance. Carriers get a
-- tighter per-carry check in TheftService; this one catches speed/teleport hacks for everyone
-- and feeds AntiExploit.wasNear (buy/steal/deliver distance checks).
local MAX_MOVE_SPEED = math.max(
	GameConfig.movement.baseWalkSpeed,
	GameConfig.movement.speedCoilWalkSpeed
) * GameConfig.movement.tolerance
local function onJoin(player: Player)
	AntiExploit.watchMovement(player, { maxSpeed = MAX_MOVE_SPEED })
	Analytics.funnel(player, AnalyticsEvents.FunnelStep.Spawned, "Spawned")
	Log.info(TAG, "joined", { userId = player.UserId, name = player.Name })
end
Players.PlayerAdded:Connect(onJoin)
for _, player in Players:GetPlayers() do
	onJoin(player)
end

task.delay(6, function()
	local report = BuildHealth.last() or BuildHealth.run()
	Mark.ok("boot", report.status)
	Mark.ok("join", `{#Players:GetPlayers()} players, {#Net.names()} remotes`)
end)

Log.info(
	TAG,
	"started",
	{ game = GameConfig.game.name, slug = GameConfig.game.slug, remotes = #Net.names() }
)
