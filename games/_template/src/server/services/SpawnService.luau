--!strict
-- SpawnService: one shared conveyor per server with `beltPositions` pads around the plaza.
-- Every `itemPeriodSeconds` a new item rolls (Rarity.roll over GameConfig.items × luck, then
-- Mutations.rollNatural) into the oldest free pad; the globally synced "Restock" Appointment
-- (every `restockSeconds`, same second on every server) clears the belt and refills it with a
-- guaranteed Rare+ so the appointment is worth showing up for. Purchase = ProximityPrompt on
-- the pad (touch/tap/E/X) or the `Buy` remote with the pad index; both validate server-side.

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
local GameState = require(script.Parent.GameState)
local IncomeService = require(script.Parent.IncomeService)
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
}

local TAG = "Spawn"
local BELT_RADIUS = 14
local PAD_SIZE = Vector3.new(4, 0.6, 4)
local PAD_COLOR = Color3.fromRGB(70, 60, 52)
local PAD_FULL = Color3.fromRGB(255, 138, 61)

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
		attachment.Position = Vector3.new(0, PAD_SIZE.Y / 2 + 1.2, 0)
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

-- Rolls one item. `minRarity` forces the pool to that tier or above (restock guarantee).
function SpawnService.rollItem(luck: number?, minRarity: string?): GameState.OwnedItem
	local pool: { GameConfig.Item } = GameConfig.items
	if minRarity ~= nil then
		local filtered = Rarity.filterMin(GameConfig.items, minRarity)
		if #filtered > 0 then
			pool = filtered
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
	-- Belt full: recycle the oldest so the belt keeps moving.
	for _, slot in belt do
		if oldest == nil or slot.spawnedAt < (oldest :: BeltSlot).spawnedAt then
			oldest = slot
		end
	end
	return oldest
end

function SpawnService.spawnOne(minRarity: string?)
	local slot = freeSlot()
	if slot == nil then
		return
	end
	fillSlot(slot, SpawnService.rollItem(nil, minRarity))
end

function SpawnService.restockNow()
	for _, slot in belt do
		clearSlot(slot)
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
	if slot == nil or slot.item == nil then
		return
	end
	if not d.DataService.isLoaded(player) then
		return
	end
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if root == nil or not root:IsA("BasePart") then
		return
	end
	if (root.Position - slot.pad.Position).Magnitude > GameConfig.theft.pickupDistance + 6 then
		d.AntiExploit.flag(player, "buy:distance", 5)
		return
	end
	local item = slot.item :: GameState.OwnedItem
	local def = GameState.itemDef(item.key)
	if def == nil then
		return
	end
	local price = math.floor(slot.price * (1 - d.GroupPerk.discount(player)))
	if not IncomeService.spend(player, price, AnalyticsEvents.Sku.ItemBuy) then
		Remotes.Toast:FireClient(player, {
			text = `Need {Format.abbrev(price)} {GameConfig.theme.currencyName}`,
			kind = "danger",
			seconds = 2,
			sound = "error",
		})
		return
	end
	-- Item leaves the belt before placement so two buyers cannot race it.
	clearSlot(slot)
	d.DataService.update(player, function(raw)
		(raw :: GameState.Profile).Stats.purchases += 1
	end)
	local placed = IncomeService.placeItem(player, item, 0)
	if placed == nil then
		IncomeService.pocketAdd(player, item)
		Remotes.Toast:FireClient(player, {
			text = `{def.name} is in your pocket. Rebirth for more slots!`,
			kind = "info",
			seconds = 4,
		})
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
	Remotes.Toast:FireClient(player, {
		text = `Bought {if item.mutation ~= Mutations.NONE then item.mutation .. " " else ""}{def.name}!`,
		kind = "rarity",
		color = nil,
		seconds = 2,
		sound = "purchase",
	})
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
	if IncomeService.placeItem(player, item, 0) == nil then
		IncomeService.pocketAdd(player, item)
	end
	IncomeService.pushState(player)
	return true
end

-- Lucky roll product: a personal roll with the pass luck + guaranteed floor.
function SpawnService.luckyRoll(player: Player, minRarity: string): GameState.OwnedItem
	local d = requireDeps()
	local grant = Products.combineGrants(GameConfig.products, d.Monetization.ownedKeys(player))
	local item = SpawnService.rollItem((grant.luckMult or 1) * d.GroupPerk.luck(player), minRarity)
	if IncomeService.placeItem(player, item, 0) == nil then
		IncomeService.pocketAdd(player, item)
	end
	IncomeService.pushState(player)
	return item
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
		local item = IncomeService.pocketTake(player, pocketIndex)
		if item == nil then
			return
		end
		if IncomeService.placeItem(player, item, slot) == nil then
			IncomeService.pocketAdd(player, item)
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
