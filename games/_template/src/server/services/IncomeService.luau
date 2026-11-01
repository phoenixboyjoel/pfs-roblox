--!strict
-- IncomeService: the wallet and the income loop. Owns every cash mutation (addCash / spend),
-- per-slot income at 1 Hz via Economy.computeIncome, offline accrual on join, the HUD_State
-- push at 2 Hz, and item placement into slots (data + the model on the pad). Every other
-- service changes cash only through here so AntiExploit's currency watch and Analytics economy
-- events stay consistent.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Economy = require(Shared.Economy)
local Format = require(Shared.Format)
local Appointment = require(Shared.Appointment)
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Products = require(Shared.Products)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local GameState = require(script.Parent.GameState)
local PlotService = require(script.Parent.PlotService)
local Mark = require(script.Parent.Mark)

local IncomeService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
	Monetization: typeof(require(ServerScriptService.PFS.Server.Monetization)),
	LiveOps: typeof(require(ServerScriptService.PFS.Server.LiveOps)),
	GroupPerk: typeof(require(ServerScriptService.PFS.Server.GroupPerk)),
	Leaderboards: typeof(require(ServerScriptService.PFS.Server.Leaderboards)),
}

local TAG = "Income"
local HUD_HZ = 2
local LEADERBOARD = "Cash"

local deps: Deps? = nil
local started = false
-- Services register extra HUD fields (lock/restock/carry) without IncomeService requiring them.
local stateProviders: { (player: Player, state: { [string]: any }) -> () } = {}

local function requireDeps(): Deps
	assert(deps, "IncomeService.Init must run before use")
	return deps :: Deps
end

local function profileData(player: Player): GameState.Profile?
	local profile = requireDeps().DataService.get(player)
	if profile == nil then
		return nil
	end
	return profile.Data :: any
end

-- Multipliers ----------------------------------------------------------------------------

function IncomeService.passMult(player: Player): number
	local d = requireDeps()
	local grant = Products.combineGrants(GameConfig.products, d.Monetization.ownedKeys(player))
	local mult = grant.cashMult or 1
	local data = profileData(player)
	if data and data.TempMult > 0 then
		mult *= data.TempMult
	end
	return mult * d.LiveOps.income() * d.GroupPerk.income(player)
end

function IncomeService.rebirthMult(player: Player): number
	local data = profileData(player)
	return Economy.rebirthMultiplier(if data then data.Rebirths else 0)
end

function IncomeService.slotCount(player: Player): number
	local d = requireDeps()
	local data = profileData(player)
	local grant = Products.combineGrants(GameConfig.products, d.Monetization.ownedKeys(player))
	return GameState.slotCount(if data then data.Rebirths else 0, grant.extraSlots)
end

-- Recomputes income/sec from placed items. Cheap; called after any slot/pass/rebirth change.
function IncomeService.recompute(player: Player): number
	local data = profileData(player)
	local rt = GameState.runtime(player)
	if data == nil or rt == nil then
		return 0
	end
	local rebirth = IncomeService.rebirthMult(player)
	local pass = IncomeService.passMult(player)
	local total = 0
	for _, item in data.Slots do
		total += GameState.itemIncome(item, rebirth, pass)
	end
	rt.incomePerSec = Economy.clampCurrency(total)
	data.LastIncome = rt.incomePerSec
	if total > 0 and not rt.firedFunnel.income then
		rt.firedFunnel.income = true
		Mark.ok("income", Format.abbrev(total))
	end
	return rt.incomePerSec
end

function IncomeService.incomeOf(player: Player): number
	local rt = GameState.runtime(player)
	return if rt then rt.incomePerSec else 0
end

-- Wallet ---------------------------------------------------------------------------------

function IncomeService.cash(player: Player): number
	local data = profileData(player)
	return if data then data.Cash else 0
end

-- Adds cash (negative allowed for admin). Returns the new balance; logs an economy event.
function IncomeService.addCash(
	player: Player,
	amount: number,
	sku: string?,
	transaction: string?
): number
	local d = requireDeps()
	local balance = 0
	if amount ~= amount or amount == math.huge then
		return IncomeService.cash(player)
	end
	if amount > 1000 then
		d.AntiExploit.expectCurrencyJump(player, 3)
	end
	d.DataService.update(player, function(raw)
		local data = raw :: any
		data.Cash = Economy.clampCurrency((data.Cash or 0) + amount)
		balance = data.Cash
	end)
	if amount ~= 0 then
		d.Analytics.economy(
			player,
			if amount > 0 then "Source" else "Sink",
			AnalyticsEvents.Currency.Cash,
			math.abs(amount),
			balance,
			transaction or AnalyticsEvents.Transaction.Gameplay,
			sku,
			nil
		)
	end
	return balance
end

-- Spends if affordable. Returns true on success.
function IncomeService.spend(player: Player, amount: number, sku: string?): boolean
	local d = requireDeps()
	local okSpend = false
	local balance = 0
	d.DataService.update(player, function(raw)
		local data = raw :: any
		if Economy.canAfford(data.Cash or 0, amount) then
			data.Cash = Economy.clampCurrency(data.Cash - amount)
			balance = data.Cash
			okSpend = true
		end
	end)
	if okSpend then
		d.Analytics.economy(
			player,
			"Sink",
			AnalyticsEvents.Currency.Cash,
			amount,
			balance,
			AnalyticsEvents.Transaction.Shop,
			sku,
			nil
		)
	end
	return okSpend
end

-- Items ----------------------------------------------------------------------------------

local function renderSlot(player: Player, slot: number, item: GameState.OwnedItem?)
	local rt = GameState.runtime(player)
	if rt == nil or rt.plotIndex == 0 then
		return
	end
	local attachment = PlotService.slotAttachment(rt.plotIndex, slot)
	local pad = PlotService.slotPad(rt.plotIndex, slot)
	if attachment == nil or pad == nil then
		return
	end
	local existing = pad:FindFirstChildOfClass("Model")
	if existing then
		existing:Destroy()
	end
	if item == nil then
		return
	end
	local model = GameState.buildItemModel(item)
	model:PivotTo(attachment.WorldCFrame)
	local income = GameState.itemIncome(
		item,
		IncomeService.rebirthMult(player),
		IncomeService.passMult(player)
	)
	GameState.attachNameplate(model, item, `+{Format.abbrev(income)}/s`)
	model:SetAttribute("OwnerUserId", player.UserId)
	model:SetAttribute("Slot", slot)
	model.Parent = pad
end

-- Re-renders every slot (join, rebirth, pass change).
function IncomeService.renderAll(player: Player)
	local data = profileData(player)
	if data == nil then
		return
	end
	local rt = GameState.runtime(player)
	if rt and rt.plotIndex ~= 0 then
		PlotService.setSlotCount(rt.plotIndex, IncomeService.slotCount(player))
	end
	for slot = 1, GameConfig.plot.maxSlots do
		renderSlot(player, slot, data.Slots[GameState.slotKey(slot)])
	end
end

-- Places an item in `slot` (0/nil = first free). Returns the slot used or nil when full.
function IncomeService.placeItem(player: Player, item: GameState.OwnedItem, slot: number?): number?
	local d = requireDeps()
	local count = IncomeService.slotCount(player)
	local used: number? = nil
	d.DataService.update(player, function(raw)
		local data = raw :: GameState.Profile
		local target = slot
		if target == nil or target == 0 or data.Slots[GameState.slotKey(target)] ~= nil then
			target = GameState.firstFreeSlot(data, count)
		end
		if target == nil or target > count then
			return
		end
		data.Slots[GameState.slotKey(target)] = item
		data.Stats.placed += 1
		used = target
	end)
	if used == nil then
		return nil
	end
	renderSlot(player, used :: number, item)
	IncomeService.recompute(player)
	local rt = GameState.runtime(player)
	if rt and not rt.firedFunnel.place then
		rt.firedFunnel.place = true
		d.Analytics.funnel(player, AnalyticsEvents.FunnelStep.FirstPlace, "FirstPlace")
		Mark.ok("place", `{item.key} slot{used}`)
	end
	d.Analytics.progression(
		player,
		AnalyticsEvents.Progression.PlotSlots,
		"Complete",
		GameState.usedSlots(profileData(player) :: any),
		nil,
		nil
	)
	return used
end

-- Removes and returns the item in `slot` (theft, admin). nil when empty.
function IncomeService.removeItem(player: Player, slot: number): GameState.OwnedItem?
	local d = requireDeps()
	local removed: GameState.OwnedItem? = nil
	d.DataService.update(player, function(raw)
		local data = raw :: GameState.Profile
		removed = data.Slots[GameState.slotKey(slot)]
		data.Slots[GameState.slotKey(slot)] = nil
	end)
	if removed ~= nil then
		renderSlot(player, slot, nil)
		IncomeService.recompute(player)
	end
	return removed
end

function IncomeService.itemAt(player: Player, slot: number): GameState.OwnedItem?
	local data = profileData(player)
	return if data then data.Slots[GameState.slotKey(slot)] else nil
end

-- Pocket (items bought while the base is full).
function IncomeService.pocketAdd(player: Player, item: GameState.OwnedItem)
	requireDeps().DataService.update(player, function(raw)
		local data = raw :: GameState.Profile
		table.insert(data.Pocket, item)
	end)
end

function IncomeService.pocketTake(player: Player, index: number): GameState.OwnedItem?
	local taken: GameState.OwnedItem? = nil
	requireDeps().DataService.update(player, function(raw)
		local data = raw :: GameState.Profile
		taken = table.remove(data.Pocket, index)
	end)
	return taken
end

-- Offline accrual ----------------------------------------------------------------------------

function IncomeService.applyOffline(player: Player, secondsAway: number): number
	local d = requireDeps()
	local data = profileData(player)
	if data == nil then
		return 0
	end
	local grant = Products.combineGrants(GameConfig.products, d.Monetization.ownedKeys(player))
	local capHours = math.max(GameConfig.economy.offlineCapHours, grant.offlineCapHours or 0)
	local income = data.LastIncome or 0
	local award =
		Economy.offlineAccrual(income, secondsAway, capHours, GameConfig.economy.offlineEfficiency)
	if award >= 1 then
		IncomeService.addCash(
			player,
			award,
			AnalyticsEvents.Sku.Offline,
			AnalyticsEvents.Transaction.TimedReward
		)
		Remotes.Toast:FireClient(player, {
			text = `Welcome back! Your {GameConfig.theme.pluralNoun} earned {Format.abbrev(award)} {GameConfig.theme.currencyName} while you were away ({Format.duration(
				secondsAway
			)}).`,
			kind = "success",
			seconds = 6,
		})
		Mark.ok("offline", `{Format.abbrev(award)} for {Format.duration(secondsAway)}`)
	end
	return award
end

-- HUD push -----------------------------------------------------------------------------------

function IncomeService.addStateProvider(fn: (player: Player, state: { [string]: any }) -> ())
	table.insert(stateProviders, fn)
end

function IncomeService.buildState(player: Player): { [string]: any }?
	local d = requireDeps()
	local data = profileData(player)
	local rt = GameState.runtime(player)
	if data == nil or rt == nil then
		return nil
	end
	local pocket = {}
	for _, item in data.Pocket do
		table.insert(pocket, { key = item.key, mutation = item.mutation })
	end
	local state: { [string]: any } = {
		cash = data.Cash,
		income = rt.incomePerSec,
		rebirths = data.Rebirths,
		rebirthCost = Economy.rebirthCost(data.Rebirths),
		rebirthMult = Economy.rebirthMultiplier(data.Rebirths),
		slots = IncomeService.slotCount(player),
		slotsUsed = GameState.usedSlots(data),
		pocket = pocket,
		passes = d.Monetization.ownedKeys(player),
		plotIndex = rt.plotIndex,
		lockEndsAt = rt.lockEndsAt,
		cooldownEndsAt = rt.cooldownEndsAt,
		carrying = if rt.carrying then rt.carrying.item.key else nil,
		now = Appointment.syncedNow(),
	}
	for _, provider in stateProviders do
		local okProvide, err = pcall(function()
			provider(player, state)
		end)
		if not okProvide then
			d.Log.warn(TAG, "state provider failed", { err = tostring(err) })
		end
	end
	return state
end

function IncomeService.pushState(player: Player)
	local state = IncomeService.buildState(player)
	if state then
		Remotes.HUD_State:FireClient(player, state)
	end
end

-- Admin hook: temporary personal multiplier (0 clears).
function IncomeService.setTempMult(player: Player, mult: number)
	requireDeps().DataService.update(player, function(raw)
		(raw :: any).TempMult = math.max(0, mult)
	end)
	IncomeService.recompute(player)
end

-- Lifecycle ----------------------------------------------------------------------------------

local function onLoaded(player: Player)
	local d = requireDeps()
	local data = profileData(player)
	if data == nil then
		return
	end
	GameState.ensureRuntime(player)
	d.AntiExploit.watchCurrency(player, function()
		return IncomeService.cash(player)
	end)
	-- Wait until PlotService has assigned a plot (same frame normally; loop guards Start order).
	for _ = 1, 50 do
		local rt = GameState.runtime(player)
		if rt and rt.plotIndex ~= 0 then
			break
		end
		task.wait(0.1)
	end
	if player.Parent == nil then
		return
	end
	IncomeService.renderAll(player)
	IncomeService.recompute(player)
	local now = os.time()
	if data.LastSeen > 0 and now > data.LastSeen then
		IncomeService.applyOffline(player, now - data.LastSeen)
	end
	d.DataService.update(player, function(raw)
		(raw :: any).LastSeen = now
	end)
	Mark.ok(
		"data",
		`cash={Format.abbrev(data.Cash)} items={GameState.usedSlots(data)} rebirths={data.Rebirths} loads={data.Meta.loads}`
	)
	IncomeService.pushState(player)
end

function IncomeService.Init(dependencies: Deps)
	deps = dependencies
	Economy.configure({
		rebirthBaseCost = GameConfig.economy.rebirthBase,
		rebirthGrowth = GameConfig.economy.rebirthGrowth,
		rebirthMultPerLevel = GameConfig.economy.rebirthMultStep,
		offlineEfficiency = GameConfig.economy.offlineEfficiency,
	})
	dependencies.Leaderboards.define(
		LEADERBOARD,
		{ statKey = "Cash", topN = 25, refreshSeconds = 60 }
	)
	dependencies.Monetization.onOwnershipChanged(function(player: Player, key: string)
		if player.Parent == nil then
			return
		end
		IncomeService.renderAll(player)
		IncomeService.recompute(player)
		Mark.ok("pass", key)
	end)
end

function IncomeService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	d.DataService.onLoaded(function(player: Player)
		task.spawn(onLoaded, player)
	end)
	d.DataService.onReleased(function(player: Player)
		d.AntiExploit.unwatchCurrency(player)
	end)
	-- 1 Hz accrual + 2 Hz HUD push from one Heartbeat.
	local accrueAcc = 0
	local pushAcc = 0
	RunService.Heartbeat:Connect(function(dt: number)
		accrueAcc += dt
		pushAcc += dt
		local doAccrue = accrueAcc >= 1
		local doPush = pushAcc >= 1 / HUD_HZ
		if not doAccrue and not doPush then
			return
		end
		local accrueDt = accrueAcc
		if doAccrue then
			accrueAcc = 0
		end
		if doPush then
			pushAcc = 0
		end
		for _, player in Players:GetPlayers() do
			local rt = GameState.runtime(player)
			if rt == nil or not d.DataService.isLoaded(player) then
				continue
			end
			if doAccrue then
				-- LastSeen is stamped every second so offline accrual starts from the real
				-- exit time without a PlayerRemoving race against DataService's release.
				d.DataService.update(player, function(raw)
					local data = raw :: any
					if rt.incomePerSec > 0 then
						data.Cash =
							Economy.clampCurrency((data.Cash or 0) + rt.incomePerSec * accrueDt)
					end
					data.Stats.playSeconds += accrueDt
					data.LastSeen = os.time()
				end)
				if rt.incomePerSec > 0 then
					d.Leaderboards.submit(LEADERBOARD, player, IncomeService.cash(player))
				end
			end
			if doPush then
				IncomeService.pushState(player)
			end
		end
	end)
	d.Log.info(TAG, "started")
end

return IncomeService
