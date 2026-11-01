--!strict
-- CodesHook: wires core CodesService to the GameConfig code table and the `Code_Redeem`
-- RemoteFunction. Rewards are plain tables ({ cash = n } today; extend `applyReward` for luck
-- or items). The `Code_Redeem` function is defined in Remotes.luau so the client knows it.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Format = require(Shared.Format)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local IncomeService = require(script.Parent.IncomeService)
local SpawnService = require(script.Parent.SpawnService)
local Mark = require(script.Parent.Mark)

local CodesHook = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	CodesService: typeof(require(ServerScriptService.PFS.Server.CodesService)),
}

local TAG = "CodesHook"

local deps: Deps? = nil
local started = false

local function applyReward(player: Player, reward: any, code: string): boolean
	if type(reward) ~= "table" then
		return false
	end
	local applied = false
	if type(reward.cash) == "number" and reward.cash > 0 then
		IncomeService.addCash(
			player,
			reward.cash,
			AnalyticsEvents.Sku.Code,
			AnalyticsEvents.Transaction.Onboarding
		)
		Remotes.Toast:FireClient(player, {
			text = `Code {code}: +{Format.abbrev(reward.cash)} {GameConfig.theme.currencyName}!`,
			kind = "success",
			seconds = 3,
			sound = "coin",
		})
		applied = true
	end
	if type(reward.item) == "string" then
		if SpawnService.give(player, reward.item, reward.mutation) then
			applied = true
		end
	end
	if applied then
		Mark.ok("code", code)
		IncomeService.pushState(player)
	end
	return applied
end

function CodesHook.Init(dependencies: Deps)
	deps = dependencies
	dependencies.CodesService.Init(GameConfig.codes :: any, applyReward)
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
