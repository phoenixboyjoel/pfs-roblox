--!strict
-- SpawnRevealController: Fun Moment Beat 3 ("Rarity Reveal"). On `Spawn_Reveal` a tier-colored
-- Highlight + a short particle burst at the belt pad, a stinger per tier, and a toast for Rare+
-- so players across the map know something good just landed. Photosensitivity rules
-- (ARCHITECTURE §4): MAX_FLASHES_PER_SECOND = 2, never white, never full-screen; reduced motion
-- skips the particles and the pulse but keeps the toast and the sound.

local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Rarity = require(Shared.Rarity)
local Mutations = require(Shared.Mutations)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local ToastController = require(script.Parent.ToastController)

local SpawnRevealController = {}

-- VFX budget (ARCHITECTURE §4 requires this declaration in every VFX module).
local MAX_FLASHES_PER_SECOND = 2
local PARTICLES_SPARSE = 5
local PARTICLES_MEDIUM = 30

local trove = Trove.new()
local flashTimes: { number } = {}

local function flashAllowed(): boolean
	local now = os.clock()
	while #flashTimes > 0 and now - flashTimes[1] > 1 do
		table.remove(flashTimes, 1)
	end
	if #flashTimes >= MAX_FLASHES_PER_SECOND then
		return false
	end
	table.insert(flashTimes, now)
	return true
end

local function findPadModel(beltIndex: number): Model?
	local conveyor = Workspace:FindFirstChild("Conveyor")
	local pad = if conveyor then conveyor:FindFirstChild(`Belt{beltIndex}`) else nil
	if pad == nil then
		return nil
	end
	-- The model may arrive a frame after the event; retry briefly.
	for _ = 1, 10 do
		local model = pad:FindFirstChildOfClass("Model")
		if model then
			return model
		end
		task.wait(0.05)
	end
	return nil
end

local function burst(position: Vector3, color: Color3, count: number)
	if Theme.reducedMotion() then
		return
	end
	local attachment = Instance.new("Attachment")
	attachment.WorldPosition = position
	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	emitter.Color = ColorSequence.new(color)
	emitter.LightEmission = 0.6
	emitter.Size =
		NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.6), NumberSequenceKeypoint.new(1, 0) })
	emitter.Transparency =
		NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.2), NumberSequenceKeypoint.new(1, 1) })
	emitter.Lifetime = NumberRange.new(0.5, 0.9)
	emitter.Speed = NumberRange.new(6, 11)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Rate = 0
	emitter.Enabled = false
	emitter.Parent = attachment
	attachment.Parent = Workspace.Terrain
	emitter:Emit(count)
	task.delay(1.2, function()
		attachment:Destroy()
	end)
end

local function highlight(model: Model, color: Color3, seconds: number)
	local h = Instance.new("Highlight")
	h.FillColor = color
	h.OutlineColor = color
	h.FillTransparency = if Theme.reducedMotion() then 0.7 else 0.4
	h.OutlineTransparency = 0
	h.DepthMode = Enum.HighlightDepthMode.Occluded
	h.Adornee = model
	h.Parent = model
	if not Theme.reducedMotion() then
		Theme.tween(h, TweenInfo.new(seconds, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			FillTransparency = 1,
			OutlineTransparency = 1,
		})
	end
	task.delay(seconds, function()
		h:Destroy()
	end)
end

local function stingerFor(rarity: string): string
	local rank = Rarity.rank(rarity)
	if rank >= Rarity.rank("Legendary") then
		return "reveal_legendary"
	elseif rank >= Rarity.rank("Rare") then
		return "reveal_rare"
	end
	return "reveal_common"
end

local function onReveal(payload: any)
	if typeof(payload) ~= "table" or typeof(payload.beltIndex) ~= "number" then
		return
	end
	local rarity = if typeof(payload.rarity) == "string" then payload.rarity else "Common"
	local mutation = if typeof(payload.mutation) == "string"
		then payload.mutation
		else Mutations.NONE
	local rank = Rarity.rank(rarity)
	local color = Theme.rarityColor(rarity)
	local position: Vector3? = if typeof(payload.position) == "Vector3"
		then payload.position
		else nil
	local isRare = rank >= Rarity.rank("Rare")
	local hasMutation = mutation ~= Mutations.NONE

	Theme.playSound(stingerFor(rarity))
	task.spawn(function()
		local model = findPadModel(payload.beltIndex)
		if model and flashAllowed() then
			highlight(model, color, if isRare then 2.5 else 1.2)
		end
		if position and (isRare or hasMutation) then
			burst(
				position,
				if hasMutation then Theme.mutationColor(mutation) else color,
				if rank >= Rarity.rank("Legendary") then PARTICLES_MEDIUM else PARTICLES_SPARSE
			)
		end
	end)
	if isRare or hasMutation then
		local name = if typeof(payload.name) == "string" then payload.name else "something"
		ToastController.push({
			text = `{if hasMutation then mutation .. " " else ""}{rarity} {name} just landed at the {GameConfig.theme.spawnerName}!`,
			kind = "rarity",
			color = color,
			seconds = 4,
			sound = stingerFor(rarity),
		})
	end
end

function SpawnRevealController.Init()
	-- Nothing to wire; present for the Init/Start lifecycle.
end

function SpawnRevealController.Start()
	trove:Add(ClientNet.event("Spawn_Reveal"):OnClientEvent(onReveal))
end

return SpawnRevealController
