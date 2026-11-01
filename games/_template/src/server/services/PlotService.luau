--!strict
-- PlotService: builds the map procedurally at boot (baseplate, N plots in a ring around a
-- central conveyor zone) and assigns one plot per player for the session. Pure code so the
-- template has zero binary assets; a real prototype replaces the primitives with ledger'd
-- meshes in exactly two functions (buildPlot, buildBaseplate).
--
-- Plot layout (workspace.Plots.Plot<i>):
--   Floor (raised platform)   Door (lock barrier part, CanCollide toggled by LockService)
--   Slots/Slot<n> (pads with an Attachment + ProximityPrompt owned by TheftService)
--   Sign (BillboardGui owner name + lock state)   Spawn (CFrame for the owner's respawn)

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local GameState = require(script.Parent.GameState)
local Mark = require(script.Parent.Mark)

local PlotService = {}

export type Deps = {
	Log: typeof(require(ReplicatedStorage.PFS.Shared.Log)),
	DataService: typeof(require(game:GetService("ServerScriptService").PFS.Server.DataService)),
	Analytics: typeof(require(game:GetService("ServerScriptService").PFS.Server.Analytics)),
	AntiExploit: typeof(require(game:GetService("ServerScriptService").PFS.Server.AntiExploit)),
}

local TAG = "Plot"
local PLOT_RADIUS = 78 -- distance from world origin to each plot center
local PLOT_SIZE = Vector3.new(44, 1, 44)
local SLOT_PAD = Vector3.new(5, 0.4, 5)
local BASEPLATE = Vector3.new(320, 2, 320)
local DOOR_SIZE = Vector3.new(14, 9, 1.2)
local WARM_FLOOR = Color3.fromRGB(96, 78, 60)
local WARM_GRASS = Color3.fromRGB(110, 140, 72)
local PAD_COLOR = Color3.fromRGB(70, 60, 52)
local PAD_FREE = Color3.fromRGB(76, 92, 70)
local DOOR_OPEN = Color3.fromRGB(255, 138, 61)
local DOOR_LOCKED = Color3.fromRGB(92, 203, 107)

local deps: Deps? = nil
local bootClock = os.clock()
local plots: { [number]: Model } = {}
local owners: { [number]: Player? } = {} -- plotIndex -> owner
local started = false

local function requireDeps(): Deps
	assert(deps, "PlotService.Init must run before use")
	return deps :: Deps
end

local function part(
	name: string,
	size: Vector3,
	cframe: CFrame,
	color: Color3,
	material: Enum.Material?
): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	return p
end

local function buildBaseplate(parent: Instance)
	local base = part("Baseplate", BASEPLATE, CFrame.new(0, -1, 0), WARM_GRASS, Enum.Material.Grass)
	base.Parent = parent
	-- Central conveyor plaza so the belt reads as the hub.
	local plaza = part(
		"Plaza",
		Vector3.new(60, 0.5, 60),
		CFrame.new(0, 0.25, 0),
		WARM_FLOOR,
		Enum.Material.WoodPlanks
	)
	plaza.Parent = parent
	-- Four low lamp posts for warmth (PointLights, not Neon walls).
	for i = 1, 4 do
		local angle = (i - 1) * math.pi / 2 + math.pi / 4
		local pos = Vector3.new(math.cos(angle) * 26, 0, math.sin(angle) * 26)
		local post = part(
			`Lamp{i}`,
			Vector3.new(0.8, 7, 0.8),
			CFrame.new(pos + Vector3.new(0, 3.5, 0)),
			Color3.fromRGB(60, 50, 44)
		)
		local light = Instance.new("PointLight")
		light.Brightness = 1.2
		light.Range = 22
		light.Color = Color3.fromRGB(255, 205, 150)
		light.Parent = post
		post.Parent = parent
	end
end

-- Slot pad world positions inside a plot: rows of 4 across the back half.
local function slotCFrame(plotCFrame: CFrame, slot: number): CFrame
	local cols = 4
	local col = (slot - 1) % cols
	local row = (slot - 1) // cols
	local x = (col - (cols - 1) / 2) * 9
	local z = -14 + row * 9
	return plotCFrame * CFrame.new(x, PLOT_SIZE.Y / 2 + SLOT_PAD.Y / 2, z)
end

local function buildPlot(index: number, parent: Instance): Model
	local angle = (index - 1) / GameConfig.game.serverSize * math.pi * 2
	local center = Vector3.new(math.cos(angle) * PLOT_RADIUS, 1.5, math.sin(angle) * PLOT_RADIUS)
	-- Face the plaza: the plot is built with local +Z as its front (fences, door, spawn, sign;
	-- slots fill from the back). CFrame.lookAt points -Z at its target, so look AWAY from the
	-- origin to put +Z, and the door, on the side nearest the plaza.
	local outward = Vector3.new(center.X, 0, center.Z)
	local plotCFrame = CFrame.lookAt(center, center + outward)

	local model = Instance.new("Model")
	model.Name = `Plot{index}`
	model:SetAttribute("Index", index)
	model:SetAttribute("OwnerUserId", 0)
	model:SetAttribute("Locked", false)

	local floor = part("Floor", PLOT_SIZE, plotCFrame, WARM_FLOOR, Enum.Material.WoodPlanks)
	floor.Parent = model

	-- Low walls on three sides; the front (towards the plaza) is the door.
	local wallH = 3
	local half = PLOT_SIZE.X / 2
	for _, side in
		{
			{ Vector3.new(-half, wallH / 2, 0), Vector3.new(1, wallH, PLOT_SIZE.Z) },
			{ Vector3.new(half, wallH / 2, 0), Vector3.new(1, wallH, PLOT_SIZE.Z) },
			{ Vector3.new(0, wallH / 2, -half), Vector3.new(PLOT_SIZE.X, wallH, 1) },
		}
	do
		local wall = part(
			"Wall",
			side[2],
			plotCFrame * CFrame.new(side[1] + Vector3.new(0, PLOT_SIZE.Y / 2, 0)),
			Color3.fromRGB(74, 60, 50),
			Enum.Material.Wood
		)
		wall.Parent = model
	end
	-- Front fence pieces either side of the door.
	for _, x in { -half + 7.5, half - 7.5 } do
		local fence = part(
			"Fence",
			Vector3.new(15, wallH, 1),
			plotCFrame * CFrame.new(x, wallH / 2 + PLOT_SIZE.Y / 2, half),
			Color3.fromRGB(74, 60, 50),
			Enum.Material.Wood
		)
		fence.Parent = model
	end

	-- Door: a forcefield-looking barrier. CanCollide false while unlocked; LockService flips it.
	local door = part(
		"Door",
		DOOR_SIZE,
		plotCFrame * CFrame.new(0, DOOR_SIZE.Y / 2 + PLOT_SIZE.Y / 2, half),
		DOOR_OPEN,
		Enum.Material.ForceField
	)
	door.CanCollide = false
	door.Transparency = 0.75
	door.CanTouch = false
	door.Parent = model

	local slots = Instance.new("Folder")
	slots.Name = "Slots"
	for slot = 1, GameConfig.plot.maxSlots do
		local pad = part(
			`Slot{slot}`,
			SLOT_PAD,
			slotCFrame(plotCFrame, slot),
			PAD_COLOR,
			Enum.Material.Slate
		)
		pad:SetAttribute("Slot", slot)
		pad:SetAttribute("Enabled", false)
		pad.Transparency = 0.6
		local attachment = Instance.new("Attachment")
		attachment.Name = "ItemAttachment"
		attachment.Position = Vector3.new(0, SLOT_PAD.Y / 2 + 1.2, 0)
		-- Creatures face their model's -Z; turn the attachment so they face the plot's front
		-- (+Z: the door and the plaza) instead of the back wall.
		attachment.Orientation = Vector3.new(0, 180, 0)
		attachment.Parent = pad
		pad.Parent = slots
	end
	slots.Parent = model

	-- Owner's spawn: just inside the door.
	local spawnPart = part(
		"Spawn",
		Vector3.new(4, 0.2, 4),
		plotCFrame * CFrame.new(0, PLOT_SIZE.Y / 2 + 0.1, half - 5),
		WARM_FLOOR
	)
	spawnPart.Transparency = 1
	spawnPart.CanCollide = false
	spawnPart.CanQuery = false
	spawnPart.Parent = model

	-- Sign with owner name + lock state.
	local signPost = part(
		"Sign",
		Vector3.new(1, 6, 1),
		plotCFrame * CFrame.new(half - 3, 3 + PLOT_SIZE.Y / 2, half + 2),
		Color3.fromRGB(60, 50, 44)
	)
	local gui = Instance.new("BillboardGui")
	gui.Name = "SignGui"
	gui.Size = UDim2.fromOffset(220, 60)
	gui.StudsOffsetWorldSpace = Vector3.new(0, 4.5, 0)
	gui.MaxDistance = 140
	gui.LightInfluence = 0
	local owner = Instance.new("TextLabel")
	owner.Name = "Owner"
	owner.BackgroundTransparency = 1
	owner.Size = UDim2.new(1, 0, 0, 30)
	owner.Text = "EMPTY"
	owner.TextSize = 24
	owner.TextScaled = false
	owner.FontFace = Font.fromEnum(Enum.Font.FredokaOne)
	owner.TextColor3 = Color3.fromRGB(255, 244, 222)
	owner.TextStrokeTransparency = 0.4
	owner.Parent = gui
	local state = Instance.new("TextLabel")
	state.Name = "State"
	state.BackgroundTransparency = 1
	state.Position = UDim2.fromOffset(0, 30)
	state.Size = UDim2.new(1, 0, 0, 24)
	state.Text = ""
	state.TextSize = 18
	state.TextScaled = false
	state.FontFace = Font.fromEnum(Enum.Font.GothamBold)
	state.TextColor3 = DOOR_OPEN
	state.TextStrokeTransparency = 0.5
	state.Parent = gui
	gui.Parent = signPost
	signPost.Parent = model

	model.PrimaryPart = floor
	model.Parent = parent
	return model
end

-- Public reads ------------------------------------------------------------------------------

function PlotService.plot(index: number): Model?
	return plots[index]
end

function PlotService.plotOf(player: Player): Model?
	local rt = GameState.runtime(player)
	if rt == nil or rt.plotIndex == 0 then
		return nil
	end
	return plots[rt.plotIndex]
end

function PlotService.ownerOf(index: number): Player?
	return owners[index]
end

function PlotService.door(index: number): BasePart?
	local plot: Model? = plots[index]
	if plot == nil then
		return nil
	end
	local door = plot:FindFirstChild("Door")
	return if door and door:IsA("BasePart") then door else nil
end

function PlotService.slotPad(index: number, slot: number): BasePart?
	local plot: Model? = plots[index]
	if plot == nil then
		return nil
	end
	local slots = plot:FindFirstChild("Slots")
	local pad = if slots then slots:FindFirstChild(`Slot{slot}`) else nil
	return if pad and pad:IsA("BasePart") then pad else nil
end

function PlotService.slotAttachment(index: number, slot: number): Attachment?
	local pad = PlotService.slotPad(index, slot)
	local att = if pad then pad:FindFirstChild("ItemAttachment") else nil
	return if att and att:IsA("Attachment") then att else nil
end

-- Enables the first `count` pads visually (free pads glow a little).
function PlotService.setSlotCount(index: number, count: number)
	for slot = 1, GameConfig.plot.maxSlots do
		local pad = PlotService.slotPad(index, slot)
		if pad then
			local enabled = slot <= count
			pad:SetAttribute("Enabled", enabled)
			pad.Transparency = if enabled then 0 else 0.6
			pad.Color = if enabled then PAD_FREE else PAD_COLOR
		end
	end
end

function PlotService.setDoor(index: number, locked: boolean)
	local plot: Model? = plots[index]
	local door = PlotService.door(index)
	if plot == nil or door == nil then
		return
	end
	plot:SetAttribute("Locked", locked)
	door.CanCollide = locked
	door.Color = if locked then DOOR_LOCKED else DOOR_OPEN
	door.Transparency = if locked then 0.35 else 0.75
	local sign = plot:FindFirstChild("Sign")
	local gui = if sign then sign:FindFirstChild("SignGui") else nil
	local state = if gui then gui:FindFirstChild("State") else nil
	if state and state:IsA("TextLabel") then
		state.Text = if locked then "LOCKED" else "OPEN"
		state.TextColor3 = if locked then DOOR_LOCKED else DOOR_OPEN
	end
end

local function setOwnerLabel(index: number, player: Player?)
	local plot: Model? = plots[index]
	if plot == nil then
		return
	end
	plot:SetAttribute("OwnerUserId", if player then player.UserId else 0)
	local sign = plot:FindFirstChild("Sign")
	local gui = if sign then sign:FindFirstChild("SignGui") else nil
	local label = if gui then gui:FindFirstChild("Owner") else nil
	if label and label:IsA("TextLabel") then
		label.Text = if player
			then `{player.DisplayName}'s {GameConfig.theme.baseNoun}`
			else "EMPTY"
	end
end

-- Assignment --------------------------------------------------------------------------------

local function assign(player: Player)
	local rt = GameState.ensureRuntime(player)
	if rt.plotIndex ~= 0 then
		return
	end
	for index = 1, #plots do
		if owners[index] == nil then
			owners[index] = player
			rt.plotIndex = index
			setOwnerLabel(index, player)
			PlotService.setDoor(index, false)
			PlotService.setSlotCount(index, GameConfig.plot.slots)
			requireDeps().Log.info(TAG, "assigned", { userId = player.UserId, plot = index })
			if os.clock() - bootClock > 60 then
				Mark.ok("latejoin", `plot{index} for {player.Name}`)
			end
			return
		end
	end
	-- Server size and plot count match, so this only happens if MaxPlayers was raised in Studio.
	requireDeps().Log.error(TAG, "no free plot", { userId = player.UserId })
	Mark.fail("latejoin", `no plot for {player.Name}`)
end

local function release(player: Player)
	local rt = GameState.runtime(player)
	if rt and rt.plotIndex ~= 0 then
		local index = rt.plotIndex
		owners[index] = nil
		setOwnerLabel(index, nil)
		PlotService.setDoor(index, false)
		local plot = plots[index]
		if plot then
			for _, item in plot:GetDescendants() do
				if item:IsA("Model") and item:GetAttribute("Uid") ~= nil then
					item:Destroy()
				end
			end
		end
	end
	-- Deferred so every other PlayerRemoving handler (TheftService returns a carried item)
	-- still sees the runtime record this frame.
	task.defer(GameState.clearRuntime, player)
end

-- Respawn the owner just inside their door so "lock then defend" is the natural loop.
local function placeCharacter(player: Player, character: Model)
	local plot = PlotService.plotOf(player)
	if plot == nil then
		return
	end
	local spawnPart = plot:FindFirstChild("Spawn")
	if spawnPart and spawnPart:IsA("BasePart") then
		task.defer(function()
			if character.Parent ~= nil then
				-- Server-initiated move: tell the movement watch so it is not a "teleport".
				local target = spawnPart.CFrame * CFrame.new(0, 3.5, 0)
				-- The destination lets the watch check where they are when the window ends.
				requireDeps().AntiExploit.expectTeleport(player, 1, target.Position)
				character:PivotTo(target)
			end
		end)
	end
end

-- Lifecycle ---------------------------------------------------------------------------------

function PlotService.Init(dependencies: Deps)
	deps = dependencies
	local existing = Workspace:FindFirstChild("Plots")
	if existing then
		existing:Destroy()
	end
	local map = Workspace:FindFirstChild("Map")
	local mapFolder: Instance
	if map then
		mapFolder = map
	else
		local folder = Instance.new("Folder")
		folder.Name = "Map"
		folder.Parent = Workspace
		mapFolder = folder
	end
	buildBaseplate(mapFolder)

	local plotsFolder = Instance.new("Folder")
	plotsFolder.Name = "Plots"
	for index = 1, GameConfig.game.serverSize do
		plots[index] = buildPlot(index, plotsFolder)
	end
	plotsFolder.Parent = Workspace
	dependencies.Log.info(TAG, "map built", { plots = #plots })
end

function PlotService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	Players.PlayerAdded:Connect(function(player: Player)
		assign(player)
		player.CharacterAdded:Connect(function(character: Model)
			placeCharacter(player, character)
		end)
		if player.Character then
			placeCharacter(player, player.Character)
		end
	end)
	Players.PlayerRemoving:Connect(release)
	for _, player in Players:GetPlayers() do
		assign(player)
		player.CharacterAdded:Connect(function(character: Model)
			placeCharacter(player, character)
		end)
	end
	d.Log.info(TAG, "started")
end

return PlotService
