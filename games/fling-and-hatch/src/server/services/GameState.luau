--!strict
-- GameState: the profile template, the per-player runtime record every service shares, and the
-- small helpers (item model builder, slot math) that would otherwise be duplicated. No Roblox
-- service connections here; it is data + pure helpers so services stay testable in isolation.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Shared = ReplicatedStorage.PFS.Shared
local Economy = require(Shared.Economy)
local Mutations = require(Shared.Mutations)
local Rarity = require(Shared.Rarity)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)

local GameState = {}

export type Item = GameConfig.Item

-- One placed/pocketed creature instance. Stored in the profile (plain data only).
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
	Passes: { [string]: boolean },
	Stats: {
		purchases: number,
		placed: number,
		thefts: number,
		stolenFrom: number,
		rebirths: number,
		playSeconds: number,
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
	[string]: any,
}

GameState.PROFILE_TEMPLATE = {
	Cash = GameConfig.economy.startingCash,
	Rebirths = 0,
	Slots = {},
	Pocket = {},
	Passes = {},
	Stats = { purchases = 0, placed = 0, thefts = 0, stolenFrom = 0, rebirths = 0, playSeconds = 0 },
	Flags = {},
	LastSeen = 0,
	LastIncome = 0,
	LastBaseIncome = 0,
	TheftLog = {},
	LastStoleAt = 0,
	TempMult = 0,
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
	-- True from an egg's sale until its hatch is placed (one egg in flight; no rebirth).
	eggInFlight: boolean,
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
		eggInFlight = false,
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

function GameState.itemDef(key: string): Item?
	return GameConfig.itemByKey[key]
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

-- Procedural placeholder creature: a colored primitive on a small base, Highlight-ready. Real
-- prototypes swap this for a ledger'd mesh in SpawnService/PlotService only.
function GameState.buildItemModel(item: OwnedItem): Model
	local def = GameState.itemDef(item.key)
	local rgb = if def then def.rgb else { 200, 200, 200 }
	local shape = if def then def.shape else "ball"
	local color = Color3.fromRGB(rgb[1], rgb[2], rgb[3])
	local mutationColor = Mutations.color(item.mutation)

	local model = Instance.new("Model")
	model.Name = item.key

	local body = Instance.new("Part")
	body.Name = "Body"
	body.Anchored = true
	body.CanCollide = false
	body.CanQuery = true
	body.CanTouch = false
	body.CastShadow = true
	body.Material = Enum.Material.SmoothPlastic
	body.Color = color
	if shape == "ball" then
		body.Shape = Enum.PartType.Ball
		body.Size = Vector3.new(2.4, 2.4, 2.4)
	elseif shape == "cone" then
		body.Shape = Enum.PartType.Cylinder
		body.Size = Vector3.new(2.6, 2, 2)
		body.CFrame = CFrame.Angles(0, 0, math.rad(90))
	elseif shape == "tall" then
		body.Shape = Enum.PartType.Block
		body.Size = Vector3.new(1.8, 3.2, 1.8)
	else
		body.Shape = Enum.PartType.Block
		body.Size = Vector3.new(2.4, 2, 2.4)
	end
	body.Parent = model

	-- Two "eyes" so the silhouette reads as a creature from a distance.
	for i, offset in { -0.45, 0.45 } do
		local eye = Instance.new("Part")
		eye.Name = `Eye{i}`
		eye.Shape = Enum.PartType.Ball
		eye.Size = Vector3.new(0.5, 0.5, 0.5)
		eye.Anchored = true
		eye.CanCollide = false
		eye.CanQuery = false
		eye.CanTouch = false
		eye.Material = Enum.Material.SmoothPlastic
		eye.Color = Color3.fromRGB(20, 20, 24)
		eye.CFrame = body.CFrame * CFrame.new(offset, body.Size.Y * 0.2, -body.Size.Z * 0.5 + 0.1)
		eye.Parent = model
	end

	if item.mutation ~= Mutations.NONE then
		local ring = Instance.new("Part")
		ring.Name = "MutationRing"
		ring.Shape = Enum.PartType.Cylinder
		ring.Size = Vector3.new(0.2, 3.4, 3.4)
		ring.Anchored = true
		ring.CanCollide = false
		ring.CanQuery = false
		ring.CanTouch = false
		ring.Material = Enum.Material.Neon
		ring.Color = mutationColor
		ring.Transparency = 0.35
		ring.CFrame = body.CFrame
			* CFrame.new(0, -body.Size.Y * 0.5 + 0.1, 0)
			* CFrame.Angles(0, 0, math.rad(90))
		ring.Parent = model
	end

	model.PrimaryPart = body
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
	gui.Size = UDim2.fromOffset(160, 44)
	gui.StudsOffsetWorldSpace = Vector3.new(0, body.Size.Y * 0.5 + 1.6, 0)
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
	name.TextScaled = false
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
