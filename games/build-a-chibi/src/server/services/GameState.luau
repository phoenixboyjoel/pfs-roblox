--!strict
-- GameState: the profile template, the per-player runtime record every service shares, and the
-- small helpers (item model builder, slot math) that would otherwise be duplicated. No Roblox
-- service connections here; it is data + helpers so services stay testable in isolation. The
-- model builder draws through FigureArt, which uses ChibiKit's loaded meshes when there are any.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Shared = ReplicatedStorage.PFS.Shared
local Economy = require(Shared.Economy)
local Mutations = require(Shared.Mutations)
local Rarity = require(Shared.Rarity)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local FigureCatalog = require(ReplicatedStorage.Game.Shared.FigureCatalog)
local FigureArt = require(script.Parent.FigureArt)

local GameState = {}

export type Item = GameConfig.Item

-- One owned instance: a belt part on the mannequin, or a finished figure in a slot or the
-- pocket (key `fig:<head>+<body>+<legs>`, see FigureRules). Stored in the profile (plain data).
export type OwnedItem = {
	key: string,
	mutation: string,
	traits: { string },
	-- os.time() when acquired; used for "newest" ordering and theft stats.
	at: number,
	-- Unique id so theft can reference the exact instance.
	uid: string,
}

export type Slots = { [number]: OwnedItem? }

-- Profile shape (DataService adds Meta/Receipts/RedeemedCodes).
export type Profile = {
	Cash: number,
	Rebirths: number,
	Slots: { [string]: OwnedItem }, -- "1".."16" string keys (ProfileStore rejects holes)
	Pocket: { OwnedItem },
	-- Parts mounted on the mannequin, keyed by slot name ("Head" | "Body" | "Legs"). Emptied
	-- when the third part completes a figure, and by a rebirth.
	Workbench: { [string]: OwnedItem },
	-- Perfect figures assembled, keyed by character: the collection index. Credited to the
	-- assembler only; a stolen figure never adds an entry.
	Index: { [string]: number },
	Passes: { [string]: boolean },
	Stats: {
		purchases: number,
		placed: number,
		thefts: number,
		stolenFrom: number,
		rebirths: number,
		playSeconds: number,
		figures: number,
		perfects: number,
	},
	Flags: { [string]: boolean },
	LastSeen: number,
	LastIncome: number, -- live income/sec incl. event multipliers (HUD/analytics only)
	-- Income/sec from Slots × rebirth × passes only (no LiveOps/admin multipliers); offline
	-- accrual is paid from this (review P1-2).
	LastBaseIncome: number,
	-- Theft bookkeeping: victim side.
	TheftLog: { number }, -- os.time() of each time this player was robbed (pruned to 24 h)
	LastStoleAt: number, -- when this player last stole (underdog forfeit window)
	TempMult: number, -- admin multiplier (0 = none)
	-- Daily spin wheel: when the next free spin is due (unix seconds) and banked spins.
	Spin: { freeAt: number, spins: number },
	[string]: any,
}

GameState.PROFILE_TEMPLATE = {
	Cash = GameConfig.economy.startingCash,
	Rebirths = 0,
	Slots = {},
	Pocket = {},
	-- Must stay empty here: ProfileStore reconciles missing keys from this template on every
	-- load, so a starter part listed here would come back each join (AssemblyService grants the
	-- starter kit once, behind Flags.starterKit).
	Workbench = {},
	Index = {},
	Passes = {},
	Stats = {
		purchases = 0,
		placed = 0,
		thefts = 0,
		stolenFrom = 0,
		rebirths = 0,
		playSeconds = 0,
		figures = 0,
		perfects = 0,
	},
	Flags = {},
	LastSeen = 0,
	LastIncome = 0,
	LastBaseIncome = 0,
	TheftLog = {},
	LastStoleAt = 0,
	TempMult = 0,
	Spin = { freeAt = 0, spins = 0 },
}

-- Runtime (non-persisted) record per player.
export type Runtime = {
	plotIndex: number,
	-- Base lock countdown end (server time) and cooldown end; 0 when none.
	lockEndsAt: number,
	cooldownEndsAt: number,
	-- Carry state while stealing.
	carrying: { item: OwnedItem, fromUserId: number, fromPlot: number, model: Model }?,
	joinedAt: number,
	incomePerSec: number,
	firedFunnel: { [string]: boolean },
}

local runtimes: { [Player]: Runtime } = {}
local uidCounter = 0

function GameState.runtime(player: Player): Runtime?
	return runtimes[player]
end

function GameState.ensureRuntime(player: Player): Runtime
	local existing = runtimes[player]
	if existing then
		return existing
	end
	local rt: Runtime = {
		plotIndex = 0,
		lockEndsAt = 0,
		cooldownEndsAt = 0,
		carrying = nil,
		joinedAt = os.time(),
		incomePerSec = 0,
		firedFunnel = {},
	}
	runtimes[player] = rt
	return rt
end

function GameState.clearRuntime(player: Player)
	runtimes[player] = nil
end

function GameState.allRuntimes(): { [Player]: Runtime }
	return runtimes
end

-- Unique id for an owned item instance (server-local counter + time, never a GUID lookup).
function GameState.newUid(): string
	uidCounter += 1
	return `{os.time()}_{uidCounter}`
end

function GameState.newOwnedItem(key: string, mutation: string?): OwnedItem
	return {
		key = key,
		mutation = mutation or Mutations.NONE,
		traits = {},
		at = os.time(),
		uid = GameState.newUid(),
	}
end

-- Definition of a belt part or a finished figure. Figures are not in GameConfig: their
-- definition is derived from the three parts in the key, so income, net worth, nameplates,
-- theft and refunds all work on figures without knowing they are composite.
function GameState.itemDef(key: string): Item?
	return FigureCatalog.itemDef(key)
end

-- Slot count the player currently has (base + per rebirth + pass extras, capped).
function GameState.slotCount(rebirths: number, extraSlots: number?): number
	local plot = GameConfig.plot
	local n = plot.slots + plot.slotsPerRebirth * math.max(0, rebirths) + (extraSlots or 0)
	return math.clamp(n, 1, plot.maxSlots)
end

function GameState.slotKey(slot: number): string
	return tostring(slot)
end

-- First empty slot index for a profile, or nil when full.
function GameState.firstFreeSlot(data: Profile, slotCount: number): number?
	for slot = 1, slotCount do
		if data.Slots[GameState.slotKey(slot)] == nil then
			return slot
		end
	end
	return nil
end

function GameState.usedSlots(data: Profile): number
	local n = 0
	for _ in data.Slots do
		n += 1
	end
	return n
end

-- Income of one owned item under the given multipliers.
function GameState.itemIncome(item: OwnedItem, rebirthMult: number, passMult: number): number
	local def = GameState.itemDef(item.key)
	if def == nil then
		return 0
	end
	local traitMults = {}
	for _, trait in item.traits do
		table.insert(traitMults, Mutations.traitMultiplier(trait))
	end
	return Economy.computeIncome(
		def.income,
		Mutations.multiplier(item.mutation),
		traitMults,
		rebirthMult,
		passMult
	)
end

-- Walk speed ---------------------------------------------------------------------------------
-- One owner for Humanoid.WalkSpeed so the carry slowdown and the Speed Coil never overwrite each
-- other (review P1-10). The un-slowed speed lives in the server-set `BaseWalkSpeed` Humanoid
-- attribute (client attribute writes do not replicate); the effective speed is derived from it
-- and the runtime carry state on every call. It is written on carry start/end and base changes
-- only: a client-side WalkSpeed write does not replicate, so the server's value never differs
-- from what it last wrote and a periodic "re-assert" cannot undo a speed hack. TheftService's
-- server-sampled position checks are the defence (verification 2026-11-01, P3).

function GameState.humanoidOf(player: Player): Humanoid?
	local character = player.Character
	return if character then character:FindFirstChildOfClass("Humanoid") else nil
end

function GameState.baseWalkSpeed(player: Player): number
	local humanoid = GameState.humanoidOf(player)
	local attr = if humanoid then humanoid:GetAttribute("BaseWalkSpeed") else nil
	return if typeof(attr) == "number" and attr > 0 then attr else StarterPlayer.CharacterWalkSpeed
end

function GameState.setBaseWalkSpeed(player: Player, speed: number)
	local humanoid = GameState.humanoidOf(player)
	if humanoid then
		humanoid:SetAttribute("BaseWalkSpeed", speed)
	end
	GameState.applyWalkSpeed(player)
end

-- The speed the server intends right now (carrying = base × carrySpeedMult).
function GameState.effectiveWalkSpeed(player: Player): number
	local base = GameState.baseWalkSpeed(player)
	local rt = runtimes[player]
	if rt ~= nil and rt.carrying ~= nil then
		return base * GameConfig.theft.carrySpeedMult
	end
	return base
end

-- Writes the intended WalkSpeed if it differs (cheap enough for 10 Hz). Returns it.
function GameState.applyWalkSpeed(player: Player): number
	local target = GameState.effectiveWalkSpeed(player)
	local humanoid = GameState.humanoidOf(player)
	if humanoid and humanoid.WalkSpeed ~= target then
		humanoid.WalkSpeed = target
	end
	return target
end

-- Net worth for the underdog shield: cash + value of placed items.
function GameState.netWorth(data: Profile): number
	local total = data.Cash
	for _, item in data.Slots do
		local def = GameState.itemDef(item.key)
		if def then
			total += def.price * Mutations.multiplier(item.mutation)
		end
	end
	return total
end

-- Models ---------------------------------------------------------------------------------------
-- Drawn by FigureArt: kit meshes when ChibiKit is loaded, primitives otherwise. A part is one chibi piece in its character's
-- look; a figure is legs + body + oversized head on a round base, each piece in its own
-- character's look, so a mashup reads at a glance.

local BASE_COLOR = Color3.fromRGB(52, 46, 42)
local TIER_COLOR: { [string]: Color3 } = {
	Perfect = Color3.fromRGB(255, 201, 77),
	Duo = Color3.fromRGB(196, 204, 214),
}

local HEAD_SIZE = FigureArt.HEAD
local BODY_SIZE = FigureArt.BODY
local LEGS_SIZE = FigureArt.LEGS
local BASE_HEIGHT = 0.2
-- Pad attachments sit this far above the pad surface (PlotService and SpawnService).
local ATTACHMENT_HEIGHT = 1.2

local function piece(name: string, size: Vector3, color: Color3, shape: Enum.PartType?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = true
	p.Material = Enum.Material.SmoothPlastic
	p.Shape = shape or Enum.PartType.Block
	p.Size = size
	p.Color = color
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	return p
end

-- Where a nameplate clears the top of `model`, measured up from its primary piece. Hats differ
-- a lot in height (a witch hat against a bare head), so this is measured, not assumed.
local function plateHeight(model: Model, primary: BasePart): number
	local top = primary.Position.Y
	for _, child in model:GetChildren() do
		if child:IsA("BasePart") then
			-- How far the piece's box reaches upward in the world, whatever its rotation (kit
			-- meshes arrive rotated): each local axis contributes by how vertical it is.
			local cf, size = child.CFrame, child.Size
			local reach = (
				math.abs(cf.XVector.Y) * size.X
				+ math.abs(cf.YVector.Y) * size.Y
				+ math.abs(cf.ZVector.Y) * size.Z
			) / 2
			top = math.max(top, child.Position.Y + reach)
		end
	end
	return top - primary.Position.Y + 0.9
end

local function mutationRing(model: Model, around: CFrame, radius: number, mutation: string)
	if mutation == Mutations.NONE then
		return
	end
	local ring = piece(
		"MutationRing",
		Vector3.new(0.2, radius * 2, radius * 2),
		Mutations.color(mutation),
		Enum.PartType.Cylinder
	)
	ring.CastShadow = false
	ring.Material = Enum.Material.Neon
	ring.Transparency = 0.35
	ring.CFrame = around * CFrame.Angles(0, 0, math.rad(90))
	ring.Parent = model
end

-- One belt/mannequin part. The primary piece is centered on the model pivot.
local function buildPartModel(model: Model, def: Item, item: OwnedItem): BasePart
	local primary: BasePart
	local bottom: number
	local look = FigureArt.lookFor(def.character)
	if def.shape == "head" then
		primary = FigureArt.head(model, look, CFrame.identity)
		bottom = HEAD_SIZE * 0.5
	elseif def.shape == "legs" then
		primary = FigureArt.legs(model, look, CFrame.identity)
		bottom = LEGS_SIZE.Y * 0.5
	else
		primary = FigureArt.body(model, look, CFrame.identity)
		bottom = BODY_SIZE.Y * 0.5
	end
	-- The model pivots where it was built (the origin, upright), whatever frame the core piece
	-- itself has: a kit mesh keeps the rotation its importer gave it.
	primary.PivotOffset = primary.CFrame:Inverse()
	model:SetAttribute("NameplateY", plateHeight(model, primary))
	mutationRing(model, CFrame.new(0, -bottom + 0.1, 0), 1.7, item.mutation)
	return primary
end

-- A finished figure standing on its base. The pivot sits ATTACHMENT_HEIGHT above the underside
-- of the base, so pivoting to a pad's ItemAttachment stands the figure on the pad.
local function buildFigureModel(model: Model, def: Item, item: OwnedItem): BasePart?
	local parts = FigureCatalog.parts(item.key)
	if parts == nil then
		return nil
	end
	local legsY = BASE_HEIGHT + LEGS_SIZE.Y * 0.5
	local bodyY = BASE_HEIGHT + LEGS_SIZE.Y + BODY_SIZE.Y * 0.5
	local headY = BASE_HEIGHT + LEGS_SIZE.Y + BODY_SIZE.Y + HEAD_SIZE * 0.5 - 0.15
	local function at(y: number): CFrame
		return CFrame.new(0, y - ATTACHMENT_HEIGHT, 0)
	end
	local tierColor = TIER_COLOR[def.tier or ""] or BASE_COLOR
	local base =
		piece("Base", Vector3.new(BASE_HEIGHT, 3.4, 3.4), tierColor, Enum.PartType.Cylinder)
	base.CFrame = at(BASE_HEIGHT * 0.5) * CFrame.Angles(0, 0, math.rad(90))
	base.Parent = model
	FigureArt.legs(model, FigureArt.lookFor(parts.Legs.character), at(legsY))
	local torso = FigureArt.body(model, FigureArt.lookFor(parts.Body.character), at(bodyY))
	FigureArt.head(model, FigureArt.lookFor(parts.Head.character), at(headY))
	model:SetAttribute("NameplateY", plateHeight(model, torso))
	mutationRing(model, at(BASE_HEIGHT + 0.1), 2, item.mutation)
	-- Model:PivotTo moves the pivot. Put it back at the build origin, upright, whatever frame
	-- the torso piece has (a primitive torso is upright; a kit mesh may not be).
	torso.PivotOffset = torso.CFrame:Inverse()
	model:SetAttribute("Tier", def.tier or "")
	return torso
end

-- The model for any owned item: a part, a finished figure, or (unknown key) a grey block.
function GameState.buildItemModel(item: OwnedItem): Model
	local def = GameState.itemDef(item.key)
	local model = Instance.new("Model")
	model.Name = item.key

	local primary: BasePart? = nil
	if def ~= nil and def.shape == "figure" then
		primary = buildFigureModel(model, def, item)
	elseif def ~= nil then
		primary = buildPartModel(model, def, item)
	end
	if primary == nil then
		local fallback = piece("Unknown", Vector3.new(2, 2, 2), Color3.fromRGB(200, 200, 200))
		fallback.Parent = model
		primary = fallback
	end
	-- Theft and buy prompts raycast against the primary piece.
	local root = primary :: BasePart
	root.CanQuery = true

	model.PrimaryPart = root
	model:SetAttribute("ItemKey", item.key)
	model:SetAttribute("Mutation", item.mutation)
	model:SetAttribute("Uid", item.uid)
	model:SetAttribute("Rarity", if def then def.rarity else "Common")
	model:SetAttribute("RarityRank", if def then Rarity.rank(def.rarity) else 1)
	return model
end

-- Billboard nameplate above an item model: name, rarity color, income/sec.
function GameState.attachNameplate(model: Model, item: OwnedItem, incomeText: string)
	local def = GameState.itemDef(item.key)
	local body = model.PrimaryPart
	if body == nil then
		return
	end
	local existing = body:FindFirstChild("Nameplate")
	if existing then
		existing:Destroy()
	end
	local gui = Instance.new("BillboardGui")
	gui.Name = "Nameplate"
	-- Figure names are three words ("Floating Astronaut Bramble"), so the plate is wide and the
	-- name scales down instead of clipping.
	gui.Size = UDim2.fromOffset(230, 44)
	local plateY = model:GetAttribute("NameplateY")
	gui.StudsOffsetWorldSpace =
		Vector3.new(0, if typeof(plateY) == "number" then plateY else body.Size.Y * 0.5 + 1.6, 0)
	gui.AlwaysOnTop = false
	gui.MaxDistance = 70
	gui.LightInfluence = 0

	local name = Instance.new("TextLabel")
	name.Name = "Name"
	name.BackgroundTransparency = 1
	name.Size = UDim2.new(1, 0, 0, 22)
	name.Text = if item.mutation ~= Mutations.NONE
		then `{item.mutation} {if def then def.name else item.key}`
		else (if def then def.name else item.key)
	name.TextSize = 18
	name.TextScaled = true
	local nameLimit = Instance.new("UITextSizeConstraint")
	nameLimit.MaxTextSize = 18
	nameLimit.MinTextSize = 11
	nameLimit.Parent = name
	name.FontFace = Font.fromEnum(Enum.Font.FredokaOne)
	name.TextColor3 = Rarity.color(if def then def.rarity else "Common")
	name.TextStrokeTransparency = 0.4
	name.TextStrokeColor3 = Color3.fromRGB(10, 10, 16)
	name.Parent = gui

	local income = Instance.new("TextLabel")
	income.Name = "Income"
	income.BackgroundTransparency = 1
	income.Position = UDim2.fromOffset(0, 22)
	income.Size = UDim2.new(1, 0, 0, 18)
	income.Text = incomeText
	income.TextSize = 14
	income.TextScaled = false
	income.FontFace = Font.fromEnum(Enum.Font.GothamBold)
	income.TextColor3 = Color3.fromRGB(255, 244, 222)
	income.TextStrokeTransparency = 0.5
	income.TextStrokeColor3 = Color3.fromRGB(10, 10, 16)
	income.Parent = gui

	gui.Parent = body
end

return GameState
