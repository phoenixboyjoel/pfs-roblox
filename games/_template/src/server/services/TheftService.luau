--!strict
-- TheftService: pick an item off another player's slot while their base is unlocked, carry it
-- (model welded above the carrier's head, WalkSpeed × carrySpeedMult), drop it if the owner
-- touches you or you die, deliver it into one of your free slots. Victims get a toast + the
-- item back on a drop.
--
-- Anti-grief (CaptureClash wave 9D, trimmed to what a 1–3 day prototype needs):
--   * Newbie aura: for `newbieAuraHours` after first join a player can only lose currency
--     (`newbieCurrencyFraction` of their cash), never items.
--   * Theft cap: at most `capPerVictimPer24h` successful thefts against one victim per 24 h.
--   * Underdog shield: players in the bottom `underdogRatio` of server net worth are immune
--     unless they stole in the last `underdogForfeitHours`.
--   * Mid-action leave: a carrier leaving/dying returns the item to the victim's slot.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Format = require(Shared.Format)
local Mutations = require(Shared.Mutations)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local GameState = require(script.Parent.GameState)
local PlotService = require(script.Parent.PlotService)
local IncomeService = require(script.Parent.IncomeService)
local LockService = require(script.Parent.LockService)
local Mark = require(script.Parent.Mark)

local TheftService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
}

local TAG = "Theft"
local DAY = 24 * 3600
local CARRY_OFFSET = CFrame.new(0, 3.2, 0)
local TOUCH_COOLDOWN = 0.5

local deps: Deps? = nil
local started = false
local promptsBound: { [Instance]: boolean } = {}
local lastTouch: { [Player]: number } = {}

local function requireDeps(): Deps
	assert(deps, "TheftService.Init must run before use")
	return deps :: Deps
end

local function data(player: Player): GameState.Profile?
	local profile = requireDeps().DataService.get(player)
	return if profile then profile.Data :: any else nil
end

local function rootOf(player: Player): BasePart?
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	return if root and root:IsA("BasePart") then root else nil
end

local function humanoidOf(player: Player): Humanoid?
	local character = player.Character
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
	return humanoid
end

-- Anti-grief checks ------------------------------------------------------------------------

function TheftService.isNewbie(victim: Player): boolean
	local d = data(victim)
	if d == nil then
		return true
	end
	local created = d.Meta.createdAt
	return created > 0 and (os.time() - created) < GameConfig.theft.newbieAuraHours * 3600
end

local function pruneTheftLog(log: { number })
	local cutoff = os.time() - DAY
	for i = #log, 1, -1 do
		if log[i] < cutoff then
			table.remove(log, i)
		end
	end
end

function TheftService.theftsAgainst(victim: Player): number
	local d = data(victim)
	if d == nil then
		return 0
	end
	pruneTheftLog(d.TheftLog)
	return #d.TheftLog
end

-- Bottom `underdogRatio` of online players by net worth (needs >= 3 players to mean anything).
function TheftService.isUnderdog(victim: Player): boolean
	local vd = data(victim)
	if vd == nil then
		return true
	end
	if
		vd.LastStoleAt > 0
		and os.time() - vd.LastStoleAt < GameConfig.theft.underdogForfeitHours * 3600
	then
		return false
	end
	local worths: { number } = {}
	for _, p in Players:GetPlayers() do
		local pd = data(p)
		if pd then
			table.insert(worths, GameState.netWorth(pd))
		end
	end
	if #worths < 3 then
		return false
	end
	table.sort(worths)
	local cutoffIndex = math.max(1, math.floor(#worths * GameConfig.theft.underdogRatio))
	return GameState.netWorth(vd) <= worths[cutoffIndex]
end

-- Returns nil when the theft may proceed, else the player-facing reason.
function TheftService.denyReason(thief: Player, victim: Player, plotIndex: number): string?
	if thief == victim then
		return "That's your own base."
	end
	if LockService.isPlotLocked(plotIndex) then
		return "Base is locked."
	end
	if TheftService.theftsAgainst(victim) >= GameConfig.theft.capPerVictimPer24h then
		return "They've been robbed enough today."
	end
	if TheftService.isUnderdog(victim) then
		return "Underdog shield: pick on someone your own size."
	end
	return nil
end

-- Carry state --------------------------------------------------------------------------------

local function setCarrySpeed(player: Player, carrying: boolean)
	local humanoid = humanoidOf(player)
	if humanoid then
		local attr = humanoid:GetAttribute("BaseWalkSpeed")
		local base = if typeof(attr) == "number"
			then attr
			else game:GetService("StarterPlayer").CharacterWalkSpeed
		humanoid.WalkSpeed = if carrying then base * GameConfig.theft.carrySpeedMult else base
	end
end

local function attachCarry(player: Player, model: Model)
	local root = rootOf(player)
	if root == nil then
		return
	end
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = false
			part.CanCollide = false
			part.Massless = true
		end
	end
	local body = model.PrimaryPart
	if body then
		model:PivotTo(root.CFrame * CARRY_OFFSET)
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = root
		weld.Part1 = body
		weld.Parent = body
		for _, part in model:GetDescendants() do
			if part:IsA("BasePart") and part ~= body then
				local w = Instance.new("WeldConstraint")
				w.Part0 = body
				w.Part1 = part
				w.Parent = part
			end
		end
	end
	model.Parent = player.Character
end

-- Returns the carried item to its victim (drop) or drops it entirely if the victim left.
local function returnToVictim(thief: Player, reason: string)
	local d = requireDeps()
	local rt = GameState.runtime(thief)
	if rt == nil or rt.carrying == nil then
		return
	end
	local carry = rt.carrying :: {
		item: GameState.OwnedItem,
		fromUserId: number,
		fromPlot: number,
		model: Model,
	}
	rt.carrying = nil
	carry.model:Destroy()
	setCarrySpeed(thief, false)
	local victim = Players:GetPlayerByUserId(carry.fromUserId)
	if victim and victim.Parent ~= nil then
		IncomeService.placeItem(victim, carry.item, 0)
		Remotes.Toast:FireClient(victim, {
			text = `Your {GameState.itemDef(carry.item.key) and (
				GameState.itemDef(carry.item.key) :: GameState.Item
			).name or carry.item.key} came back!`,
			kind = "success",
			seconds = 3,
		})
		d.Analytics.custom(thief, AnalyticsEvents.Custom.TheftFoiled, 1, { reason = reason })
	end
	Remotes.Toast:FireClient(
		thief,
		{ text = `Dropped it ({reason}).`, kind = "danger", seconds = 2, sound = "error" }
	)
	d.Log.info(TAG, "dropped", { thief = thief.UserId, reason = reason })
	IncomeService.pushState(thief)
end

-- Steal --------------------------------------------------------------------------------------

local function steal(thief: Player, plotIndex: number, slot: number)
	local d = requireDeps()
	local rt = GameState.runtime(thief)
	if rt == nil or not d.DataService.isLoaded(thief) then
		return
	end
	if rt.carrying ~= nil then
		Remotes.Toast:FireClient(
			thief,
			{ text = "Hands full! Deliver first.", kind = "warning", seconds = 2 }
		)
		return
	end
	local victim = PlotService.ownerOf(plotIndex)
	if victim == nil or not d.DataService.isLoaded(victim) then
		return
	end
	local pad = PlotService.slotPad(plotIndex, slot)
	local root = rootOf(thief)
	if pad == nil or root == nil then
		return
	end
	if (root.Position - pad.Position).Magnitude > GameConfig.theft.pickupDistance + 6 then
		d.AntiExploit.flag(thief, "steal:distance", 5)
		return
	end
	local reason = TheftService.denyReason(thief, victim, plotIndex)
	if reason ~= nil then
		Remotes.Toast:FireClient(
			thief,
			{ text = reason, kind = "danger", seconds = 2, sound = "error" }
		)
		return
	end
	local item = IncomeService.itemAt(victim, slot)
	if item == nil then
		return
	end

	-- Newbie aura: currency only.
	if TheftService.isNewbie(victim) then
		local take =
			math.floor(IncomeService.cash(victim) * GameConfig.theft.newbieCurrencyFraction)
		if take > 0 then
			IncomeService.addCash(victim, -take, AnalyticsEvents.Sku.Stolen)
			IncomeService.addCash(thief, take, AnalyticsEvents.Sku.Theft)
		end
		Remotes.Toast:FireClient(thief, {
			text = `Newbie aura: grabbed {Format.abbrev(take)} {GameConfig.theme.currencyName} instead.`,
			kind = "info",
			seconds = 3,
		})
		Remotes.Toast:FireClient(victim, {
			text = `{thief.DisplayName} swiped {Format.abbrev(take)} {GameConfig.theme.currencyName} (newbie aura kept your {GameConfig.theme.pluralNoun} safe).`,
			kind = "warning",
			seconds = 4,
		})
		d.Analytics.custom(thief, AnalyticsEvents.Custom.TheftStarted, 1, { mode = "newbie" })
		return
	end

	local removed = IncomeService.removeItem(victim, slot)
	if removed == nil then
		return
	end
	local model = GameState.buildItemModel(removed)
	rt.carrying =
		{ item = removed, fromUserId = victim.UserId, fromPlot = plotIndex, model = model }
	attachCarry(thief, model)
	setCarrySpeed(thief, true)
	d.DataService.update(thief, function(raw)
		(raw :: GameState.Profile).LastStoleAt = os.time()
	end)
	d.DataService.update(victim, function(raw)
		local vd = raw :: GameState.Profile
		pruneTheftLog(vd.TheftLog)
		table.insert(vd.TheftLog, os.time())
		vd.Stats.stolenFrom += 1
	end)
	local def = GameState.itemDef(removed.key)
	local label = if def then def.name else removed.key
	Remotes.Toast:FireClient(victim, {
		text = `{thief.DisplayName} is stealing your {label}! Hit them to drop it.`,
		kind = "danger",
		seconds = 4,
		sound = "theft_start",
	})
	Remotes.Toast:FireClient(thief, {
		text = `Got the {label}! Run it home.`,
		kind = "success",
		seconds = 3,
		sound = "theft_start",
	})
	d.Analytics.custom(thief, AnalyticsEvents.Custom.TheftStarted, 1, { key = removed.key })
	if not rt.firedFunnel.theft then
		rt.firedFunnel.theft = true
		d.Analytics.funnel(thief, AnalyticsEvents.FunnelStep.FirstTheft, "FirstTheft")
	end
	Mark.ok("theftstart", `{removed.key} from plot{plotIndex}`)
	d.Log.info(TAG, "started", { thief = thief.UserId, victim = victim.UserId, key = removed.key })
	IncomeService.pushState(thief)
	IncomeService.pushState(victim)
end

local function deliver(thief: Player, slot: number)
	local d = requireDeps()
	local rt = GameState.runtime(thief)
	if rt == nil or rt.carrying == nil then
		return
	end
	local carry = rt.carrying :: {
		item: GameState.OwnedItem,
		fromUserId: number,
		fromPlot: number,
		model: Model,
	}
	local own = PlotService.plotOf(thief)
	local root = rootOf(thief)
	if own == nil or root == nil then
		return
	end
	local floor = own.PrimaryPart
	if floor == nil or (root.Position - floor.Position).Magnitude > 40 then
		Remotes.Toast:FireClient(
			thief,
			{ text = "Deliver it at your own base.", kind = "warning", seconds = 2 }
		)
		return
	end
	local placed = IncomeService.placeItem(thief, carry.item, slot)
	if placed == nil then
		Remotes.Toast:FireClient(
			thief,
			{ text = "No free slot! Rebirth for more.", kind = "warning", seconds = 3 }
		)
		return
	end
	rt.carrying = nil
	carry.model:Destroy()
	setCarrySpeed(thief, false)
	d.DataService.update(thief, function(raw)
		(raw :: GameState.Profile).Stats.thefts += 1
	end)
	if GameConfig.economy.theftBounty > 0 then
		local def = GameState.itemDef(carry.item.key)
		if def then
			IncomeService.addCash(
				thief,
				math.floor(def.price * GameConfig.economy.theftBounty),
				AnalyticsEvents.Sku.Theft
			)
		end
	end
	local victim = Players:GetPlayerByUserId(carry.fromUserId)
	if victim then
		Remotes.Toast:FireClient(victim, {
			text = `{thief.DisplayName} got away with your {GameState.itemDef(carry.item.key) and (
				GameState.itemDef(carry.item.key) :: GameState.Item
			).name or carry.item.key}.`,
			kind = "danger",
			seconds = 4,
		})
		IncomeService.pushState(victim)
	end
	Remotes.Toast:FireClient(thief, {
		text = "Delivered! It's yours now.",
		kind = "success",
		seconds = 3,
		sound = "theft_delivered",
	})
	d.Analytics.custom(thief, AnalyticsEvents.Custom.TheftDelivered, 1, { key = carry.item.key })
	Mark.ok("theft", `{carry.item.key} slot{placed}`)
	d.Log.info(TAG, "delivered", { thief = thief.UserId, key = carry.item.key })
	IncomeService.pushState(thief)
end

-- Prompts ------------------------------------------------------------------------------------

-- Each slot pad gets a "Steal" prompt that only shows to non-owners while an item sits there.
-- A deliver prompt sits on the owner's own plot floor.
local function bindSlotPrompt(plotIndex: number, slot: number)
	local pad = PlotService.slotPad(plotIndex, slot)
	if pad == nil or promptsBound[pad] then
		return
	end
	promptsBound[pad] = true
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "StealPrompt"
	prompt.ActionText = "Steal"
	prompt.ObjectText = ""
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.GamepadKeyCode = Enum.KeyCode.ButtonX
	prompt.HoldDuration = 0.6
	prompt.MaxActivationDistance = GameConfig.theft.pickupDistance
	prompt.RequiresLineOfSight = false
	prompt.Enabled = false
	prompt.Triggered:Connect(function(player: Player)
		steal(player, plotIndex, slot)
	end)
	prompt.Parent = pad
	-- Enabled follows "has item": watch the pad's children.
	local function refresh()
		local model = pad:FindFirstChildOfClass("Model")
		prompt.Enabled = model ~= nil
		if model then
			local key = tostring(model:GetAttribute("ItemKey") or "")
			local def = GameState.itemDef(key)
			prompt.ObjectText = if def then def.name else key
		end
	end
	pad.ChildAdded:Connect(refresh)
	pad.ChildRemoved:Connect(refresh)
	refresh()
end

local function bindDeliverPrompt(plotIndex: number)
	local plot = PlotService.plot(plotIndex)
	local floor = if plot then plot.PrimaryPart else nil
	if floor == nil or promptsBound[floor] then
		return
	end
	promptsBound[floor] = true
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "DeliverPrompt"
	prompt.ActionText = "Deliver"
	prompt.ObjectText = "Stolen loot"
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.GamepadKeyCode = Enum.KeyCode.ButtonX
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = GameConfig.theft.deliverDistance * 2
	prompt.RequiresLineOfSight = false
	prompt.Enabled = true
	prompt.Triggered:Connect(function(player: Player)
		local rt = GameState.runtime(player)
		if rt and rt.plotIndex == plotIndex then
			deliver(player, 0)
		end
	end)
	prompt.Parent = floor
end

-- Owner touch = drop. Checked at 10 Hz from one Heartbeat (cheap: only carriers are scanned).
local function checkTouches()
	for thief, rt in GameState.allRuntimes() do
		if rt.carrying == nil then
			continue
		end
		local carry = rt.carrying :: {
			item: GameState.OwnedItem,
			fromUserId: number,
			fromPlot: number,
			model: Model,
		}
		local victim = Players:GetPlayerByUserId(carry.fromUserId)
		if victim == nil then
			continue
		end
		local thiefRoot = rootOf(thief)
		local victimRoot = rootOf(victim)
		if thiefRoot == nil or victimRoot == nil then
			continue
		end
		if (thiefRoot.Position - victimRoot.Position).Magnitude <= 4.5 then
			local last = lastTouch[thief] or 0
			if os.clock() - last > TOUCH_COOLDOWN then
				lastTouch[thief] = os.clock()
				if GameConfig.theft.dropOnHit then
					returnToVictim(thief, "owner caught you")
					Mark.ok("defense", `{victim.Name} caught {thief.Name}`)
				end
			end
		end
	end
end

-- Lifecycle ----------------------------------------------------------------------------------

function TheftService.Init(dependencies: Deps)
	deps = dependencies
	IncomeService.addStateProvider(function(player, state)
		state.newbieUntil = if TheftService.isNewbie(player)
			then (
				(data(player) :: GameState.Profile).Meta.createdAt
				+ GameConfig.theft.newbieAuraHours * 3600
			)
			else 0
	end)
end

function TheftService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	for plotIndex = 1, GameConfig.game.serverSize do
		for slot = 1, GameConfig.plot.maxSlots do
			bindSlotPrompt(plotIndex, slot)
		end
		bindDeliverPrompt(plotIndex)
	end
	Remotes.Steal:OnServerEvent(function(player: Player, plotIndex: number, slot: number)
		steal(player, plotIndex, slot)
	end)
	Remotes.Deliver:OnServerEvent(function(player: Player, slot: number)
		deliver(player, slot)
	end)
	local function bindPlayer(player: Player)
		player.CharacterAdded:Connect(function(character: Model)
			local humanoid = character:WaitForChild("Humanoid", 10)
			if humanoid and humanoid:IsA("Humanoid") then
				humanoid.Died:Connect(function()
					returnToVictim(player, "you fell")
				end)
			end
		end)
	end
	Players.PlayerAdded:Connect(bindPlayer)
	for _, player in Players:GetPlayers() do
		bindPlayer(player)
	end
	Players.PlayerRemoving:Connect(function(player: Player)
		local rt = GameState.runtime(player)
		if rt and rt.carrying ~= nil then
			returnToVictim(player, "left")
			Mark.ok("leave", "item returned")
		end
		lastTouch[player] = nil
	end)
	local acc = 0
	RunService.Heartbeat:Connect(function(dt: number)
		acc += dt
		if acc < 0.1 then
			return
		end
		acc = 0
		checkTouches()
	end)
	d.Log.info(
		TAG,
		"started",
		{ cap = GameConfig.theft.capPerVictimPer24h, mutationsKnown = #Mutations.names() }
	)
end

return TheftService
