--!strict
-- FlingController: the client half of the fling. It draws; it decides nothing.
--   * Aim: near the Launch Pad a strip on the ground shows the line the egg would take, as
--     wide as the mote sweep. It follows where the camera looks across the valley.
--   * Fling: an egg's prompt sends ONE intent, `Fling(eggIndex, aim)`. The server clamps the
--     aim and computes everything else.
--   * Flight: on `Fling_Result` an egg arcs from the pad to the landing point; swept motes pop
--     and the luck counter ticks. The flinger's camera follows their own egg.
--   * Reveal (Fun Moment Beat 3): tier-coloured burst, a stinger, and the "1 in N" the server
--     rolled with. Where the critter went is the server's toast.
-- Photosensitivity (ARCHITECTURE §4): MAX_FLASHES_PER_SECOND = 2, never white, never
-- full-screen; reduced motion skips particles and the camera follow.

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Rarity = require(Shared.Rarity)
local Mutations = require(Shared.Mutations)
local Format = require(Shared.Format)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local ToastController = require(script.Parent.ToastController)

local FlingController = {}

-- VFX budget (ARCHITECTURE §4 requires this declaration in every VFX module).
local MAX_FLASHES_PER_SECOND = 2
local PARTICLES_SPARSE = 5
local PARTICLES_MEDIUM = 30

local CFG = GameConfig.fling
local PROMPT_NAME = "FlingPrompt"
-- Looking this far off the valley's axis is full left / full right aim.
local AIM_FULL_ANGLE = math.rad(22)
-- The aim strip shows while the player stands this close to the pad.
local AIM_SHOW_DISTANCE = CFG.padDistance + 10
local ARC_HEIGHT_PER_STUD = 0.16
local CAMERA_LINGER_SECONDS = 1.2

local trove = Trove.new()
local flashTimes: { number } = {}
local aimStrip: Part? = nil
local followToken = 0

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

-- Aim -------------------------------------------------------------------------------------------

-- The valley's frame as the server published it, or nil before it replicates.
local function laneFrame(): (Vector3?, Vector3?)
	local valley = Workspace:FindFirstChild("Valley")
	if valley == nil then
		return nil, nil
	end
	local origin = valley:GetAttribute("PadOrigin")
	local direction = valley:GetAttribute("LaneDirection")
	if typeof(origin) ~= "Vector3" or typeof(direction) ~= "Vector3" then
		return nil, nil
	end
	return origin, direction
end

-- -1 (full left) .. 1 (full right) from the camera's heading across the valley. 0 when the
-- camera faces away from it or the valley has not replicated yet.
local function currentAim(): number
	local _, direction = laneFrame()
	local camera = Workspace.CurrentCamera
	if direction == nil or camera == nil then
		return 0
	end
	local look = camera.CFrame.LookVector
	local flat = Vector3.new(look.X, 0, look.Z)
	if flat.Magnitude < 1e-3 then
		return 0
	end
	flat = flat.Unit
	if flat:Dot(direction) <= 0 then
		return 0
	end
	local right = Vector3.new(-direction.Z, 0, direction.X)
	return math.clamp(flat:Dot(right) / math.sin(AIM_FULL_ANGLE), -1, 1)
end

local function buildAimStrip()
	local strip = Instance.new("Part")
	strip.Name = "FlingAim"
	strip.Anchored = true
	strip.CanCollide = false
	strip.CanQuery = false
	strip.CanTouch = false
	strip.CastShadow = false
	strip.Material = Enum.Material.SmoothPlastic
	strip.Color = Theme.palette.warning
	strip.Transparency = 1
	strip.Size = Vector3.new(CFG.sweepRadius * 2, 0.1, CFG.range)
	strip.Parent = Workspace.Terrain
	aimStrip = strip
	trove:Add(strip)
end

local function updateAim()
	local strip = aimStrip
	if strip == nil then
		return
	end
	local origin, direction = laneFrame()
	local character = Players.LocalPlayer.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if
		origin == nil
		or direction == nil
		or root == nil
		or not root:IsA("BasePart")
		or (root.Position - origin).Magnitude > AIM_SHOW_DISTANCE
	then
		strip.Transparency = 1
		return
	end
	local right = Vector3.new(-direction.Z, 0, direction.X)
	local landing = origin + direction * CFG.range + right * (currentAim() * CFG.halfWidth)
	local from = Vector3.new(origin.X, origin.Y + 0.12, origin.Z)
	local to = Vector3.new(landing.X, origin.Y + 0.12, landing.Z)
	strip.Size = Vector3.new(CFG.sweepRadius * 2, 0.1, (to - from).Magnitude)
	strip.CFrame = CFrame.lookAt((from + to) / 2, to)
	strip.Transparency = 0.72
end

local function onPromptTriggered(prompt: ProximityPrompt)
	if prompt.Name ~= PROMPT_NAME then
		return
	end
	local eggIndex = prompt:GetAttribute("EggIndex")
	if typeof(eggIndex) ~= "number" then
		return
	end
	ClientNet.event("Fling"):FireServer(eggIndex, currentAim())
end

-- Flight and reveal -----------------------------------------------------------------------------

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

local function stingerFor(rarity: string): string
	local rank = Rarity.rank(rarity)
	if rank >= Rarity.rank("Legendary") then
		return "reveal_legendary"
	elseif rank >= Rarity.rank("Rare") then
		return "reveal_rare"
	end
	return "reveal_common"
end

local function floatingLabel(position: Vector3, text: string, color: Color3, seconds: number)
	local anchor = Instance.new("Part")
	anchor.Name = "FlingLabel"
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.Transparency = 1
	anchor.Size = Vector3.new(0.2, 0.2, 0.2)
	anchor.CFrame = CFrame.new(position)
	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.fromOffset(240, 40)
	gui.StudsOffsetWorldSpace = Vector3.new(0, 5, 0)
	gui.AlwaysOnTop = true
	gui.LightInfluence = 0
	gui.MaxDistance = 400
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Text = text
	label.TextSize = 26
	label.TextScaled = false
	label.FontFace = Theme.fonts.display
	label.TextColor3 = color
	label.TextStrokeTransparency = 0.3
	label.TextStrokeColor3 = Theme.palette.backdrop
	label.Parent = gui
	gui.Parent = anchor
	anchor.Parent = Workspace.Terrain
	task.delay(seconds, function()
		anchor:Destroy()
	end)
end

local function reveal(payload: any, isMine: boolean)
	local rarity = if typeof(payload.rarity) == "string" then payload.rarity else "Common"
	local mutation = if typeof(payload.mutation) == "string"
		then payload.mutation
		else Mutations.NONE
	local name = if typeof(payload.name) == "string" then payload.name else "something"
	local oneIn = if typeof(payload.oneIn) == "string" then payload.oneIn else ""
	local position = payload.to :: Vector3
	local rank = Rarity.rank(rarity)
	local color = Theme.rarityColor(rarity)
	local isRare = rank >= Rarity.rank("Rare")
	local hasMutation = mutation ~= Mutations.NONE
	local label = `{if hasMutation then mutation .. " " else ""}{name}`

	if isMine or isRare then
		Theme.playSound(stingerFor(rarity))
	end
	if (isMine or isRare or hasMutation) and flashAllowed() then
		burst(
			position,
			if hasMutation then Theme.mutationColor(mutation) else color,
			if rank >= Rarity.rank("Legendary") then PARTICLES_MEDIUM else PARTICLES_SPARSE
		)
	end
	if isMine then
		floatingLabel(position, `{rarity} {label} • {oneIn}`, color, 3.5)
	elseif isRare or hasMutation then
		ToastController.push({
			text = `Someone hatched a {rarity} {label}! {oneIn}`,
			kind = "rarity",
			color = color,
			seconds = 4,
		})
	end
end

local function followEgg(egg: BasePart, seconds: number)
	local camera = Workspace.CurrentCamera
	if camera == nil or Theme.reducedMotion() then
		return
	end
	followToken += 1
	local token = followToken
	camera.CameraSubject = egg
	task.delay(seconds + CAMERA_LINGER_SECONDS, function()
		if token ~= followToken then
			return
		end
		-- Hand the camera back. With no humanoid right now (mid-respawn) the default camera
		-- scripts take the new character on spawn.
		local current = Workspace.CurrentCamera
		local character = Players.LocalPlayer.Character
		local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
		if current and humanoid then
			current.CameraSubject = humanoid
		end
	end)
end

local function onFlingResult(payload: any)
	if
		typeof(payload) ~= "table"
		or typeof(payload.from) ~= "Vector3"
		or typeof(payload.to) ~= "Vector3"
		or typeof(payload.seconds) ~= "number"
	then
		return
	end
	local from: Vector3 = payload.from
	local to: Vector3 = payload.to
	local seconds = math.clamp(payload.seconds, 0.2, 10)
	local isMine = payload.ownerUserId == Players.LocalPlayer.UserId
	local sweptList: { Vector3 } = {}
	if typeof(payload.motes) == "table" then
		for _, position in payload.motes do
			if typeof(position) == "Vector3" then
				table.insert(sweptList, position)
			end
		end
	end
	local flat = Vector3.new(to.X - from.X, 0, to.Z - from.Z)
	local span = math.max(flat.Magnitude, 1)
	-- Pop motes in the order the egg reaches them.
	table.sort(sweptList, function(a: Vector3, b: Vector3): boolean
		local da = Vector3.new(a.X - from.X, 0, a.Z - from.Z).Magnitude
		local db = Vector3.new(b.X - from.X, 0, b.Z - from.Z).Magnitude
		return da < db
	end)
	local luck = if typeof(payload.luck) == "number" then payload.luck else 1

	local eggColor = Theme.palette.text
	for _, egg in GameConfig.eggs do
		if egg.key == payload.eggKey then
			eggColor = Color3.fromRGB(egg.rgb[1], egg.rgb[2], egg.rgb[3])
		end
	end
	if payload.golden == true then
		eggColor = Theme.palette.currency
	end

	local egg = Instance.new("Part")
	egg.Name = "FlungEgg"
	egg.Shape = Enum.PartType.Ball
	egg.Size = Vector3.new(2.2, 2.8, 2.2)
	egg.Anchored = true
	egg.CanCollide = false
	egg.CanQuery = false
	egg.CanTouch = false
	egg.Material = Enum.Material.SmoothPlastic
	egg.Color = eggColor
	egg.CFrame = CFrame.new(from)

	local counter = Instance.new("BillboardGui")
	counter.Size = UDim2.fromOffset(140, 30)
	counter.StudsOffsetWorldSpace = Vector3.new(0, 3, 0)
	counter.AlwaysOnTop = true
	counter.LightInfluence = 0
	local counterLabel = Instance.new("TextLabel")
	counterLabel.BackgroundTransparency = 1
	counterLabel.Size = UDim2.fromScale(1, 1)
	counterLabel.Text = `Luck {Format.multiplier(1)}`
	counterLabel.TextSize = 20
	counterLabel.TextScaled = false
	counterLabel.FontFace = Theme.fonts.display
	counterLabel.TextColor3 = Theme.palette.currency
	counterLabel.TextStrokeTransparency = 0.3
	counterLabel.TextStrokeColor3 = Theme.palette.backdrop
	counterLabel.Parent = counter
	counter.Enabled = isMine
	counter.Parent = egg
	egg.Parent = Workspace.Terrain

	if isMine then
		followEgg(egg, seconds)
	end

	local apex = span * ARC_HEIGHT_PER_STUD
	local popped = 0
	local startedAt = os.clock()
	local connection: RBXScriptConnection? = nil
	connection = RunService.Heartbeat:Connect(function()
		local t = math.clamp((os.clock() - startedAt) / seconds, 0, 1)
		local position = from:Lerp(to, t) + Vector3.new(0, apex * 4 * t * (1 - t), 0)
		egg.CFrame = CFrame.new(position) * CFrame.Angles(t * 14, 0, t * 9)
		while popped < #sweptList do
			local mote = sweptList[popped + 1]
			local along = Vector3.new(mote.X - from.X, 0, mote.Z - from.Z).Magnitude / span
			if t < along then
				break
			end
			popped += 1
			burst(mote, Theme.palette.currency, PARTICLES_SPARSE)
			if isMine then
				Theme.playSound("coin")
				local shown = 1 + (luck - 1) * (popped / #sweptList)
				counterLabel.Text = `Luck {Format.multiplier(shown)}`
			end
		end
		if t >= 1 then
			if connection then
				connection:Disconnect()
			end
			counterLabel.Text = `Luck {Format.multiplier(luck)}`
			reveal(payload, isMine)
			task.delay(if isMine then CAMERA_LINGER_SECONDS else 0.2, function()
				egg:Destroy()
			end)
		end
	end)
end

function FlingController.Init()
	buildAimStrip()
end

function FlingController.Start()
	trove:Add(ClientNet.event("Fling_Result"):OnClientEvent(onFlingResult))
	trove:Connect(ProximityPromptService.PromptTriggered, function(prompt: ProximityPrompt)
		onPromptTriggered(prompt)
	end)
	trove:Connect(RunService.RenderStepped, updateAim)
end

return FlingController
