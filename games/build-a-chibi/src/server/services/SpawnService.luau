--!strict
-- SpawnService: one shared conveyor per server with `beltPositions` pads around the plaza.
-- Every `itemPeriodSeconds` a new item rolls (Rarity.roll over GameConfig.items × luck, then
-- Mutations.rollNatural) into the oldest free pad; the globally synced "Restock" Appointment
-- (every `restockSeconds`, same second on every server) clears the belt and refills it with a
-- guaranteed Rare+ so the appointment is worth showing up for. Purchase = ProximityPrompt on
-- the pad (touch/tap/E/X) or the `Buy` remote with the pad index; both validate server-side.
--
-- build-a-chibi: every belt item is a figure PART. A bought part mounts on the buyer's mannequin
-- (AssemblyService) instead of a plot slot. The belt always carries a FLOOR: one un-mutated part
-- of the cheapest character for each slot type, so anyone holding the price of one floor part
-- can always make progress and `economy.startingCash` always buys a whole figure (a rebirth
-- resets cash to exactly that and wipes every pedestal).

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Rarity = require(Shared.Rarity)
local Mutations = require(Shared.Mutations)
local Appointment = require(Shared.Appointment)
local Format = require(Shared.Format)
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Products = require(Shared.Products)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local FigureRules = require(ReplicatedStorage.Game.Shared.FigureRules)
local FigureCatalog = require(ReplicatedStorage.Game.Shared.FigureCatalog)
local GameState = require(script.Parent.GameState)
local IncomeService = require(script.Parent.IncomeService)
local AssemblyService = require(script.Parent.AssemblyService)
local Mark = require(script.Parent.Mark)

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

type BeltSlot = {
	index: number,
	pad: Part,
	prompt: ProximityPrompt,
	item: GameState.OwnedItem?,
	model: Model?,
	price: number,
	spawnedAt: number,
	-- Set synchronously when a buy starts paying; blocks a second buy of the same item.
	claimedBy: Player?,
}

local TAG = "Spawn"
local BELT_RADIUS = 14
local PAD_SIZE = Vector3.new(4, 0.6, 4)
local PAD_COLOR = Color3.fromRGB(70, 60, 52)
local PAD_FULL = Color3.fromRGB(255, 138, 61)
-- The dispenser: a hub at the plaza centre with one conveyor lane running out to each pad. Parts
-- are placed on their pad by the server; BeltMotionController (client) slides each new part down
-- its lane, so the motion is presentation only and the server keeps owning pad slots.
local HUB_RADIUS = 4.5
local LANE_WIDTH = 3.2
local LANE_COLOR = Color3.fromRGB(44, 44, 50)
local HUB_COLOR = Color3.fromRGB(86, 74, 64)

local deps: Deps? = nil
local belt: { BeltSlot } = {}
local restock: Appointment.Appointment? = nil
local started = false
local rng = Random.new()

local function requireDeps(): Deps
	assert(deps, "SpawnService.Init must run before use")
	return deps :: Deps
end

-- Luck for a given buyer-less roll: server luck × live-ops luck. Per-player luck passes only
-- apply when the player triggers a roll (luckyRoll product), not to the shared belt.
local function serverLuck(): number
	return requireDeps().LiveOps.luck()
end

local function buildBelt()
	local existing = Workspace:FindFirstChild("Conveyor")
	if existing then
		existing:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = "Conveyor"
	local count = GameConfig.spawn.beltPositions
	for index = 1, count do
		local angle = (index - 1) / count * math.pi * 2
		local pos = Vector3.new(math.cos(angle) * BELT_RADIUS, 0.8, math.sin(angle) * BELT_RADIUS)
		local pad = Instance.new("Part")
		pad.Name = `Belt{index}`
		pad.Anchored = true
		pad.Size = PAD_SIZE
		pad.CFrame = CFrame.new(pos)
		pad.Color = PAD_COLOR
		pad.Material = Enum.Material.Slate
		pad.TopSurface = Enum.SurfaceType.Smooth
		pad:SetAttribute("Index", index)
		local attachment = Instance.new("Attachment")
		attachment.Name = "ItemAttachment"
		-- Parts look down local -Z. Turn each one to face outward from the hub, toward whoever
		-- walks up to the pad (pads themselves are unrotated).
		local rest = Vector3.new(0, PAD_SIZE.Y / 2 + 1.2, 0)
		attachment.CFrame =
			CFrame.lookAt(rest, rest + Vector3.new(math.cos(angle), 0, math.sin(angle)))
		attachment.Parent = pad

		local prompt = Instance.new("ProximityPrompt")
		prompt.Name = "BuyPrompt"
		prompt.ActionText = "Buy"
		prompt.ObjectText = ""
		prompt.KeyboardKeyCode = Enum.KeyCode.E
		prompt.GamepadKeyCode = Enum.KeyCode.ButtonX
		prompt.HoldDuration = 0
		prompt.MaxActivationDistance = 9
		prompt.RequiresLineOfSight = false
		prompt.Style = Enum.ProximityPromptStyle.Default
		prompt.Enabled = false
		prompt.Parent = pad

		pad.Parent = folder
		belt[index] = {
			index = index,
			pad = pad,
			prompt = prompt,
			item = nil,
			model = nil,
			price = 0,
			spawnedAt = 0,
		}
	end
	-- Hub and lanes (decor: no collisions, no queries, so they never block a walk or a prompt).
	local hub = Instance.new("Part")
	hub.Name = "Hub"
	hub.Anchored = true
	hub.CanCollide = false
	hub.CanQuery = false
	hub.CanTouch = false
	hub.Shape = Enum.PartType.Cylinder
	hub.Size = Vector3.new(1.6, HUB_RADIUS * 2, HUB_RADIUS * 2)
	hub.CFrame = CFrame.new(0, 0.5 + 0.8, 0) * CFrame.Angles(0, 0, math.rad(90))
	hub.Color = HUB_COLOR
	hub.Material = Enum.Material.Metal
	hub.Parent = folder
	local laneLength = BELT_RADIUS - PAD_SIZE.X / 2 - HUB_RADIUS
	for index = 1, count do
		local angle = (index - 1) / count * math.pi * 2
		local direction = Vector3.new(math.cos(angle), 0, math.sin(angle))
		local mid = direction * (HUB_RADIUS + laneLength / 2)
		local lane = Instance.new("Part")
		lane.Name = `Lane{index}`
		lane.Anchored = true
		lane.CanCollide = false
		lane.CanQuery = false
		lane.CanTouch = false
		lane.Size = Vector3.new(LANE_WIDTH, 0.16, laneLength)
		-- Local -Z runs from the hub out to the pad.
		lane.CFrame = CFrame.lookAt(
			Vector3.new(mid.X, 0.5 + 0.08, mid.Z),
			Vector3.new(mid.X, 0.5 + 0.08, mid.Z) + direction
		)
		lane.Color = LANE_COLOR
		lane.Material = Enum.Material.DiamondPlate
		lane:SetAttribute("Index", index)
		lane.Parent = folder
	end
	-- Centre pillar with the restock sign.
	local pillar = Instance.new("Part")
	pillar.Name = "Pillar"
	pillar.Anchored = true
	pillar.Size = Vector3.new(3, 8, 3)
	pillar.CFrame = CFrame.new(0, 4.5, 0)
	pillar.Color = Color3.fromRGB(60, 50, 44)
	pillar.Material = Enum.Material.Wood
	local gui = Instance.new("BillboardGui")
	gui.Name = "RestockGui"
	gui.Size = UDim2.fromOffset(240, 56)
	gui.StudsOffsetWorldSpace = Vector3.new(0, 6, 0)
	gui.MaxDistance = 160
	gui.LightInfluence = 0
	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(1, 0, 0, 28)
	title.Text = `{GameConfig.theme.spawnerName} restock in`
	title.TextSize = 18
	title.TextScaled = false
	title.FontFace = Font.fromEnum(Enum.Font.GothamBold)
	title.TextColor3 = Color3.fromRGB(255, 244, 222)
	title.TextStrokeTransparency = 0.5
	title.Parent = gui
	local timer = Instance.new("TextLabel")
	timer.Name = "Timer"
	timer.BackgroundTransparency = 1
	timer.Position = UDim2.fromOffset(0, 28)
	timer.Size = UDim2.new(1, 0, 0, 28)
	timer.Text = "--:--"
	timer.TextSize = 24
	timer.TextScaled = false
	timer.FontFace = Font.fromEnum(Enum.Font.FredokaOne)
	timer.TextColor3 = Color3.fromRGB(255, 201, 77)
	timer.TextStrokeTransparency = 0.4
	timer.Parent = gui
	gui.Parent = pillar
	pillar.Parent = folder
	folder.Parent = Workspace
end

local function clearSlot(slot: BeltSlot)
	if slot.model then
		slot.model:Destroy()
	end
	slot.model = nil
	slot.item = nil
	slot.claimedBy = nil
	slot.price = 0
	slot.prompt.Enabled = false
	slot.prompt.ObjectText = ""
	slot.pad.Color = PAD_COLOR
end

local function fillSlot(slot: BeltSlot, item: GameState.OwnedItem)
	clearSlot(slot)
	local def = GameState.itemDef(item.key)
	if def == nil then
		return
	end
	slot.item = item
	slot.price = math.floor(def.price * Mutations.multiplier(item.mutation))
	slot.spawnedAt = os.clock()
	local model = GameState.buildItemModel(item)
	local attachment = slot.pad:FindFirstChild("ItemAttachment") :: Attachment
	model:PivotTo(attachment.WorldCFrame)
	GameState.attachNameplate(
		model,
		item,
		`{Format.abbrev(slot.price)} {GameConfig.theme.currencyName}`
	)
	model.Parent = slot.pad
	slot.model = model
	slot.prompt.ObjectText = `{def.name} • {Format.abbrev(slot.price)}`
	slot.prompt.Enabled = true
	slot.pad.Color = PAD_FULL
	Remotes.Spawn_Reveal:FireAllClients({
		beltIndex = slot.index,
		key = item.key,
		name = def.name,
		rarity = def.rarity,
		mutation = item.mutation,
		position = attachment.WorldPosition,
	})
	if Rarity.rank(def.rarity) >= Rarity.rank("Mythic") then
		for _, player in Players:GetPlayers() do
			requireDeps().Analytics.custom(
				player,
				AnalyticsEvents.Custom.SecretRolled,
				1,
				{ key = item.key }
			)
		end
	end
end

-- Rolls one item. `minRarity` forces the pool to that tier or above (restock guarantee);
-- `partSlot` forces a part of that mannequin slot ("Head" | "Body" | "Legs"). A filter that
-- would leave nothing to roll is ignored.
function SpawnService.rollItem(
	luck: number?,
	minRarity: string?,
	partSlot: string?
): GameState.OwnedItem
	local pool: { GameConfig.Item } = GameConfig.items
	if minRarity ~= nil then
		local filtered = Rarity.filterMin(GameConfig.items, minRarity)
		if #filtered > 0 then
			pool = filtered
		end
	end
	if partSlot ~= nil then
		local bySlot: { GameConfig.Item } = {}
		for _, def in pool do
			if def.slot == partSlot then
				table.insert(bySlot, def)
			end
		end
		if #bySlot > 0 then
			pool = bySlot
		end
	end
	local l = math.max(1, (luck or 1) * serverLuck())
	local def = Rarity.roll(pool, l, rng)
	local mutation = Mutations.roll(rng, l)
	return GameState.newOwnedItem(def.key, mutation)
end

local function freeSlot(): BeltSlot?
	local oldest: BeltSlot? = nil
	for _, slot in belt do
		if slot.item == nil then
			return slot
		end
	end
	-- Belt full: recycle the oldest so the belt keeps moving (never one mid-purchase).
	for _, slot in belt do
		if slot.claimedBy ~= nil then
			continue
		end
		if oldest == nil or slot.spawnedAt < (oldest :: BeltSlot).spawnedAt then
			oldest = slot
		end
	end
	return oldest
end

-- The slot type whose floor part is missing from the belt once `replacing` is overwritten, or
-- nil when all three are there. A floor part is the starter character's part at its base price
-- (no mutation), the cheapest thing that can fill that slot.
local function missingFloorSlot(replacing: BeltSlot): string?
	local floorCharacter = GameConfig.figure.starterKit.character
	local present: { [string]: boolean } = {}
	for _, slot in belt do
		if slot ~= replacing and slot.item ~= nil then
			local def = GameState.itemDef(slot.item.key)
			if
				def ~= nil
				and def.slot ~= nil
				and def.character == floorCharacter
				and slot.price <= def.price
			then
				present[def.slot] = true
			end
		end
	end
	for _, name in FigureRules.SLOTS do
		if not present[name] then
			return name
		end
	end
	return nil
end

-- Fills one pad. A plain spawn first restores any missing floor part; `minRarity` (the restock
-- guarantee) always gets a real roll of any slot type.
function SpawnService.spawnOne(minRarity: string?)
	local slot = freeSlot()
	if slot == nil then
		return
	end
	if minRarity == nil then
		local floorSlot = missingFloorSlot(slot)
		local def = if floorSlot ~= nil
			then FigureCatalog.part(GameConfig.figure.starterKit.character, floorSlot)
			else nil
		if def ~= nil then
			fillSlot(slot, GameState.newOwnedItem(def.key, Mutations.NONE))
			return
		end
	end
	fillSlot(slot, SpawnService.rollItem(nil, minRarity, nil))
end

function SpawnService.restockNow()
	for _, slot in belt do
		if slot.claimedBy == nil then
			clearSlot(slot)
		end
	end
	local count = math.min(#belt, math.max(1, GameConfig.spawn.initialItems))
	SpawnService.spawnOne(GameConfig.spawn.restockMinRarity)
	for _ = 2, count do
		SpawnService.spawnOne(nil)
	end
	for _, player in Players:GetPlayers() do
		requireDeps().Analytics.custom(player, AnalyticsEvents.Custom.RestockSeen, 1, nil)
	end
	Remotes.Toast:FireAllClients({
		text = `NEW STOCK at the {GameConfig.theme.spawnerName}!`,
		kind = "warning",
		seconds = 4,
		sound = "restock",
	})
end

-- Purchase --------------------------------------------------------------------------------

local function buy(player: Player, index: number)
	local d = requireDeps()
	local slot = belt[index]
	if slot == nil or slot.item == nil or slot.claimedBy ~= nil then
		return
	end
	if not d.DataService.isLoaded(player) then
		return
	end
	-- Server-tracked position history, not the client's position at this instant (P1-3).
	if
		not d.AntiExploit.wasNear(player, slot.pad.Position, GameConfig.theft.pickupDistance + 6)
	then
		d.AntiExploit.flag(player, "buy:distance", 5)
		return
	end
	local item = slot.item :: GameState.OwnedItem
	local def = GameState.itemDef(item.key)
	if def == nil then
		return
	end
	-- A part needs its mannequin slot free; checked before any cash moves. (A finished figure
	-- always has somewhere to go: slot, else pocket.)
	local isPart = def.slot ~= nil
	if isPart then
		local canMount, why = AssemblyService.canMount(player, item.key)
		if not canMount then
			Remotes.Toast:FireClient(player, {
				text = why or "Cannot mount that part.",
				kind = "warning",
				seconds = 3,
				sound = "error",
			})
			return
		end
		-- The part that completes a figure needs somewhere to put the figure.
		if AssemblyService.wouldComplete(player, item.key) and IncomeService.isFull(player) then
			Remotes.Toast:FireClient(player, {
				text = "No room for another figure! Place one or rebirth first.",
				kind = "warning",
				seconds = 3,
				sound = "error",
			})
			return
		end
	elseif IncomeService.isFull(player) then
		Remotes.Toast:FireClient(player, {
			text = "Base and pocket are full! Place or rebirth first.",
			kind = "warning",
			seconds = 3,
			sound = "error",
		})
		return
	end
	local price = math.floor(slot.price * (1 - d.GroupPerk.discount(player)))
	-- No-soft-lock guard. A player with nothing earning (fresh, or just rebirthed: cash reset,
	-- pedestals wiped) and nothing in the pocket must keep enough to finish this figure at floor
	-- prices, or one pricey part leaves them with no income, no way to earn and a mannequin they
	-- cannot clear. Once anything earns, they may spend freely.
	if
		isPart
		and IncomeService.baseIncome(player) <= 0
		and IncomeService.pocketCount(player) == 0
	then
		local reserve = AssemblyService.costToFinishAfter(player, item.key)
		if IncomeService.cash(player) - price < reserve then
			Remotes.Toast:FireClient(player, {
				text = `Finish a figure first! Keep {Format.abbrev(reserve)} {GameConfig.theme.currencyName} for the parts you still need.`,
				kind = "warning",
				seconds = 4,
				sound = "error",
			})
			return
		end
	end
	-- Claim synchronously BEFORE the yield in spend so a second Buy for this pad (same client,
	-- same frame, or another player) sees it taken (review P1-12). Restored on failure.
	slot.claimedBy = player
	slot.prompt.Enabled = false
	local paid = IncomeService.spend(player, price, AnalyticsEvents.Sku.ItemBuy)
	if not paid then
		if slot.claimedBy == player and slot.item == item then
			slot.claimedBy = nil
			slot.prompt.Enabled = true
		end
		Remotes.Toast:FireClient(player, {
			text = `Need {Format.abbrev(price)} {GameConfig.theme.currencyName}`,
			kind = "danger",
			seconds = 2,
			sound = "error",
		})
		return
	end
	if slot.item == item then
		clearSlot(slot)
	end
	d.DataService.update(player, function(raw)
		(raw :: GameState.Profile).Stats.purchases += 1
	end)
	if isPart then
		local result = AssemblyService.addPart(player, item)
		if result == nil or result.status == "rejected" then
			-- Two parts for the same mannequin slot were bought in the same instant: both passed
			-- the pre-check, one mounted. This one is already off the belt, so pay it back in full.
			IncomeService.addCash(player, price, AnalyticsEvents.Sku.ItemBuy, nil)
			Remotes.Toast:FireClient(player, {
				text = "That slot was just filled. Refunded!",
				kind = "warning",
				seconds = 3,
				sound = "error",
			})
			IncomeService.pushState(player)
			return
		end
	else
		IncomeService.giveItem(player, item, 0)
	end
	local rt = GameState.runtime(player)
	if rt and not rt.firedFunnel.purchase then
		rt.firedFunnel.purchase = true
		d.Analytics.funnel(player, AnalyticsEvents.FunnelStep.FirstPurchase, "FirstPurchase")
		Mark.ok("purchase", `{item.key} {Format.abbrev(IncomeService.cash(player))}`)
	end
	d.Log.info(
		TAG,
		"bought",
		{ userId = player.UserId, key = item.key, mutation = item.mutation, price = price }
	)
	-- Put a bought floor part back at once rather than on the next 20 s tick, so the belt's
	-- floor is never missing a slot for longer than this call.
	if missingFloorSlot(slot) ~= nil then
		SpawnService.spawnOne(nil)
	end
	-- Parts get their own "mounted n/3" or "Built ..." toast from AssemblyService.
	if not isPart then
		Remotes.Toast:FireClient(player, {
			text = `Bought {if item.mutation ~= Mutations.NONE then item.mutation .. " " else ""}{def.name}!`,
			kind = "rarity",
			color = nil,
			seconds = 2,
			sound = "purchase",
		})
	end
	IncomeService.pushState(player)
end

-- Admin / product hook: give an item directly (bypasses the belt and the wallet).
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
	if def.slot ~= nil then
		-- A part goes to the mannequin (false when that slot is already filled).
		local result = AssemblyService.addPart(player, item)
		return result ~= nil and result.status ~= "rejected"
	end
	return IncomeService.giveItem(player, item, 0) ~= nil
end

-- In-update variant of `give` for code rewards (see IncomeService.placeInData).
function SpawnService.giveInData(
	data: GameState.Profile,
	player: Player,
	key: string,
	mutation: string?
): (GameState.OwnedItem?, IncomeService.Placement?, number)
	local def = GameState.itemDef(key)
	if def == nil then
		return nil, nil, 0
	end
	local mut = mutation or Mutations.NONE
	if not Mutations.isKnown(mut) then
		mut = Mutations.NONE
	end
	local item = GameState.newOwnedItem(key, mut)
	if def.slot ~= nil then
		-- A part reward mounts on the mannequin. If it completes a figure, the figure is what
		-- the caller reports and renders; otherwise only the mannequin needs a redraw, deferred
		-- until this update has returned.
		local result = AssemblyService.addPartInData(data, player, item)
		if result.status == "rejected" then
			return nil, nil, 0
		end
		task.defer(AssemblyService.refresh, player)
		if result.status == "completed" then
			return result.figure, result.placement, result.value
		end
		return item, nil, 0
	end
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
	local luck = (grant.luckMult or 1) * d.GroupPerk.luck(player)
	-- A paid roll grants a whole figure, never a loose part: one roll per mannequin slot.
	local head = SpawnService.rollItem(luck, minRarity, "Head")
	local body = SpawnService.rollItem(luck, minRarity, "Body")
	local legs = SpawnService.rollItem(luck, minRarity, "Legs")
	local item = AssemblyService.makeFigure(head, body, legs) or head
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
	buildBelt()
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
	for _, slot in belt do
		slot.prompt.Triggered:Connect(function(player: Player)
			buy(player, slot.index)
		end)
	end
	Remotes.Buy:OnServerEvent(function(player: Player, index: number)
		buy(player, index)
	end)
	Remotes.Place:OnServerEvent(function(player: Player, pocketIndex: number, slot: number)
		-- Pocket -> slot in ONE update: a full base leaves the item in the pocket untouched.
		if IncomeService.placeFromPocket(player, pocketIndex, slot) == nil then
			Remotes.Toast:FireClient(
				player,
				{ text = "No free slot! Rebirth for more.", kind = "warning", seconds = 2 }
			)
		end
		IncomeService.pushState(player)
	end)

	local r = restock :: Appointment.Appointment
	r:onTick(function()
		SpawnService.restockNow()
	end)
	SpawnService.restockNow()

	task.spawn(function()
		while true do
			task.wait(GameConfig.spawn.itemPeriodSeconds)
			local okSpawn, err = pcall(function()
				SpawnService.spawnOne(nil)
			end)
			if not okSpawn then
				d.Log.error(TAG, "spawn failed", { err = tostring(err) })
			end
		end
	end)
	-- Restock sign timer (1 Hz; server-authored so every client sees the same digits).
	task.spawn(function()
		local conveyor = Workspace:FindFirstChild("Conveyor")
		local pillar = if conveyor then conveyor:FindFirstChild("Pillar") else nil
		local gui = if pillar then pillar:FindFirstChild("RestockGui") else nil
		local timer = if gui then gui:FindFirstChild("Timer") else nil
		while timer and timer:IsA("TextLabel") and timer.Parent ~= nil do
			timer.Text = Format.clock(r:remaining())
			task.wait(1)
		end
	end)
	d.Log.info(TAG, "started", { belt = #belt, period = GameConfig.spawn.itemPeriodSeconds })
end

return SpawnService
