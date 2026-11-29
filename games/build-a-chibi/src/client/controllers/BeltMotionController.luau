--!strict
-- BeltMotionController: makes the Parts Line read as a conveyor. Presentation only. The server
-- places every part on its pad and owns which pad holds what; this controller
--   1. slides each newly revealed part from the dispenser hub down its lane to the pad, and
--   2. runs a few slats along every lane so the belt is visibly moving.
-- Both are local: a client-side PivotTo on a server-owned anchored model never replicates, and a
-- part can be bought while it is still sliding (the prompt lives on the pad).
--
-- Reduced motion: no slide (parts appear on their pads) and the slats stand still.
-- No flashes of any kind (ARCHITECTURE §4): this module only moves things.

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)

local BeltMotionController = {}

-- VFX budget declaration (required in every VFX module): this one never flashes.
local MAX_FLASHES_PER_SECOND = 0

local SLIDE_SECONDS = 1.1
local HOP_HEIGHT = 0.35
local SLATS_PER_LANE = 3
local SLAT_SPEED = 3 -- studs per second, hub to pad
local SLAT_COLOR = Color3.fromRGB(96, 98, 108)

type Slide = { from: CFrame, to: CFrame, startedAt: number }
type Slat = { part: Part, lane: BasePart, phase: number }

local trove = Trove.new()
local slides: { [Model]: Slide } = {}
local slats: { Slat } = {}

local function conveyorChild(name: string): Instance?
	local conveyor = Workspace:FindFirstChild("Conveyor")
	return if conveyor then conveyor:FindFirstChild(name) else nil
end

-- The model the server just put on pad `beltIndex`; it can arrive a frame after the event.
local function findPadModel(beltIndex: number): Model?
	local pad = conveyorChild(`Belt{beltIndex}`)
	if pad == nil then
		return nil
	end
	for _ = 1, 10 do
		local model = pad:FindFirstChildOfClass("Model")
		if model then
			return model
		end
		task.wait(0.05)
	end
	return nil
end

local function onReveal(payload: any)
	if typeof(payload) ~= "table" or typeof(payload.beltIndex) ~= "number" then
		return
	end
	if Theme.reducedMotion() then
		return
	end
	local beltIndex: number = payload.beltIndex
	task.spawn(function()
		local model = findPadModel(beltIndex)
		local lane = conveyorChild(`Lane{beltIndex}`)
		if model == nil or lane == nil or not lane:IsA("BasePart") then
			return
		end
		local to = model:GetPivot()
		-- The lane's local -Z runs from the hub out to the pad, so +Z/2 is the hub end.
		local hubEnd = (lane.CFrame * CFrame.new(0, 0, lane.Size.Z / 2)).Position
		local from = CFrame.new(hubEnd.X, to.Position.Y, hubEnd.Z) * to.Rotation
		model:PivotTo(from)
		slides[model] = { from = from, to = to, startedAt = os.clock() }
	end)
end

local function stepSlides(now: number)
	for model, slide in slides do
		if model.Parent == nil then
			-- Bought or recycled mid-slide: the server destroyed it.
			slides[model] = nil
			continue
		end
		local t = math.clamp((now - slide.startedAt) / SLIDE_SECONDS, 0, 1)
		if t >= 1 then
			model:PivotTo(slide.to)
			slides[model] = nil
			continue
		end
		-- Ease out, with one small hop so the part reads as riding and settling.
		local eased = 1 - (1 - t) * (1 - t)
		local hop = math.sin(eased * math.pi) * HOP_HEIGHT
		model:PivotTo(slide.from:Lerp(slide.to, eased) + Vector3.new(0, hop, 0))
	end
end

local function placeSlat(slat: Slat, travelled: number)
	local length = slat.lane.Size.Z
	local offset = (travelled + slat.phase) % length
	slat.part.CFrame = slat.lane.CFrame * CFrame.new(0, 0.1, length / 2 - offset)
end

local function stepSlats(now: number)
	if Theme.reducedMotion() then
		return
	end
	local travelled = now * SLAT_SPEED
	for _, slat in slats do
		if slat.lane.Parent ~= nil then
			placeSlat(slat, travelled)
		end
	end
end

local function buildSlats()
	local conveyor = Workspace:WaitForChild("Conveyor", 30)
	if conveyor == nil then
		return
	end
	local folder = Instance.new("Folder")
	folder.Name = "BeltMotionLocal"
	for _, child in conveyor:GetChildren() do
		if child:IsA("BasePart") and string.sub(child.Name, 1, 4) == "Lane" then
			local length = child.Size.Z
			for i = 1, SLATS_PER_LANE do
				local part = Instance.new("Part")
				part.Name = "Slat"
				part.Anchored = true
				part.CanCollide = false
				part.CanQuery = false
				part.CanTouch = false
				part.CastShadow = false
				part.Size = Vector3.new(child.Size.X - 0.5, 0.06, 0.45)
				part.Color = SLAT_COLOR
				part.Material = Enum.Material.Metal
				local slat: Slat =
					{ part = part, lane = child, phase = (i - 1) * length / SLATS_PER_LANE }
				placeSlat(slat, 0)
				part.Parent = folder
				table.insert(slats, slat)
			end
		end
	end
	folder.Parent = Workspace
	trove:Add(folder)
end

function BeltMotionController.Init()
	-- Nothing to wire; present for the Init/Start lifecycle.
end

function BeltMotionController.Start()
	assert(MAX_FLASHES_PER_SECOND <= 3, "VFX budget")
	trove:Add(ClientNet.event("Spawn_Reveal"):OnClientEvent(onReveal))
	task.spawn(buildSlats)
	trove:Add(RunService.Heartbeat:Connect(function()
		local now = os.clock()
		stepSlides(now)
		stepSlats(now)
	end))
end

return BeltMotionController
