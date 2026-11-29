--!strict
-- SpinService: the server half of the daily spin wheel. One free spin every
-- GameConfig.spin.freeSpinHours, paying Coins. The client (BloxBase's Spin Wheel menu, mounted
-- from vendor/bloxbase-spinwheel) only asks; the eligibility check, the roll, the payout and
-- the next free-spin time all happen here in ONE DataService.update.
--
-- The template's own server (raw remotes, SetAsync, its own ProcessReceipt) is not used. What
-- the menu still expects from a server is kept: the player attributes FreeSpinAt, Spins,
-- CanBuySpins and SpinError, and a reply of { ok, index, seconds, reason }.
--
-- No spins are sold, so CanBuySpins is always false and nothing here is a paid random item.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Economy = require(Shared.Economy)
local Format = require(Shared.Format)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local SpinRules = require(ReplicatedStorage.Game.Shared.SpinRules)
local GameState = require(script.Parent.GameState)
local IncomeService = require(script.Parent.IncomeService)
local Mark = require(script.Parent.Mark)

local SpinService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
	BuildHealth: typeof(require(ServerScriptService.PFS.Server.BuildHealth)),
}

export type Reply = { ok: boolean, index: number?, seconds: number?, reason: string? }

local TAG = "Spin"
local SKU = "spin"

local deps: Deps? = nil
local started = false
local rng = Random.new()
-- os.clock() until which a player's wheel is still turning (one spin at a time).
local busyUntil: { [Player]: number } = {}

local function requireDeps(): Deps
	assert(deps, "SpinService.Init must run before use")
	return deps :: Deps
end

local function spinState(data: GameState.Profile): SpinRules.State
	local spin = data.Spin
	if typeof(spin) ~= "table" then
		spin = { freeAt = 0, spins = 0 }
		data.Spin = spin
	end
	if typeof(spin.freeAt) ~= "number" or spin.freeAt ~= spin.freeAt then
		spin.freeAt = 0
	end
	if typeof(spin.spins) ~= "number" or spin.spins < 0 then
		spin.spins = 0
	end
	return spin
end

-- Mirrors the saved state onto the attributes the menu reads.
local function publish(player: Player, state: SpinRules.State)
	player:SetAttribute("FreeSpinAt", state.freeAt)
	player:SetAttribute("Spins", state.spins)
	player:SetAttribute("CanBuySpins", false)
	player:SetAttribute("SpinError", nil)
end

-- Inside a DataService.update; never yields. Returns the slice and coins won, or nil.
function SpinService.spinInData(
	data: GameState.Profile,
	now: number,
	roll: number
): (number?, number)
	local state = spinState(data)
	local kind = SpinRules.available(state, now)
	if kind == nil then
		return nil, 0
	end
	if kind == "free" then
		state.freeAt = SpinRules.nextFreeAt(now, GameConfig.spin.freeSpinHours)
	else
		state.spins -= 1
	end
	local index = SpinRules.pick(GameConfig.spin.prizes, roll)
	local coins = GameConfig.spin.prizes[index].coins
	data.Cash = Economy.clampCurrency((data.Cash or 0) + coins)
	return index, coins
end

local function request(player: Player): Reply
	local d = requireDeps()
	if not d.DataService.isLoaded(player) then
		return { ok = false, reason = "Loading, try again in a second" }
	end
	if os.clock() < (busyUntil[player] or 0) then
		return { ok = false, reason = "Wait for the wheel to stop" }
	end
	local seconds = GameConfig.spin.spinSeconds
	-- Claimed before the update so a second request in the same frame is refused.
	busyUntil[player] = os.clock() + seconds
	local now = os.time()
	local index: number? = nil
	local coins = 0
	local state: SpinRules.State = { freeAt = 0, spins = 0 }
	local balance = 0
	local ran = d.DataService.update(player, function(raw)
		local data = raw :: GameState.Profile
		index, coins = SpinService.spinInData(data, now, rng:NextNumber())
		local saved = spinState(data)
		state = { freeAt = saved.freeAt, spins = saved.spins }
		balance = data.Cash
	end)
	if not ran then
		busyUntil[player] = nil
		return { ok = false, reason = "Couldn't spin, try again" }
	end
	publish(player, state)
	if index == nil then
		busyUntil[player] = nil
		local waitText = SpinRules.timeText(state.freeAt - now)
		Mark.ok("spin", "deny none-left")
		return { ok = false, reason = `No spins left. Next free spin in {waitText}` }
	end
	local won = index :: number
	if coins > 1000 then
		d.AntiExploit.expectCurrencyJump(player, 3)
	end
	d.Analytics.economy(
		player,
		"Source",
		AnalyticsEvents.Currency.Cash,
		coins,
		balance,
		AnalyticsEvents.Transaction.TimedReward,
		SKU,
		nil
	)
	d.Log.info(TAG, "spin", { userId = player.UserId, slice = won, coins = coins })
	Mark.ok("spin", `slice{won} +{coins}`)
	-- Cosmetic only: the Coins are already saved, and the regular HUD push and the player list
	-- show the new total within a second, before the wheel stops. Accepted: holding the win back
	-- would mean owing a player money across a disconnect.
	local jackpot = GameConfig.spin.prizes[won].jackpot == true
	task.delay(seconds, function()
		if player.Parent == nil then
			return
		end
		IncomeService.pushState(player)
		if jackpot then
			local text =
				`{player.DisplayName} hit the wheel's top prize: {Format.abbrev(coins)} {GameConfig.theme.currencyName}!`
			Remotes.Spin_Notify:FireAllClients(text)
		end
	end)
	return { ok = true, index = won, seconds = seconds }
end

-- Admin and tests: makes the free spin available again.
function SpinService.reset(player: Player): boolean
	local d = requireDeps()
	local state: SpinRules.State = { freeAt = 0, spins = 0 }
	local ran = d.DataService.update(player, function(raw)
		local saved = spinState(raw :: GameState.Profile)
		saved.freeAt = 0
		state = { freeAt = saved.freeAt, spins = saved.spins }
	end)
	if ran then
		busyUntil[player] = nil
		publish(player, state)
	end
	return ran
end

function SpinService.Init(dependencies: Deps)
	deps = dependencies
	dependencies.BuildHealth.addCheck("spin", function(addIssue)
		for _, problem in SpinRules.validate(GameConfig.spin.prizes, GameConfig.spin.slices) do
			addIssue("BLOCKER", `Spin wheel: {problem}`)
		end
	end)
end

function SpinService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	Remotes.Spin_Request:OnServerInvoke(function(player: Player): Reply
		local okRun, reply = pcall(request, player)
		if not okRun then
			busyUntil[player] = nil
			d.Log.error(TAG, "spin failed", { userId = player.UserId, err = tostring(reply) })
			return { ok = false, reason = "Couldn't spin, try again" }
		end
		return reply
	end)
	d.DataService.onLoaded(function(player: Player)
		-- spinState may repair a bad shape, so it runs inside an update like every other write.
		local state: SpinRules.State = { freeAt = 0, spins = 0 }
		local ran = d.DataService.update(player, function(raw)
			local saved = spinState(raw :: GameState.Profile)
			state = { freeAt = saved.freeAt, spins = saved.spins }
		end)
		if ran then
			publish(player, state)
		end
	end)
	Players.PlayerRemoving:Connect(function(player: Player)
		busyUntil[player] = nil
	end)
	d.Log.info(TAG, "started", { prizes = #GameConfig.spin.prizes })
end

return SpinService
