--!strict
-- AssemblyService: the one thing this prototype adds to the template loop. Belt parts do not go
-- to a plot slot; they mount on the mannequin in the buyer's plot (profile `Workbench`, one part
-- per slot: Head, Body, Legs). The third part completes a figure in the SAME update: the
-- workbench is emptied and the figure is placed like any template item (slot -> pocket), so
-- income, theft, lock and rebirth treat it as an ordinary owned item. Three parts of one
-- character make a Perfect, which is also what fills the collection index.
--
-- Server authority: clients only ever send the template's `Buy` intent. Which slot a part
-- mounts in, whether a figure completes, its name, tier and value all come from GameConfig
-- through FigureCatalog; nothing here trusts a client value.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Mutations = require(Shared.Mutations)
local Format = require(Shared.Format)
local Economy = require(Shared.Economy)
local AnalyticsEvents = require(Shared.AnalyticsEvents)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local FigureRules = require(ReplicatedStorage.Game.Shared.FigureRules)
local FigureCatalog = require(ReplicatedStorage.Game.Shared.FigureCatalog)
local GameState = require(script.Parent.GameState)
local PlotService = require(script.Parent.PlotService)
local IncomeService = require(script.Parent.IncomeService)
local Mark = require(script.Parent.Mark)

local AssemblyService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
}

export type Status = "mounted" | "completed" | "rejected"

export type Result = {
	status: Status,
	-- Mannequin slot the part went to (nil when rejected).
	slot: string?,
	-- Parts on the mannequin after this call (0 right after a completion).
	mounted: number,
	-- Set when status == "completed".
	figure: GameState.OwnedItem?,
	placement: IncomeService.Placement?,
	value: number,
	tier: string?,
	-- Character key when the figure is a Perfect.
	perfect: string?,
}

type Stand = {
	model: Model,
	parts: Folder,
	ghosts: { [string]: BasePart },
	label: TextLabel,
	top: CFrame,
}

local TAG = "Assembly"
local SLOT_TOTAL = #FigureRules.SLOTS
-- Plot-local position of the mannequin: front-left corner, clear of the door-to-pedestal path
-- (pedestal rows end at z = 4 with plot.maxSlots = 12; the owner spawns at z = 17).
local STAND_OFFSET = Vector3.new(-13, 0, 13)
local STAND_SIZE = Vector3.new(5, 0.4, 5)
local FLOOR_HEIGHT = 1
-- Height of each slot's piece center above the stand, matching the finished figure's stack.
local SLOT_HEIGHT: { [string]: number } = { Legs = 0.5, Body = 1.7, Head = 3.45 }
local GHOST_SIZE: { [string]: Vector3 } = {
	Legs = Vector3.new(1.3, 1, 0.9),
	Body = Vector3.new(1.5, 1.4, 1.1),
	Head = Vector3.new(2.4, 2.4, 2.4),
}
local GHOST_COLOR = Color3.fromRGB(230, 222, 208)
local GHOST_SHOWN = 0.78
local STAND_COLOR = Color3.fromRGB(70, 60, 52)
local STIPEND_CHECK_SECONDS = 5

local deps: Deps? = nil
local started = false
local stands: { [number]: Stand } = {}
-- Players whose first figure this session already printed its income-tick marker.
local tickMarked: { [Player]: boolean } = {}

local function requireDeps(): Deps
	assert(deps, "AssemblyService.Init must run before use")
	return deps :: Deps
end

local function profileData(player: Player): GameState.Profile?
	local profile = requireDeps().DataService.get(player)
	return if profile then profile.Data :: GameState.Profile else nil
end

-- The workbench table of a profile, created if a hand-edited profile lost it.
local function benchOf(data: GameState.Profile): { [string]: GameState.OwnedItem }
	if type(data.Workbench) ~= "table" then
		data.Workbench = {}
	end
	return data.Workbench
end

local function partDef(key: string): GameConfig.Item?
	local def = GameConfig.itemByKey[key]
	if def == nil or def.slot == nil then
		return nil
	end
	return def
end

-- The part mounted in `slot`, or nil when the slot is empty OR holds something that is no longer
-- a part of that slot (its character left the roster). An orphan counts as empty everywhere, so
-- it can never jam the mannequin.
local function mountedAt(
	bench: { [string]: GameState.OwnedItem },
	slot: string
): GameState.OwnedItem?
	local item = bench[slot]
	if item == nil then
		return nil
	end
	local def = partDef(item.key)
	if def == nil or def.slot ~= slot then
		return nil
	end
	return item
end

-- Drops orphaned bench entries. Only call inside a DataService.update callback. Returns how
-- many were removed.
local function sanitizeBench(data: GameState.Profile): number
	local bench = benchOf(data)
	local removed = 0
	for slot in bench do
		if mountedAt(bench, slot) == nil then
			bench[slot] = nil
			removed += 1
		end
	end
	return removed
end

-- Valid parts on the mannequin.
local function validCount(bench: { [string]: GameState.OwnedItem }): number
	local n = 0
	for _, slot in FigureRules.SLOTS do
		if mountedAt(bench, slot) ~= nil then
			n += 1
		end
	end
	return n
end

-- Mannequin stands ---------------------------------------------------------------------------

local function buildStand(index: number): Stand?
	local plot = PlotService.plot(index)
	local floor = if plot then plot:FindFirstChild("Floor") else nil
	if plot == nil or floor == nil or not floor:IsA("BasePart") then
		return nil
	end
	local model = Instance.new("Model")
	model.Name = "Mannequin"

	local pad = Instance.new("Part")
	pad.Name = "Stand"
	pad.Anchored = true
	pad.Size = STAND_SIZE
	pad.CFrame = floor.CFrame
		* CFrame.new(STAND_OFFSET + Vector3.new(0, FLOOR_HEIGHT / 2 + STAND_SIZE.Y / 2, 0))
	pad.Color = STAND_COLOR
	pad.Material = Enum.Material.Slate
	pad.TopSurface = Enum.SurfaceType.Smooth
	pad.Parent = model
	-- Faces the door (part models look down local -Z; the door is at plot-local +Z).
	local top = pad.CFrame * CFrame.new(0, STAND_SIZE.Y / 2, 0) * CFrame.Angles(0, math.pi, 0)

	local ghosts: { [string]: BasePart } = {}
	for _, slot in FigureRules.SLOTS do
		local ghost = Instance.new("Part")
		ghost.Name = `Ghost{slot}`
		ghost.Anchored = true
		ghost.CanCollide = false
		ghost.CanQuery = false
		ghost.CanTouch = false
		ghost.CastShadow = false
		ghost.Shape = if slot == "Head" then Enum.PartType.Ball else Enum.PartType.Block
		ghost.Size = GHOST_SIZE[slot]
		ghost.Color = GHOST_COLOR
		ghost.Material = Enum.Material.SmoothPlastic
		ghost.Transparency = GHOST_SHOWN
		ghost.CFrame = top * CFrame.new(0, SLOT_HEIGHT[slot], 0)
		ghost.Parent = model
		ghosts[slot] = ghost
	end

	local gui = Instance.new("BillboardGui")
	gui.Name = "MannequinGui"
	gui.Size = UDim2.fromOffset(200, 30)
	gui.StudsOffsetWorldSpace = Vector3.new(0, 6.2, 0)
	gui.MaxDistance = 90
	gui.LightInfluence = 0
	local label = Instance.new("TextLabel")
	label.Name = "Count"
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Text = ""
	label.TextSize = 20
	label.TextScaled = false
	label.FontFace = Font.fromEnum(Enum.Font.FredokaOne)
	label.TextColor3 = Color3.fromRGB(255, 201, 77)
	label.TextStrokeTransparency = 0.4
	label.TextStrokeColor3 = Color3.fromRGB(10, 10, 16)
	label.Parent = gui
	gui.Parent = pad

	local parts = Instance.new("Folder")
	parts.Name = "Parts"
	parts.Parent = model

	model.PrimaryPart = pad
	model.Parent = plot
	return { model = model, parts = parts, ghosts = ghosts, label = label, top = top }
end

-- TODO(joel): placeholder copy for the sign above the mannequin.
local function standText(mounted: number): string
	return `MANNEQUIN {mounted}/{SLOT_TOTAL}`
end

local function renderStand(stand: Stand, bench: { [string]: GameState.OwnedItem })
	for _, child in stand.parts:GetChildren() do
		child:Destroy()
	end
	for _, slot in FigureRules.SLOTS do
		local item = bench[slot]
		stand.ghosts[slot].Transparency = if item ~= nil then 1 else GHOST_SHOWN
		if item ~= nil then
			-- Carries a `Uid` attribute, so PlotService.release cleans it up when the owner leaves.
			local model = GameState.buildItemModel(item)
			model:PivotTo(stand.top * CFrame.new(0, SLOT_HEIGHT[slot], 0))
			model:SetAttribute("MannequinSlot", slot)
			model.Parent = stand.parts
		end
	end
	stand.label.Text = standText(FigureRules.mountedCount(bench))
end

-- Redraws the player's mannequin from profile data (join, mount, completion, admin wipe).
function AssemblyService.refresh(player: Player)
	local rt = GameState.runtime(player)
	local data = profileData(player)
	if rt == nil or rt.plotIndex == 0 or data == nil then
		return
	end
	local stand = stands[rt.plotIndex]
	if stand then
		renderStand(stand, benchOf(data))
	end
end

-- Rules ---------------------------------------------------------------------------------------

-- Whether `key` could mount on the player's mannequin right now, and a toast-ready reason if
-- not. A pre-check only: addPartInData re-checks inside the update.
function AssemblyService.canMount(player: Player, key: string): (boolean, string?)
	local def = partDef(key)
	if def == nil then
		return false, "That is not a part."
	end
	local data = profileData(player)
	if data == nil then
		return false, "Still loading. Try again in a moment."
	end
	local slot = def.slot :: string
	if mountedAt(benchOf(data), slot) ~= nil then
		return false, `Your mannequin already has a {string.lower(slot)}. Finish this figure first!`
	end
	return true, nil
end

-- True when mounting `key` now would complete the player's figure (it is the last missing slot).
function AssemblyService.wouldComplete(player: Player, key: string): boolean
	local def = partDef(key)
	local data = profileData(player)
	if def == nil or data == nil then
		return false
	end
	local bench = benchOf(data)
	return mountedAt(bench, def.slot :: string) == nil and validCount(bench) == SLOT_TOTAL - 1
end

-- Floor price of filling every mannequin slot that is empty, treating `alsoFilled` as filled
-- and `alsoEmpty` as empty. The floor price of a slot is the starter character's part for it,
-- which SpawnService keeps on the belt at all times.
local function floorCost(
	bench: { [string]: GameState.OwnedItem },
	alsoFilled: string?,
	alsoEmpty: string?
): number
	local floorCharacter = GameConfig.figure.starterKit.character
	local cost = 0
	for _, slot in FigureRules.SLOTS do
		local empty = slot == alsoEmpty or (slot ~= alsoFilled and mountedAt(bench, slot) == nil)
		if empty then
			local floor = FigureCatalog.part(floorCharacter, slot)
			cost += if floor then floor.price else 0
		end
	end
	return cost
end

-- True while nothing can earn for this profile: no figure on a pedestal and none in the pocket
-- waiting to be placed. This is the state in which running out of cash is a dead end.
local function nothingEarning(data: GameState.Profile): boolean
	return GameState.usedSlots(data) == 0 and #data.Pocket == 0
end

-- What the player still has to spend, at floor prices, to finish the figure after mounting
-- `key`. 0 when `key` completes the figure or is not a part.
function AssemblyService.costToFinishAfter(player: Player, key: string): number
	local def = partDef(key)
	local data = profileData(player)
	if def == nil or data == nil then
		return 0
	end
	return floorCost(benchOf(data), def.slot, nil)
end

-- A finished figure made of three parts (one per slot), or nil if the three are not one Head,
-- one Body and one Legs. It keeps the mutation of its most valuable part
-- (FigureRules.figureMutation).
function AssemblyService.makeFigure(
	head: GameState.OwnedItem,
	body: GameState.OwnedItem,
	legs: GameState.OwnedItem
): GameState.OwnedItem?
	local key = FigureCatalog.figureKey(head.key, body.key, legs.key)
	if key == nil then
		return nil
	end
	local priced = {}
	for _, part in { head, body, legs } do
		local def = partDef(part.key)
		table.insert(priced, { price = if def then def.price else 0, mutation = part.mutation })
	end
	local mutation = FigureRules.figureMutation(priced, Mutations.multiplier)
	return GameState.newOwnedItem(key, mutation)
end

-- Mounts `item` on the mannequin inside a DataService.update callback. Never yields and never
-- calls DataService. When it fills the last slot the figure is built and placed in the same
-- update, so there is no moment where three parts are spent and no figure exists. Call
-- AssemblyService.afterAdd once the update has returned.
function AssemblyService.addPartInData(
	data: GameState.Profile,
	player: Player,
	item: GameState.OwnedItem
): Result
	local rejected: Result = { status = "rejected", mounted = 0, value = 0 }
	local def = partDef(item.key)
	if def == nil then
		return rejected
	end
	local slot = def.slot :: string
	-- Orphans (parts of a character since removed from the roster) are dropped first, so they
	-- neither block this slot nor reach makeFigure.
	sanitizeBench(data)
	local bench = benchOf(data)
	rejected.mounted = FigureRules.mountedCount(bench)
	if bench[slot] ~= nil then
		return rejected
	end
	bench[slot] = item
	if not FigureRules.isComplete(bench) then
		return {
			status = "mounted",
			slot = slot,
			mounted = FigureRules.mountedCount(bench),
			value = 0,
		}
	end

	local figure = AssemblyService.makeFigure(bench.Head, bench.Body, bench.Legs)
	if figure == nil then
		-- Unreachable after sanitizeBench with a valid roster (BuildHealth checks it at boot).
		-- If it ever happens, refuse the part rather than strand three on a full mannequin.
		bench[slot] = nil
		return rejected
	end
	-- Place first, clear the bench second: nothing between them can fail, and if that ever
	-- changes the parts are still on the mannequin.
	-- allowOverflow: a figure the player paid three parts for is never auto-sold for a refund.
	local placement, value =
		IncomeService.placeInData(data, player, figure, 0, { allowOverflow = true })
	data.Workbench = {}
	data.Stats.figures = (data.Stats.figures or 0) + 1

	local figureDef = FigureCatalog.resolve(figure.key)
	local tier = if figureDef then figureDef.tier else nil
	local perfect: string? = nil
	if tier == "Perfect" then
		perfect = def.character
		if perfect ~= nil then
			if type(data.Index) ~= "table" then
				data.Index = {}
			end
			data.Index[perfect] = (data.Index[perfect] or 0) + 1
		end
		data.Stats.perfects = (data.Stats.perfects or 0) + 1
	end
	local done: Result = {
		status = "completed",
		slot = slot,
		mounted = 0,
		figure = figure,
		placement = placement :: IncomeService.Placement,
		value = value,
		tier = tier,
		perfect = perfect,
	}
	return done
end

local function indexCount(data: GameState.Profile): number
	local n = 0
	if type(data.Index) == "table" then
		for _ in data.Index do
			n += 1
		end
	end
	return n
end

-- After-commit half of addPartInData: redraws the mannequin, runs the template's placement
-- follow-up for a finished figure, toasts, prints the regression markers and pushes HUD state.
function AssemblyService.afterAdd(player: Player, item: GameState.OwnedItem, result: Result)
	if result.status == "rejected" then
		return
	end
	AssemblyService.refresh(player)
	local def = GameState.itemDef(item.key)
	local slot = result.slot or "?"

	local rt = GameState.runtime(player)
	local plotIndex = if rt then rt.plotIndex else 0
	if result.status == "mounted" then
		Mark.ok("part", `{item.key} {slot} {result.mounted}/{SLOT_TOTAL}`)
		-- Only the owner's client reacts to a mount, so only the owner is told.
		Remotes.Assembly_Event:FireClient(player, {
			kind = "mounted",
			userId = player.UserId,
			plotIndex = plotIndex,
			slot = slot,
			key = item.key,
			name = if def then def.name else item.key,
			rarity = if def then def.rarity else "Common",
			mutation = item.mutation,
			mounted = result.mounted,
		})
		Remotes.Toast:FireClient(player, {
			text = `{if def then def.name else item.key} mounted! {result.mounted}/{SLOT_TOTAL}`,
			kind = "rarity",
			color = nil,
			seconds = 2,
			sound = "purchase",
		})
		IncomeService.pushState(player)
		return
	end

	local figure = result.figure :: GameState.OwnedItem
	local figureDef = GameState.itemDef(figure.key)
	local tier = result.tier or "Mashup"
	local mult = GameConfig.figure.multipliers[tier] or 1
	Mark.ok("part", `{item.key} {slot} {SLOT_TOTAL}/{SLOT_TOTAL}`)
	local cashBefore = IncomeService.cash(player)
	IncomeService.afterPlaced(
		player,
		figure,
		result.placement :: IncomeService.Placement,
		result.value
	)
	local where = if result.placement == "slot" then `slot{result.value}` else "pocket"
	Mark.ok("figure", `{figure.key} {tier} {where}`)
	if result.perfect ~= nil then
		Mark.ok("perfect", `{result.perfect} x{mult}`)
	end
	requireDeps().Log.info(TAG, "figure built", {
		userId = player.UserId,
		key = figure.key,
		tier = tier,
		mutation = figure.mutation,
		placement = result.placement,
	})
	-- The owner's client shows the completion banner from this event; everyone gets the world
	-- effect at the pedestal. (A figure that went to the pocket already got IncomeService's toast.)
	Remotes.Assembly_Event:FireAllClients({
		kind = "completed",
		userId = player.UserId,
		plotIndex = plotIndex,
		slot = slot,
		key = figure.key,
		name = if figureDef then figureDef.name else figure.key,
		rarity = if figureDef then figureDef.rarity else "Common",
		mutation = figure.mutation,
		mounted = 0,
		tier = tier,
		mult = mult,
		-- What it actually earns for this player: mutation, rebirth and passes included, the
		-- same number the pedestal nameplate shows.
		income = GameState.itemIncome(
			figure,
			IncomeService.rebirthMult(player),
			IncomeService.passMult(player)
		),
		plotSlot = if result.placement == "slot" then result.value else 0,
	})
	-- Regression marker: the first figure of a session must be earning 3 s later. Judged on the
	-- income rate, not on cash going up, so buying another part in that window is not a fail.
	if result.placement == "slot" and not tickMarked[player] then
		tickMarked[player] = true
		task.delay(3, function()
			if player.Parent == nil then
				return
			end
			local rate = IncomeService.incomeOf(player)
			local data = profileData(player)
			if rate <= 0 and (data == nil or GameState.usedSlots(data) == 0) then
				-- The figure is gone again (rebirth, wipe or theft inside the window): that is
				-- not an income failure. Say nothing and judge the next figure instead.
				tickMarked[player] = nil
				return
			end
			Mark.print(
				"incometick",
				if rate > 0 then "ok" else "fail",
				`{Format.abbrev(cashBefore)}->{Format.abbrev(IncomeService.cash(player))} +{Format.abbrev(
					rate
				)}/s`
			)
		end)
	end
	IncomeService.pushState(player)
end

-- Mounts `item` in one update and runs the after-commit half. nil when the profile is gone.
function AssemblyService.addPart(player: Player, item: GameState.OwnedItem): Result?
	local result: Result? = nil
	requireDeps().DataService.update(player, function(raw)
		result = AssemblyService.addPartInData(raw :: GameState.Profile, player, item)
	end)
	if result == nil then
		return nil
	end
	AssemblyService.afterAdd(player, item, result :: Result)
	return result
end

export type DiscardRefusal = "empty" | "reserve"

-- Takes the part off `slot` and pays back `plot.pocketOverflowRefund` of what it cost (the
-- same rate the template uses when it has to sell an item that does not fit). One update:
-- the part and the refund move together or not at all. Returns the refund, or nil and why:
-- "empty" (nothing there, or the profile is gone) or "reserve".
--
-- "reserve" is the no-soft-lock rule again. A removal pays half but re-opens a whole slot, so
-- while nothing is earning it is refused if the player would end up holding less than the floor
-- price of every slot left empty.
function AssemblyService.discard(player: Player, slot: string): (number?, DiscardRefusal?)
	local d = requireDeps()
	local removed: GameState.OwnedItem? = nil
	local refusal: DiscardRefusal = "empty"
	local refund = 0
	local balance = 0
	d.DataService.update(player, function(raw)
		local data = raw :: GameState.Profile
		sanitizeBench(data)
		local bench = benchOf(data)
		local item = bench[slot]
		if item == nil then
			return
		end
		local def = partDef(item.key)
		local back = math.floor(
			(if def then def.price else 0)
				* Mutations.multiplier(item.mutation)
				* GameConfig.plot.pocketOverflowRefund
		)
		if nothingEarning(data) and (data.Cash or 0) + back < floorCost(bench, nil, slot) then
			refusal = "reserve"
			return
		end
		if back > 1000 then
			-- A big refund is a legitimate jump; tell the currency watch before it lands.
			d.AntiExploit.expectCurrencyJump(player, 3)
		end
		bench[slot] = nil
		data.Cash = Economy.clampCurrency((data.Cash or 0) + back)
		refund = back
		balance = data.Cash
		removed = item
	end)
	local item = removed
	if item == nil then
		return nil, refusal
	end
	AssemblyService.refresh(player)
	local def = partDef(item.key)
	local rt = GameState.runtime(player)
	local data = profileData(player)
	Mark.ok("discard", `{item.key} {slot} refund {refund}`)
	if refund > 0 then
		d.Analytics.economy(
			player,
			"Source",
			AnalyticsEvents.Currency.Cash,
			refund,
			balance,
			AnalyticsEvents.Transaction.Gameplay,
			"part_discard",
			nil
		)
	end
	Remotes.Assembly_Event:FireClient(player, {
		kind = "discarded",
		userId = player.UserId,
		plotIndex = if rt then rt.plotIndex else 0,
		slot = slot,
		key = item.key,
		name = if def then def.name else item.key,
		rarity = if def then def.rarity else "Common",
		mutation = item.mutation,
		mounted = if data then FigureRules.mountedCount(benchOf(data)) else 0,
	})
	-- TODO(joel): placeholder copy for the discard toast.
	Remotes.Toast:FireClient(player, {
		text = `Removed {if def then def.name else item.key}. +{Format.abbrev(refund)} {GameConfig.theme.currencyName}`,
		kind = "info",
		seconds = 3,
		sound = "close",
	})
	IncomeService.pushState(player)
	return refund, nil
end

-- The backstop behind the spend guards. If nothing is earning and the player holds less than
-- the floor price of their empty mannequin slots, top them up to exactly that. The guards in
-- SpawnService.buy and discard should make this unreachable by spending; it exists for the ways
-- income can drop to zero that no spend guard sees (the only figure is stolen) and for any
-- path added later. It can never raise cash above one floor figure, so there is nothing to farm.
-- Returns the amount granted (0 almost always).
function AssemblyService.ensureFloor(player: Player): number
	local data = profileData(player)
	if data == nil or not nothingEarning(data) then
		return 0
	end
	local need = floorCost(benchOf(data), nil, nil) - (data.Cash or 0)
	if need <= 0 then
		return 0
	end
	IncomeService.addCash(player, need, "floor_stipend", nil)
	Mark.ok("stipend", `{need}`)
	-- TODO(joel): placeholder copy for the stipend toast.
	Remotes.Toast:FireClient(player, {
		text = `The workshop spotted you {Format.abbrev(need)} {GameConfig.theme.currencyName} to get building again.`,
		kind = "info",
		seconds = 4,
		sound = "notify",
	})
	IncomeService.pushState(player)
	return need
end

-- Lifecycle ----------------------------------------------------------------------------------

local function onLoaded(player: Player)
	local d = requireDeps()
	-- Wait until PlotService has assigned a plot (same pattern as IncomeService.onLoaded).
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
	-- One-time starter kit, so the first figure needs a single purchase. Granted behind a flag
	-- rather than through the profile template (which would refill it on every join).
	local kit = GameConfig.figure.starterKit
	local granted = 0
	local orphans = 0
	d.DataService.update(player, function(raw)
		local data = raw :: GameState.Profile
		-- Every load: drop parts whose character has left the roster since the last session.
		orphans = sanitizeBench(data)
		if data.Flags.starterKit then
			return
		end
		data.Flags.starterKit = true
		local bench = benchOf(data)
		for _, slot in kit.slots do
			local def = FigureCatalog.part(kit.character, slot)
			if def ~= nil and bench[slot] == nil then
				bench[slot] = GameState.newOwnedItem(def.key, Mutations.NONE)
				granted += 1
			end
		end
	end)
	if granted > 0 then
		Mark.ok("starterkit", `{kit.character} parts={granted}`)
	end
	if orphans > 0 then
		d.Log.warn(TAG, "dropped orphaned parts", { userId = player.UserId, count = orphans })
	end
	AssemblyService.refresh(player)
	local data = profileData(player)
	if data ~= nil then
		Mark.ok(
			"assembly",
			`parts={FigureRules.mountedCount(benchOf(data))} index={indexCount(data)} figures={data.Stats.figures or 0}`
		)
	end
	IncomeService.pushState(player)
end

local function onRemoving(player: Player)
	tickMarked[player] = nil
	local rt = GameState.runtime(player)
	local stand = if rt then stands[rt.plotIndex] else nil
	if stand then
		-- PlotService.release destroys the mounted part models; reset the empty-slot ghosts.
		for _, slot in FigureRules.SLOTS do
			stand.ghosts[slot].Transparency = GHOST_SHOWN
		end
		stand.label.Text = ""
	end
end

function AssemblyService.Init(dependencies: Deps)
	deps = dependencies
	for index = 1, GameConfig.game.serverSize do
		local stand = buildStand(index)
		if stand then
			stands[index] = stand
		else
			dependencies.Log.error(TAG, "no plot for mannequin", { plot = index })
		end
	end
	IncomeService.addStateProvider(function(player, state)
		local data = profileData(player)
		if data == nil then
			return
		end
		local bench = benchOf(data)
		local workbench: { [string]: any } = {}
		for _, slot in FigureRules.SLOTS do
			local item = bench[slot]
			if item ~= nil then
				workbench[slot] = { key = item.key, mutation = item.mutation }
			end
		end
		state.workbench = workbench
		state.workbenchCount = FigureRules.mountedCount(bench)
		state.indexCount = indexCount(data)
		state.indexTotal = #GameConfig.items / SLOT_TOTAL
		state.figures = data.Stats.figures or 0
	end)
end

function AssemblyService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	d.DataService.onLoaded(function(player: Player)
		task.spawn(onLoaded, player)
	end)
	Players.PlayerRemoving:Connect(onRemoving)
	-- The slot name is already checked against the three legal values by the remote's schema.
	Remotes.Assembly_Discard:OnServerEvent(function(player: Player, slot: string)
		if not d.DataService.isLoaded(player) then
			return
		end
		local refund, refusal = AssemblyService.discard(player, slot)
		if refund == nil then
			-- TODO(joel): placeholder copy for the two refusals.
			Remotes.Toast:FireClient(player, {
				text = if refusal == "reserve"
					then "Finish a figure first! You need that part more than the refund."
					else "Nothing is mounted there.",
				kind = "warning",
				seconds = 3,
				sound = "error",
			})
		end
	end)
	-- Floor backstop, a few times a minute (see ensureFloor).
	task.spawn(function()
		while true do
			task.wait(STIPEND_CHECK_SECONDS)
			for _, player in Players:GetPlayers() do
				if d.DataService.isLoaded(player) then
					local okFloor, err = pcall(function()
						AssemblyService.ensureFloor(player)
					end)
					if not okFloor then
						d.Log.warn(TAG, "floor check failed", { err = tostring(err) })
					end
				end
			end
		end
	end)
	local built = 0
	for _ in stands do
		built += 1
	end
	d.Log.info(TAG, "started", { mannequins = built })
end

-- Number of mannequin stands built (BuildHealth check).
function AssemblyService.standCount(): number
	local built = 0
	for _ in stands do
		built += 1
	end
	return built
end

return AssemblyService
