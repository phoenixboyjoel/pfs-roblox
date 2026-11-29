--!strict
-- SpawnService: everything about acquiring an item that is NOT the fling itself. The template's
-- conveyor belt is gone (FlingService replaces it); this module keeps the pieces the rest of
-- the game calls: the plain roll used by the Lucky Roll product, direct gives for admin and
-- code rewards, the pocket -> slot `Place` remote, and the globally synced appointment (every
-- `restockSeconds`, same second on every server) that FlingService turns into the Golden Egg.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Rarity = require(Shared.Rarity)
local Mutations = require(Shared.Mutations)
local Appointment = require(Shared.Appointment)
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Products = require(Shared.Products)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local GameState = require(script.Parent.GameState)
local IncomeService = require(script.Parent.IncomeService)

local SpawnService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
	Monetization: typeof(require(ServerScriptService.PFS.Server.Monetization)),
	LiveOps: typeof(require(ServerScriptService.PFS.Server.LiveOps)),
	GroupPerk: typeof(require(ServerScriptService.PFS.Server.GroupPerk)),
}

local TAG = "Spawn"

local deps: Deps? = nil
local restock: Appointment.Appointment? = nil
local restockListeners: { () -> () } = {}
local started = false
local rng = Random.new()

local function requireDeps(): Deps
	assert(deps, "SpawnService.Init must run before use")
	return deps :: Deps
end

-- Luck for a roll with no flinger behind it: live-ops luck only.
local function serverLuck(): number
	return requireDeps().LiveOps.luck()
end

-- Rolls one item from the whole catalog. `minRarity` forces the pool to that tier or above.
-- Used by the Lucky Roll product; a fling rolls through FlingService (egg bands, capped luck).
function SpawnService.rollItem(luck: number?, minRarity: string?): GameState.OwnedItem
	local pool: { GameConfig.Item } = GameConfig.items
	if minRarity ~= nil then
		local filtered = Rarity.filterMin(GameConfig.items, minRarity)
		if #filtered > 0 then
			pool = filtered
		end
	end
	local l = math.max(1, (luck or 1) * serverLuck())
	local def = Rarity.roll(pool, l, rng)
	local mutation = Mutations.roll(rng, l)
	return GameState.newOwnedItem(def.key, mutation)
end

-- Called on every appointment tick, after the toast. FlingService registers here.
function SpawnService.onRestock(fn: () -> ())
	table.insert(restockListeners, fn)
end

function SpawnService.restockNow()
	local d = requireDeps()
	for _, fn in restockListeners do
		local okListener, err = pcall(function()
			fn()
		end)
		if not okListener then
			d.Log.error(TAG, "restock listener failed", { err = tostring(err) })
		end
	end
	for _, player in Players:GetPlayers() do
		d.Analytics.custom(player, AnalyticsEvents.Custom.RestockSeen, 1, nil)
	end
	Remotes.Toast:FireAllClients({
		text = `{string.upper(GameConfig.theme.appointmentName)} at the {GameConfig.theme.spawnerName}!`,
		kind = "warning",
		seconds = 4,
		sound = "restock",
	})
end

-- Admin / product hook: give an item directly (bypasses the fling and the wallet).
function SpawnService.give(player: Player, key: string, mutation: string?): boolean
	local def = GameState.itemDef(key)
	if def == nil then
		return false
	end
	local mut = mutation or Mutations.NONE
	if not Mutations.isKnown(mut) then
		mut = Mutations.NONE
	end
	local item = GameState.newOwnedItem(key, mut)
	return IncomeService.giveItem(player, item, 0) ~= nil
end

-- In-update variant of `give` for code rewards (see IncomeService.placeInData).
function SpawnService.giveInData(
	data: GameState.Profile,
	player: Player,
	key: string,
	mutation: string?
): (GameState.OwnedItem?, IncomeService.Placement?, number)
	if GameState.itemDef(key) == nil then
		return nil, nil, 0
	end
	local mut = mutation or Mutations.NONE
	if not Mutations.isKnown(mut) then
		mut = Mutations.NONE
	end
	local item = GameState.newOwnedItem(key, mut)
	local placement, value = IncomeService.placeInData(data, player, item, 0)
	return item, placement :: IncomeService.Placement, value
end

-- Lucky roll product: a personal roll with the pass luck + guaranteed floor, applied to `data`
-- inside the receipt's update (never yields). Paid grants ignore pocketMax (never refunded).
-- Returns the item and where it went; call IncomeService.afterPlaced after the commit.
function SpawnService.luckyRollInData(
	data: GameState.Profile,
	player: Player,
	minRarity: string
): (GameState.OwnedItem, IncomeService.Placement, number)
	local d = requireDeps()
	local grant = Products.combineGrants(GameConfig.products, d.Monetization.ownedKeys(player))
	local item = SpawnService.rollItem((grant.luckMult or 1) * d.GroupPerk.luck(player), minRarity)
	local placement, value =
		IncomeService.placeInData(data, player, item, 0, { allowOverflow = true })
	return item, placement :: IncomeService.Placement, value
end

function SpawnService.restockEndsAt(): number
	local r = restock
	return if r then r:endsAt() else 0
end

-- Lifecycle ---------------------------------------------------------------------------------

function SpawnService.Init(dependencies: Deps)
	deps = dependencies
	restock = Appointment.new("Restock", GameConfig.spawn.restockSeconds)
	IncomeService.addStateProvider(function(_player, state)
		state.restockEndsAt = SpawnService.restockEndsAt()
	end)
end

function SpawnService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	Remotes.Place:OnServerEvent(function(player: Player, pocketIndex: number, slot: number)
		-- Pocket -> slot in ONE update: a full base leaves the item in the pocket untouched.
		if IncomeService.placeFromPocket(player, pocketIndex, slot) == nil then
			Remotes.Toast:FireClient(player, {
				text = "It can't beat anything you have placed. Rebirth for more slots.",
				kind = "warning",
				seconds = 2,
			})
		end
		IncomeService.pushState(player)
	end)

	local r = restock :: Appointment.Appointment
	r:onTick(function()
		SpawnService.restockNow()
	end)
	d.Log.info(TAG, "started", { restockSeconds = GameConfig.spawn.restockSeconds })
end

return SpawnService
