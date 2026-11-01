--!strict
-- CodesHook: wires core CodesService to the GameConfig code table and the `Code_Redeem`
-- RemoteFunction. Rewards are plain tables ({ cash = n } and/or { item = key, mutation? });
-- `applyReward` writes them into the profile inside the same update that stamps the code. The
-- `Code_Redeem` function is defined in Remotes.luau so the client knows it.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Format = require(Shared.Format)
local Economy = require(Shared.Economy)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local GameState = require(script.Parent.GameState)
local IncomeService = require(script.Parent.IncomeService)
local SpawnService = require(script.Parent.SpawnService)
local Mark = require(script.Parent.Mark)

local CodesHook = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	CodesService: typeof(require(ServerScriptService.PFS.Server.CodesService)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
}

local TAG = "CodesHook"

local deps: Deps? = nil
local started = false

-- Per-player results of the in-update half, read by afterReward (same thread, same redeem).
type Applied = {
	cash: number,
	item: GameState.OwnedItem?,
	placement: IncomeService.Placement?,
	value: number,
}
local applied: { [Player]: Applied } = {}

-- Inside the redeem's DataService.update (never yields, never calls DataService).
local function applyReward(data: any, player: Player, reward: any, _code: string): boolean
	if type(reward) ~= "table" then
		return false
	end
	local result: Applied = { cash = 0, item = nil, placement = nil, value = 0 }
	local ok = false
	if type(reward.cash) == "number" and reward.cash > 0 and reward.cash == reward.cash then
		if reward.cash > 1000 then
			(deps :: Deps).AntiExploit.expectCurrencyJump(player, 3)
		end
		data.Cash = Economy.clampCurrency((data.Cash or 0) + reward.cash)
		result.cash = reward.cash
		ok = true
	end
	if type(reward.item) == "string" then
		local item, placement, value =
			SpawnService.giveInData(data :: GameState.Profile, player, reward.item, reward.mutation)
		if item ~= nil then
			result.item = item
			result.placement = placement :: IncomeService.Placement?
			result.value = value
			ok = true
		end
	end
	if ok then
		applied[player] = result
	end
	return ok
end

-- After the update committed: analytics, toasts, render.
local function afterReward(player: Player, _reward: any, code: string)
	local result = applied[player]
	applied[player] = nil
	if result == nil then
		return
	end
	if result.cash > 0 then
		(deps :: Deps).Analytics.economy(
			player,
			"Source",
			AnalyticsEvents.Currency.Cash,
			result.cash,
			IncomeService.cash(player),
			AnalyticsEvents.Transaction.Onboarding,
			AnalyticsEvents.Sku.Code,
			nil
		)
		Remotes.Toast:FireClient(player, {
			text = `Code {code}: +{Format.abbrev(result.cash)} {GameConfig.theme.currencyName}!`,
			kind = "success",
			seconds = 3,
			sound = "coin",
		})
	end
	if result.item ~= nil and result.placement ~= nil then
		IncomeService.afterPlaced(
			player,
			result.item :: GameState.OwnedItem,
			result.placement :: IncomeService.Placement,
			result.value
		)
	end
	Mark.ok("code", code)
	IncomeService.pushState(player)
end

function CodesHook.Init(dependencies: Deps)
	deps = dependencies
	dependencies.CodesService.Init(GameConfig.codes :: any, applyReward, afterReward)
end

function CodesHook.Start()
	if started then
		return
	end
	started = true
	local d = deps :: Deps
	d.CodesService.Start()
	Remotes.Code_Redeem:OnServerInvoke(function(player: Player, raw: string): string
		local status = d.CodesService.redeem(player, raw)
		return status
	end)
	d.Log.info(TAG, "started", { codes = #GameConfig.codes })
end

return CodesHook
