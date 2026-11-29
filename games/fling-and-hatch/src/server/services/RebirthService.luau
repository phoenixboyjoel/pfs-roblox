--!strict
-- RebirthService: pay Economy.rebirthCost(n) in cash to reset cash + placed items in exchange
-- for +1 rebirth (permanent income multiplier via Economy.rebirthMultiplier, +1 plot slot,
-- +10 s base lock). Pocket items survive. Also the `rebirthSkip` dev product path (no cost).
-- Affordability, spend and reset happen in ONE DataService.update (review P1-4).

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

-- Applies `count` rebirths to `data` (inside a DataService.update; never yields). When not
-- free, the affordability check and the spend happen here too, so nothing placed or credited
-- between "pay" and "reset" can be wiped without being paid for (review P1-4). Returns ok,
-- the new rebirth count, and the cash cost charged (0 when free).
function RebirthService.applyInData(
	data: GameState.Profile,
	count: number,
	free: boolean
): (boolean, number, number)
	local before = data.Rebirths or 0
	local cost = 0
	if not free then
		cost = Economy.rebirthCost(before)
		if not Economy.canAfford(data.Cash or 0, cost) then
			return false, before, cost
		end
	end
	local n = math.max(1, math.floor(count))
	data.Rebirths = before + n
	data.Stats.rebirths += n
	-- The spend is folded into the reset: cash goes to startingCash either way.
	data.Cash = GameConfig.economy.startingCash
	data.Slots = {}
	return true, data.Rebirths, cost
end

-- After-commit half: render, recompute, save, analytics, toast.
function RebirthService.afterRebirth(player: Player, newCount: number, cost: number, free: boolean)
	local d = requireDeps()
	IncomeService.renderAll(player)
	IncomeService.recompute(player)
	d.DataService.save(player)
	if cost > 0 then
		d.Analytics.economy(
			player,
			"Sink",
			AnalyticsEvents.Currency.Cash,
			cost,
			IncomeService.cash(player),
			AnalyticsEvents.Transaction.Shop,
			AnalyticsEvents.Sku.Rebirth,
			nil
		)
	end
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
end

local function perform(player: Player, free: boolean, count: number): boolean
	local d = requireDeps()
	if inFlight[player] or not d.DataService.isLoaded(player) then
		return false
	end
	-- A rebirth clears the burrow and resets cash; a hatch landing after it would carry across
	-- the wipe (brief.md C3).
	local flightRt = GameState.runtime(player)
	if flightRt ~= nil and flightRt.eggInFlight then
		Remotes.Toast:FireClient(player, {
			text = "Wait for your egg to land first.",
			kind = "warning",
			seconds = 2,
			sound = "error",
		})
		return false
	end
	inFlight[player] = true
	local okRun, result = pcall(function(): boolean
		local ok, newCount, cost = false, 0, 0
		local ran = d.DataService.update(player, function(raw)
			ok, newCount, cost = RebirthService.applyInData(raw :: GameState.Profile, count, free)
		end)
		if not ran then
			return false
		end
		if not ok then
			Remotes.Toast:FireClient(player, {
				text = `Rebirth costs {Format.abbrev(cost)} {GameConfig.theme.currencyName}`,
				kind = "warning",
				seconds = 2,
				sound = "error",
			})
			return false
		end
		RebirthService.afterRebirth(player, newCount, cost, free)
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
	return perform(player, false, 1)
end

-- Admin path: `count` rebirths without the cash cost, in one update. (The `rebirthSkip` dev
-- product uses applyInData/afterRebirth from its receipt update instead.)
function RebirthService.grantFree(player: Player, count: number): boolean
	return perform(player, true, count)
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
