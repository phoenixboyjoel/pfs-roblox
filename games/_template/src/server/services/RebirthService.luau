--!strict
-- RebirthService: pay Economy.rebirthCost(n) in cash to reset cash + placed items in exchange
-- for +1 rebirth (permanent income multiplier via Economy.rebirthMultiplier, +1 plot slot,
-- +10 s base lock). Pocket items survive. Also the `rebirthSkip` dev product path (no cost).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Economy = require(Shared.Economy)
local Format = require(Shared.Format)
local AnalyticsEvents = require(Shared.AnalyticsEvents)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local GameState = require(script.Parent.GameState)
local IncomeService = require(script.Parent.IncomeService)
local Mark = require(script.Parent.Mark)

local RebirthService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
}

local TAG = "Rebirth"

local deps: Deps? = nil
local started = false
local inFlight: { [Player]: boolean } = {}

local function requireDeps(): Deps
	assert(deps, "RebirthService.Init must run before use")
	return deps :: Deps
end

local function perform(player: Player, free: boolean): boolean
	local d = requireDeps()
	if inFlight[player] or not d.DataService.isLoaded(player) then
		return false
	end
	inFlight[player] = true
	local okRun, result = pcall(function(): boolean
		local profile = d.DataService.get(player)
		if profile == nil then
			return false
		end
		local before = (profile.Data :: any).Rebirths or 0
		local cost = Economy.rebirthCost(before)
		if not free then
			if not IncomeService.spend(player, cost, AnalyticsEvents.Sku.Rebirth) then
				Remotes.Toast:FireClient(player, {
					text = `Rebirth costs {Format.abbrev(cost)} {GameConfig.theme.currencyName}`,
					kind = "warning",
					seconds = 2,
					sound = "error",
				})
				return false
			end
		end
		local newCount = before + 1
		d.DataService.update(player, function(raw)
			local data = raw :: GameState.Profile
			data.Rebirths = newCount
			data.Cash = GameConfig.economy.startingCash
			data.Slots = {}
			data.Stats.rebirths += 1
		end)
		IncomeService.renderAll(player)
		IncomeService.recompute(player)
		d.DataService.save(player)
		local mult = Economy.rebirthMultiplier(newCount)
		d.Analytics.progression(
			player,
			AnalyticsEvents.Progression.Rebirth,
			"Complete",
			newCount,
			nil,
			nil
		)
		local rt = GameState.runtime(player)
		if rt and not rt.firedFunnel.rebirth then
			rt.firedFunnel.rebirth = true
			d.Analytics.funnel(player, AnalyticsEvents.FunnelStep.FirstRebirth, "FirstRebirth")
		end
		Remotes.Toast:FireAllClients({
			text = `{player.DisplayName} reached Rebirth {newCount}! ({Format.multiplier(mult)} income)`,
			kind = "rarity",
			seconds = 4,
			sound = "rebirth",
		})
		Mark.ok("rebirth", Format.multiplier(mult))
		d.Log.info(TAG, "rebirth", { userId = player.UserId, count = newCount, free = free })
		IncomeService.pushState(player)
		return true
	end)
	inFlight[player] = nil
	if not okRun then
		d.Log.error(TAG, "rebirth failed", { userId = player.UserId, err = tostring(result) })
		return false
	end
	return result == true
end

function RebirthService.request(player: Player): boolean
	return perform(player, false)
end

-- Dev product `rebirthSkip`: grants `count` rebirths without the cash cost.
function RebirthService.grantFree(player: Player, count: number): boolean
	local okAll = true
	for _ = 1, math.max(1, math.floor(count)) do
		if not perform(player, true) then
			okAll = false
		end
	end
	return okAll
end

function RebirthService.Init(dependencies: Deps)
	deps = dependencies
end

function RebirthService.Start()
	if started then
		return
	end
	started = true
	Remotes.Rebirth:OnServerEvent(function(player: Player)
		RebirthService.request(player)
	end)
	requireDeps().Log.info(TAG, "started", { base = GameConfig.economy.rebirthBase })
end

return RebirthService
