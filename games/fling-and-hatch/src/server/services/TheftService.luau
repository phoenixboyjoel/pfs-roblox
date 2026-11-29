--!strict
-- TheftService: pick an item off another player's slot while their base is unlocked, carry it
-- (model welded above the carrier's head, WalkSpeed × carrySpeedMult), drop it if the owner
-- touches you or you die, deliver it into one of your free slots. Victims get a toast + the
-- item back on a drop.
--
-- Anti-grief (CaptureClash wave 9D, trimmed to what a 1–3 day prototype needs):
--   * Newbie aura: for `newbieAuraHours` after first join a player can only lose currency:
--     floor(cash × newbieCurrencyFraction) capped at `newbieMaxTake`, once per
--     `newbieCooldownSeconds` per (thief, victim); each grab counts toward the 24 h cap.
--   * Theft cap: at most `capPerVictimPer24h` thefts/grabs against one victim per 24 h.
--   * Underdog shield: net worth < `underdogRatio` × server median (>= 2 players) is immune
--     unless they stole in the last `underdogForfeitHours`.
--   * Mid-action leave: a carrier leaving/dying returns the item to the victim (slot, else
--     pocket); a victim leaving reclaims a carried item into their pocket before their save.
--   * Speed: carriers are dropped when the server-sampled path speed exceeds
--     base × carrySpeedMult × movement.carrierTolerance for two consecutive ~1 s windows
--     (Movement.sustainedExceeded; replication stalls up to 1 s are credited back). The carry
--     ring is seeded with the pad position at steal time, and deliver enforces a minimum
--     travel time from that pad (Movement.reachable), so "steal, teleport home" is caught even
--     if no sample lands between the two (verification 2026-11-01, P0-1 #1).
--   * Fly/hover: owner touch is judged on X/Z with an 8-stud vertical allowance, and a carrier
--     more than 12 studs above the ground for over 1 s is dropped (P0-1 #2).
--   * WalkSpeed is set by the server on carry start/end only. Client writes to WalkSpeed do not
--     replicate, so the server can neither see nor undo them; the position checks above are the
--     real defence. Distance checks use AntiExploit's position history (wasNear), not the
--     client position at request time.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.PFS.Shared
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Format = require(Shared.Format)
local Mutations = require(Shared.Mutations)
local Economy = require(Shared.Economy)
local Movement = require(Shared.Movement)
local TheftRules = require(Shared.TheftRules)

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
-- Carrier speed ring: 10 samples at 10 Hz ≈ 0.9–1.0 s window (P0-1 #3).
local CARRY_RING = 10
-- Owner touch: horizontal radius and vertical allowance (P0-1 #2).
local TOUCH_RADIUS_XZ = 4.5
local TOUCH_MAX_DY = 8
-- Hover drop: root more than HOVER_MAX_HEIGHT studs above the ground below it for longer than
-- HOVER_MAX_SECONDS. A standing root is ~3 studs up and a default jump peaks near 10.
local HOVER_MAX_HEIGHT = 12
local HOVER_MAX_SECONDS = 1
local HOVER_RAY_LENGTH = 200

local deps: Deps? = nil
local started = false
local promptsBound: { [Instance]: boolean } = {}
local lastTouch: { [Player]: number } = {}
local carryRings: { [Player]: { Movement.Sample } } = {}
-- Consecutive over-limit carry windows (Movement.sustainedExceeded) and hover start times.
local carryStreaks: { [Player]: number } = {}
local hoverSince: { [Player]: number } = {}
-- "thiefId:victimId" -> os.time() of the last newbie currency grab (per-pair cooldown).
local newbieGrabs: { [string]: number } = {}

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
	return TheftRules.recentCount(d.TheftLog, os.time(), DAY)
end

-- Underdog shield: victim net worth < underdogRatio × server median (>= 2 loaded players),
-- forfeited for `underdogForfeitHours` after the victim steals (TheftRules.isUnderdog).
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
	return TheftRules.isUnderdog(GameState.netWorth(vd), worths, GameConfig.theft.underdogRatio, 2)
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

type Carry = {
	item: GameState.OwnedItem,
	fromUserId: number,
	fromPlot: number,
	model: Model,
	-- os.clock() and pad position at steal time (deliver's minimum travel time, P0-1 #1).
	startedAt: number,
	fromPos: Vector3,
}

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

local function itemLabel(item: GameState.OwnedItem): string
	local def = GameState.itemDef(item.key)
	return if def then def.name else item.key
end

-- Clears the thief's carry state (model, ring, speed) without deciding where the item goes.
local function clearCarry(thief: Player): Carry?
	local rt = GameState.runtime(thief)
	if rt == nil or rt.carrying == nil then
		return nil
	end
	local carry = rt.carrying :: Carry
	rt.carrying = nil
	carryRings[thief] = nil
	carryStreaks[thief] = nil
	hoverSince[thief] = nil
	carry.model:Destroy()
	GameState.applyWalkSpeed(thief)
	return carry
end

-- Gives a carried item back to its owner: slot → pocket (pocketMax is ignored for a victim's
-- own item, so it is never destroyed or refunded). Returns false when the victim's profile is
-- gone (their beforeRelease hook already reclaimed anything carried from them).
local function giveBack(victim: Player?, item: GameState.OwnedItem): boolean
	if victim == nil or not requireDeps().DataService.isLoaded(victim) then
		return false
	end
	local placement = IncomeService.giveItem(victim, item, 0, { allowOverflow = true })
	if placement == nil then
		return false
	end
	Remotes.Toast:FireClient(victim, {
		text = if placement == "slot"
			then `Your {itemLabel(item)} came back!`
			else `Your {itemLabel(item)} came back (it's in your pocket).`,
		kind = "success",
		seconds = 3,
	})
	return true
end

-- Returns the carried item to its victim (drop).
local function returnToVictim(thief: Player, reason: string)
	local d = requireDeps()
	local carry = clearCarry(thief)
	if carry == nil then
		return
	end
	local victim = Players:GetPlayerByUserId(carry.fromUserId)
	if giveBack(victim, carry.item) then
		d.Analytics.custom(thief, AnalyticsEvents.Custom.TheftFoiled, 1, { reason = reason })
	else
		d.Log.error(TAG, "carried item could not be returned (victim profile gone)", {
			thief = thief.UserId,
			victim = carry.fromUserId,
			key = carry.item.key,
			uid = carry.item.uid,
		})
	end
	if thief.Parent ~= nil then
		Remotes.Toast:FireClient(
			thief,
			{ text = `Dropped it ({reason}).`, kind = "danger", seconds = 2, sound = "error" }
		)
		IncomeService.pushState(thief)
	end
	d.Log.info(TAG, "dropped", { thief = thief.UserId, reason = reason })
end

-- Steal --------------------------------------------------------------------------------------

local function newbieKey(thief: Player, victim: Player): string
	return `{thief.UserId}:{victim.UserId}`
end

local function pruneNewbieGrabs(now: number)
	for key, at in newbieGrabs do
		if now - at >= GameConfig.theft.newbieCooldownSeconds then
			newbieGrabs[key] = nil
		end
	end
end

-- Newbie aura: currency only, flat capped take, per-pair cooldown, counts toward the 24 h cap
-- and forfeits the thief's underdog shield exactly like an item theft (review P0-2).
local function newbieGrab(thief: Player, victim: Player)
	local d = requireDeps()
	local now = os.time()
	local key = newbieKey(thief, victim)
	local left =
		TheftRules.cooldownLeft(newbieGrabs[key], now, GameConfig.theft.newbieCooldownSeconds)
	if left > 0 then
		Remotes.Toast:FireClient(thief, {
			text = `Newbie aura: try again in {Format.clock(left)}.`,
			kind = "warning",
			seconds = 2,
			sound = "error",
		})
		return
	end
	newbieGrabs[key] = now
	if next(newbieGrabs) ~= nil and math.random() < 0.05 then
		pruneNewbieGrabs(now)
	end
	local take = 0
	d.DataService.update(victim, function(raw)
		local vd = raw :: GameState.Profile
		pruneTheftLog(vd.TheftLog)
		if #vd.TheftLog >= GameConfig.theft.capPerVictimPer24h then
			return
		end
		take = TheftRules.newbieTake(
			vd.Cash,
			GameConfig.theft.newbieCurrencyFraction,
			GameConfig.theft.newbieMaxTake
		)
		if take <= 0 then
			return
		end
		vd.Cash = Economy.clampCurrency(vd.Cash - take)
		table.insert(vd.TheftLog, now)
		vd.Stats.stolenFrom += 1
	end)
	if take <= 0 then
		Remotes.Toast:FireClient(
			thief,
			{ text = "Nothing to grab here.", kind = "info", seconds = 2 }
		)
		return
	end
	if take > 1000 then
		d.AntiExploit.expectCurrencyJump(thief, 3)
	end
	local paid = d.DataService.update(thief, function(raw)
		local td = raw :: GameState.Profile
		td.Cash = Economy.clampCurrency(td.Cash + take)
		td.LastStoleAt = now
	end)
	if not paid then
		-- Thief's profile went away mid-grab: give it back rather than destroy it.
		IncomeService.addCash(victim, take, AnalyticsEvents.Sku.Stolen)
		return
	end
	d.Analytics.economy(
		victim,
		"Sink",
		AnalyticsEvents.Currency.Cash,
		take,
		IncomeService.cash(victim),
		AnalyticsEvents.Transaction.Gameplay,
		AnalyticsEvents.Sku.Stolen,
		nil
	)
	d.Analytics.economy(
		thief,
		"Source",
		AnalyticsEvents.Currency.Cash,
		take,
		IncomeService.cash(thief),
		AnalyticsEvents.Transaction.Gameplay,
		AnalyticsEvents.Sku.Theft,
		nil
	)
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
	Mark.ok("newbiegrab", `{take}`)
	IncomeService.pushState(thief)
	IncomeService.pushState(victim)
end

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
	if pad == nil or rootOf(thief) == nil then
		return
	end
	-- Server-tracked position history, not the client's position at this instant (P1-3).
	if not d.AntiExploit.wasNear(thief, pad.Position, GameConfig.theft.pickupDistance + 6) then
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
	local seen = IncomeService.itemAt(victim, slot)
	if seen == nil then
		return
	end

	if TheftService.isNewbie(victim) then
		newbieGrab(thief, victim)
		return
	end

	-- Re-check lock, ownership, cap and the exact item inside the update that removes it: the
	-- victim may have locked (or the item changed) while this request waited (review P1-6).
	local removed: GameState.OwnedItem? = nil
	local abort: string? = nil
	local now = os.time()
	d.DataService.update(victim, function(raw)
		local vd = raw :: GameState.Profile
		if PlotService.ownerOf(plotIndex) ~= victim then
			return
		end
		if LockService.isPlotLocked(plotIndex) then
			abort = "Base is locked."
			return
		end
		local current = vd.Slots[GameState.slotKey(slot)]
		if current == nil or current.uid ~= (seen :: GameState.OwnedItem).uid then
			return
		end
		pruneTheftLog(vd.TheftLog)
		if #vd.TheftLog >= GameConfig.theft.capPerVictimPer24h then
			abort = "They've been robbed enough today."
			return
		end
		vd.Slots[GameState.slotKey(slot)] = nil
		table.insert(vd.TheftLog, now)
		vd.Stats.stolenFrom += 1
		removed = current
	end)
	if abort ~= nil then
		Remotes.Toast:FireClient(
			thief,
			{ text = abort, kind = "danger", seconds = 2, sound = "error" }
		)
		return
	end
	if removed == nil then
		return
	end
	local item = removed :: GameState.OwnedItem
	IncomeService.refreshSlot(victim, slot)
	IncomeService.recompute(victim)
	-- The thief may have left or died while the victim's update ran.
	local thiefRt = GameState.runtime(thief)
	if thief.Parent == nil or thiefRt == nil or thiefRt.carrying ~= nil or rootOf(thief) == nil then
		giveBack(victim, item)
		return
	end
	local model = GameState.buildItemModel(item)
	local startedAt = os.clock()
	local fromPos = pad.Position
	thiefRt.carrying = {
		item = item,
		fromUserId = victim.UserId,
		fromPlot = plotIndex,
		model = model,
		startedAt = startedAt,
		fromPos = fromPos,
	}
	-- Seed with the pad: a teleport home on the next frame is then inside the first judged
	-- window instead of before it (P0-1 #1).
	carryRings[thief] =
		{ { x = fromPos.X, y = fromPos.Y, z = fromPos.Z, t = startedAt, since = startedAt } }
	carryStreaks[thief] = 0
	hoverSince[thief] = nil
	attachCarry(thief, model)
	GameState.applyWalkSpeed(thief)
	d.DataService.update(thief, function(raw)
		(raw :: GameState.Profile).LastStoleAt = now
	end)
	local label = itemLabel(item)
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
	d.Analytics.custom(thief, AnalyticsEvents.Custom.TheftStarted, 1, { key = item.key })
	if not thiefRt.firedFunnel.theft then
		thiefRt.firedFunnel.theft = true
		d.Analytics.funnel(thief, AnalyticsEvents.FunnelStep.FirstTheft, "FirstTheft")
	end
	Mark.ok("theftstart", `{item.key} from plot{plotIndex}`)
	d.Log.info(TAG, "started", { thief = thief.UserId, victim = victim.UserId, key = item.key })
	IncomeService.pushState(thief)
	IncomeService.pushState(victim)
end

-- Carrier speed ceiling: base × carrySpeedMult × carrierTolerance (1.2: a Speed Coil carrier
-- may move at most 24 × 0.6 × 1.2 = 17.3 studs/s).
local function carrierMaxSpeed(thief: Player): number
	return GameState.baseWalkSpeed(thief)
		* GameConfig.theft.carrySpeedMult
		* GameConfig.movement.carrierTolerance
end

local function deliver(thief: Player, slot: number)
	local d = requireDeps()
	local rt = GameState.runtime(thief)
	if rt == nil or rt.carrying == nil then
		return
	end
	local carry = rt.carrying :: Carry
	local own = PlotService.plotOf(thief)
	if own == nil or rootOf(thief) == nil then
		return
	end
	local floor = own.PrimaryPart
	if floor == nil or not d.AntiExploit.wasNear(thief, floor.Position, 40) then
		Remotes.Toast:FireClient(
			thief,
			{ text = "Deliver it at your own base.", kind = "warning", seconds = 2 }
		)
		return
	end
	-- Minimum travel time from the pad (independent of sample timing). Slack = the deliver
	-- radius above + the steal radius, so an honest carrier at full speed always passes.
	local elapsed = os.clock() - carry.startedAt
	local fp, fl = carry.fromPos, floor.Position
	if
		not Movement.reachable(
			{ x = fp.X, y = fp.Y, z = fp.Z },
			{ x = fl.X, y = fl.Y, z = fl.Z },
			elapsed,
			carrierMaxSpeed(thief),
			40 + GameConfig.theft.pickupDistance + 6
		)
	then
		d.AntiExploit.flag(thief, "theft:deliver-fast", 10)
		d.Log.warn(TAG, "delivered faster than possible", {
			thief = thief.UserId,
			elapsed = elapsed,
			distance = math.floor((fl - fp).Magnitude),
		})
		returnToVictim(thief, "too fast")
		Mark.ok("speeddrop", `{thief.Name} deliver {elapsed}`)
		return
	end
	local placed = IncomeService.placeItem(thief, carry.item, slot)
	if placed == nil then
		-- Full burrow: keep-your-best (brief.md C1). Without this, anyone who flings could
		-- never deliver, because flings fill every free slot.
		local best = IncomeService.giveBest(thief, carry.item)
		if best == nil or best.kind == "none" then
			Remotes.Toast:FireClient(thief, {
				text = `It can't beat anything in your {GameConfig.theme.baseNoun}. Rebirth for more slots.`,
				kind = "warning",
				seconds = 3,
			})
			return
		end
		placed = best.slot
		if best.displaced ~= nil then
			Remotes.Toast:FireClient(thief, {
				text = if best.displacedTo == "pocket"
					then `Your {itemLabel(best.displaced)} moved to your pocket.`
					else `Your {itemLabel(best.displaced)} was released to make room.`,
				kind = "info",
				seconds = 3,
			})
		end
	end
	clearCarry(thief)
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
			text = `{thief.DisplayName} got away with your {itemLabel(carry.item)}.`,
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

-- Carrier tick at 10 Hz (one Heartbeat; only carriers are scanned):
--   * server-sampled speed check: horizontal path speed over the last ~1 s above
--     carrierMaxSpeed for two consecutive windows drops the item back and flags (P0-1);
--   * hover check: > HOVER_MAX_HEIGHT above the ground for > HOVER_MAX_SECONDS drops it;
--   * owner touch (XZ radius + vertical allowance) = drop.
-- There is deliberately no per-tick WalkSpeed write: the server's Humanoid.WalkSpeed only
-- changes when the server writes it, so a per-tick "re-assert" would never fire against a
-- client-side speed hack (verification P3).
local function heightAboveGround(thief: Player, root: BasePart): number
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local exclude: { Instance } = {}
	if thief.Character then
		table.insert(exclude, thief.Character)
	end
	params.FilterDescendantsInstances = exclude
	local hit = Workspace:Raycast(root.Position, Vector3.new(0, -HOVER_RAY_LENGTH, 0), params)
	return if hit then root.Position.Y - hit.Position.Y else HOVER_RAY_LENGTH
end

local function tickCarriers()
	local d = requireDeps()
	local now = os.clock()
	for thief, rt in GameState.allRuntimes() do
		if rt.carrying == nil then
			continue
		end
		local carry = rt.carrying :: Carry
		local thiefRoot = rootOf(thief)
		if thiefRoot == nil then
			continue
		end
		local ring = carryRings[thief]
		if ring == nil then
			ring = {}
			carryRings[thief] = ring
		end
		local pos = thiefRoot.Position
		Movement.push(
			ring :: { Movement.Sample },
			{ x = pos.X, y = pos.Y, z = pos.Z, t = now },
			CARRY_RING
		)
		local exceeded, streak, speed = Movement.sustainedExceeded(
			ring :: { Movement.Sample },
			carrierMaxSpeed(thief),
			carryStreaks[thief] or 0
		)
		carryStreaks[thief] = streak
		if exceeded then
			d.AntiExploit.flag(thief, "theft:speed", 10)
			d.Log.warn(TAG, "carrier too fast", {
				thief = thief.UserId,
				speed = math.floor(speed),
				max = carrierMaxSpeed(thief),
			})
			returnToVictim(thief, "too fast")
			Mark.ok("speeddrop", `{thief.Name} {math.floor(speed)}`)
			continue
		end
		local hovering, since = Movement.hoverCheck(
			hoverSince[thief],
			heightAboveGround(thief, thiefRoot),
			now,
			HOVER_MAX_HEIGHT,
			HOVER_MAX_SECONDS
		)
		if since ~= nil then
			hoverSince[thief] = since
		else
			hoverSince[thief] = nil
		end
		if hovering then
			d.AntiExploit.flag(thief, "theft:hover", 10)
			d.Log.warn(TAG, "carrier hovering", { thief = thief.UserId })
			returnToVictim(thief, "too high")
			Mark.ok("hoverdrop", thief.Name)
			continue
		end
		local victim = Players:GetPlayerByUserId(carry.fromUserId)
		local victimRoot = if victim then rootOf(victim) else nil
		if victimRoot == nil then
			continue
		end
		local tp, vp = thiefRoot.Position, victimRoot.Position
		if
			Movement.touching(
				{ x = tp.X, y = tp.Y, z = tp.Z },
				{ x = vp.X, y = vp.Y, z = vp.Z },
				TOUCH_RADIUS_XZ,
				TOUCH_MAX_DY
			)
		then
			local last = lastTouch[thief] or 0
			if now - last > TOUCH_COOLDOWN then
				lastTouch[thief] = now
				if GameConfig.theft.dropOnHit then
					returnToVictim(thief, "owner caught you")
					Mark.ok("defense", `{(victim :: Player).Name} caught {thief.Name}`)
				end
			end
		end
	end
end

-- DataService.beforeRelease: runs inside the leaver's release, before EndSession.
--   * the leaver was carrying -> item back to its victim;
--   * someone was carrying FROM the leaver -> item into the leaver's Pocket (this save), and
--     the carrier's hands are emptied (review P1-5).
local function onBeforeRelease(player: Player)
	local d = requireDeps()
	local rt = GameState.runtime(player)
	if rt ~= nil and rt.carrying ~= nil then
		returnToVictim(player, "left")
		Mark.ok("leave", "item returned")
	end
	for thief, thiefRt in GameState.allRuntimes() do
		if thief == player or thiefRt.carrying == nil then
			continue
		end
		local carry = thiefRt.carrying :: Carry
		if carry.fromUserId ~= player.UserId then
			continue
		end
		local saved = d.DataService.update(player, function(raw)
			table.insert((raw :: GameState.Profile).Pocket, carry.item)
		end)
		if not saved then
			d.Log.error(TAG, "victim left; carried item could not be pocketed", {
				victim = player.UserId,
				key = carry.item.key,
			})
		end
		clearCarry(thief)
		Remotes.Toast:FireClient(thief, {
			text = `The owner left; the {itemLabel(carry.item)} went home with them.`,
			kind = "info",
			seconds = 3,
		})
		IncomeService.pushState(thief)
		Mark.ok("victimleft", carry.item.key)
	end
end

-- Lifecycle ----------------------------------------------------------------------------------

function TheftService.Init(dependencies: Deps)
	deps = dependencies
	IncomeService.addStateProvider(function(player, state)
		-- Guard: providers run every 0.5 s and the profile may not be loaded yet (P1-7).
		local pd = data(player)
		if pd == nil then
			return
		end
		state.newbieUntil = if TheftService.isNewbie(player)
			then pd.Meta.createdAt + GameConfig.theft.newbieAuraHours * 3600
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
	d.DataService.beforeRelease(function(player: Player)
		onBeforeRelease(player)
	end)
	Players.PlayerAdded:Connect(bindPlayer)
	for _, player in Players:GetPlayers() do
		bindPlayer(player)
	end
	Players.PlayerRemoving:Connect(function(player: Player)
		-- Backup for a leaver whose profile never loaded (beforeRelease did not run).
		local rt = GameState.runtime(player)
		if rt and rt.carrying ~= nil then
			returnToVictim(player, "left")
			Mark.ok("leave", "item returned")
		end
		lastTouch[player] = nil
		carryRings[player] = nil
		carryStreaks[player] = nil
		hoverSince[player] = nil
	end)
	local acc = 0
	RunService.Heartbeat:Connect(function(dt: number)
		acc += dt
		if acc < 0.1 then
			return
		end
		acc = 0
		tickCarriers()
	end)
	d.Log.info(
		TAG,
		"started",
		{ cap = GameConfig.theft.capPerVictimPer24h, mutationsKnown = #Mutations.names() }
	)
end

return TheftService
