--!strict
-- TestHarness: the template's Studio-only regression hooks on core TestHooks
-- (`ServerStorage.PFS_TestHook`, installed only when RunService:IsStudio()). The Studio MCP
-- playtester calls these from `execute_luau` (Server) to set up and read live state; gameplay
-- itself is still driven through the real remotes and inputs from each client.
--
--   state(userId)            -> snapshot of profile + runtime (cash, slots, carry, newbie, ...)
--   age(userId, hours)       -> move Meta.createdAt back (ends the newbie aura after 24 h)
--   give(userId, key, mut?)  -> SpawnService.give, same path as `/pfs give`
--   cash(userId, amount)     -> IncomeService.addCash, same path as `/pfs cash`
--   admin(userId, line)      -> run any Admin command as that player (`lock 3`, `restock`, ...)
--   hooks()                  -> registered names (core built-in)

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared

local GameState = require(script.Parent.GameState)
local IncomeService = require(script.Parent.IncomeService)
local SpawnService = require(script.Parent.SpawnService)
local LockService = require(script.Parent.LockService)
local TheftService = require(script.Parent.TheftService)

local TestHarness = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	Admin: typeof(require(ServerScriptService.PFS.Server.Admin)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	TestHooks: typeof(require(ServerScriptService.PFS.Server.TestHooks)),
}

local TAG = "TestHarness"

local deps: Deps? = nil
local started = false

local function requireDeps(): Deps
	assert(deps, "TestHarness.Init must run before use")
	return deps :: Deps
end

local function playerOf(userId: any): Player
	local id = tonumber(userId)
	local player = if id then Players:GetPlayerByUserId(id) else nil
	if player == nil then
		error(`no player with UserId {tostring(userId)}`, 0)
	end
	return player
end

local function profileOf(player: Player): GameState.Profile
	local profile = requireDeps().DataService.get(player)
	if profile == nil then
		error(`profile not loaded for {player.Name}`, 0)
	end
	return profile.Data :: any
end

local function snapshot(player: Player): { [string]: any }
	local pd = profileOf(player)
	local rt = GameState.runtime(player)
	local slots: { string } = {}
	for key, item in pd.Slots do
		table.insert(slots, `{key}={item.key}`)
	end
	table.sort(slots)
	local carry = if rt then rt.carrying else nil
	local plotIndex = if rt then rt.plotIndex else 0
	return {
		name = player.Name,
		userId = player.UserId,
		cash = pd.Cash,
		rebirths = pd.Rebirths,
		items = GameState.usedSlots(pd),
		slots = slots,
		pocket = #pd.Pocket,
		newbie = TheftService.isNewbie(player),
		underdog = TheftService.isUnderdog(player),
		thefts24h = TheftService.theftsAgainst(player),
		plotIndex = plotIndex,
		locked = plotIndex > 0 and LockService.isPlotLocked(plotIndex),
		carrying = if carry then carry.item.key else "",
		carryingFrom = if carry then carry.fromUserId else 0,
		createdAt = pd.Meta.createdAt,
	}
end

function TestHarness.Init(dependencies: Deps)
	deps = dependencies
	local d = dependencies
	d.TestHooks.register("state", function(userId: any): { [string]: any }
		return snapshot(playerOf(userId))
	end)
	d.TestHooks.register("age", function(userId: any, hours: any): boolean
		local player = playerOf(userId)
		local seconds = (tonumber(hours) or 0) * 3600
		if seconds ~= seconds or math.abs(seconds) == math.huge then
			error(`age: bad hours {tostring(hours)}`, 0)
		end
		local saved = d.DataService.update(player, function(raw)
			local meta = (raw :: any).Meta
			meta.createdAt -= seconds
		end)
		if not saved then
			error(`age: update failed for {player.Name}`, 0)
		end
		IncomeService.pushState(player)
		return TheftService.isNewbie(player)
	end)
	d.TestHooks.register("give", function(userId: any, key: any, mutation: any): boolean
		local player = playerOf(userId)
		local okGive = SpawnService.give(player, tostring(key), mutation and tostring(mutation))
		IncomeService.pushState(player)
		return okGive
	end)
	d.TestHooks.register("cash", function(userId: any, amount: any): number
		local player = playerOf(userId)
		local balance = IncomeService.addCash(player, tonumber(amount) or 0, "admin", "Onboarding")
		IncomeService.pushState(player)
		return balance
	end)
	d.TestHooks.register("admin", function(userId: any, line: any): boolean
		return d.Admin.execute(playerOf(userId), tostring(line))
	end)
end

function TestHarness.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	local hook = d.TestHooks.install()
	if hook ~= nil then
		d.Log.info(TAG, "Studio test hook installed", {
			path = hook:GetFullName(),
			hooks = d.TestHooks.names(),
		})
	end
end

return TestHarness
