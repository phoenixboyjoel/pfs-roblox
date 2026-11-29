--!strict
-- ChibiKit: the mesh version of the characters. One uploaded Model asset
-- (`GameConfig.assets.chibiKit`) holds one MeshPart per piece, modelled in Blender by
-- scripts/assets/chibi_kit/build_kit.py. This module loads it once, works out its scale and
-- which way it faces from marker parts inside it, and hands out recolored clones.
--
-- Piece names are `<S>_<group>_<style>__<role>`: S is the mannequin slot (H head, B body,
-- L legs), group is base | face | hair | hat | outfit | shoes, and role names the color the piece
-- takes from the character's look. The markers are `A_anchor_<slot>` (the slot's origin),
-- `A_front_<slot>` (in front of it) and `A_up_<slot>` (above it), each FRONT_GAP from the origin
-- in the source file. Reading them back is what makes this independent of whatever the exporter
-- and Roblox's importer did to units and axes: nothing here assumes either.
--
-- Everything degrades to the primitive figures: with no asset id, a failed load, or a kit that
-- is missing its markers, `ready()` stays false and FigureArt draws with Parts as before.

local InsertService = game:GetService("InsertService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Mark = require(script.Parent.Mark)

local ChibiKit = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	BuildHealth: typeof(require(ServerScriptService.PFS.Server.BuildHealth)),
}

export type Piece = {
	template: MeshPart,
	-- Where the piece sits relative to its slot's origin, in studs, in the game's frame
	-- (front is -Z, up is +Y).
	offset: CFrame,
	group: string,
	style: string,
	role: string,
}

local TAG = "ChibiKit"
-- Distance from each anchor to its front and up markers in the source file, in studs.
local FRONT_GAP = 2
-- How long Start waits for the asset before letting the server carry on with primitives.
local LOAD_WAIT_SECONDS = 6
local SLOT_NAME: { [string]: string } = { H = "head", B = "body", L = "legs" }
local SLOT_KEY: { [string]: string } = { Head = "H", Body = "B", Legs = "L" }

local deps: Deps? = nil
local started = false
local isReady = false
local failure: string? = nil
-- pieces[slotLetter] = { Piece }
local pieces: { [string]: { Piece } } = { H = {}, B = {}, L = {} }

local function requireDeps(): Deps
	assert(deps, "ChibiKit.Init must run before use")
	return deps :: Deps
end

-- "H_hair_bob__hair" (possibly with an importer suffix such as "_mesh") -> H, hair, bob, hair.
local function parse(name: string): (string?, string?, string?, string?)
	local slot, group, style, role = string.match(name, "^(%u)_(%l+)_(%l+)__(%l+)")
	return slot, group, style, role
end

local function findMarker(model: Instance, kind: string, slotName: string): BasePart?
	local wanted = `A_{kind}_{slotName}__`
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and string.sub(d.Name, 1, #wanted) == wanted then
			return d
		end
	end
	return nil
end

-- Reads one slot's markers into (frame, scale): `frame` maps the game's slot space into the
-- kit's imported space, `scale` turns imported distances into studs.
local function slotFrame(model: Instance, slotName: string): (CFrame?, number)
	local anchor = findMarker(model, "anchor", slotName)
	local front = findMarker(model, "front", slotName)
	local up = findMarker(model, "up", slotName)
	if anchor == nil or front == nil or up == nil then
		return nil, 1
	end
	local toFront = front.Position - anchor.Position
	local toUp = up.Position - anchor.Position
	if toFront.Magnitude < 1e-4 or toUp.Magnitude < 1e-4 then
		return nil, 1
	end
	local forward = toFront.Unit
	local upward = toUp.Unit
	-- Front and up must be distinct directions, or the cross product below is not a number.
	if math.abs(forward:Dot(upward)) > 0.05 then
		return nil, 1
	end
	-- Roblox frames are X right, Y up, Z back; forward is -Z, so right = forward x up.
	local right = forward:Cross(upward).Unit
	local frame = CFrame.fromMatrix(anchor.Position, right, upward, -forward)
	return frame, FRONT_GAP / toFront.Magnitude
end

-- Reads every piece out of an imported kit model. Returns nil on success or what is wrong.
-- Public so the frame and scale recovery can be exercised in Studio with a stand-in model
-- (see docs/checkins/exports/playtest-build-a-chibi-2026-11-27.md); the game calls it once.
function ChibiKit.ingest(model: Instance): string?
	-- Not usable again until a caller says so: `ready()` must never be true over empty lists.
	isReady = false
	for _, list in pieces do
		table.clear(list)
	end
	-- Check every slot's markers before taking anything, so a bad kit is refused whole.
	for _, slotName in SLOT_NAME do
		if slotFrame(model, slotName) == nil then
			return `markers for {slotName} are missing`
		end
	end
	local found = 0
	for letter, slotName in SLOT_NAME do
		local frame, scale = slotFrame(model, slotName)
		if frame == nil then
			return `markers for {slotName} are missing`
		end
		local list = pieces[letter]
		for _, d in model:GetDescendants() do
			if d:IsA("MeshPart") then
				local slot, group, style, role = parse(d.Name)
				if slot == letter and group ~= nil and style ~= nil and role ~= nil then
					local rel = (frame :: CFrame):ToObjectSpace(d.CFrame)
					local template = d:Clone()
					for _, child in template:GetChildren() do
						child:Destroy()
					end
					template.Size = d.Size * scale
					template.Anchored = true
					template.CanCollide = false
					template.CanQuery = false
					template.CanTouch = false
					template.CastShadow = false
					template.Massless = true
					template.TextureID = ""
					template.Material = Enum.Material.SmoothPlastic
					table.insert(list, {
						template = template,
						offset = CFrame.new(rel.Position * scale) * rel.Rotation,
						group = group,
						style = style,
						role = role,
					})
					found += 1
				end
			end
		end
		if #list == 0 then
			for _, other in pieces do
				table.clear(other)
			end
			return `no pieces for {slotName}`
		end
	end
	return if found > 0 then nil else "no pieces"
end

local function load(assetId: number)
	local okLoad, result = pcall(function()
		return InsertService:LoadAsset(assetId)
	end)
	if not okLoad then
		failure = `LoadAsset failed: {tostring(result)}`
		return
	end
	local model = result :: Instance
	-- ingest can throw on a part it cannot clone; that must fail the kit, not kill this thread
	-- (Start would then wait its full limit with nothing logged).
	local okIngest, problem = pcall(function(): string?
		return ChibiKit.ingest(model)
	end)
	model:Destroy()
	if not okIngest or problem ~= nil then
		failure = if okIngest then problem :: string? else `ingest failed: {tostring(problem)}`
		for _, list in pieces do
			table.clear(list)
		end
		return
	end
	isReady = true
end

-- True once the kit is loaded and usable. FigureArt checks this on every build, so models made
-- before the kit arrives stay primitive and everything made after uses meshes.
function ChibiKit.ready(): boolean
	return isReady
end

-- Why the kit is not in use, for the health report (nil while it is ready or not configured).
function ChibiKit.failure(): string?
	return failure
end

-- The pieces of mannequin slot "Head" | "Body" | "Legs".
function ChibiKit.slot(slot: string): { Piece }
	return pieces[SLOT_KEY[slot] or ""] or {}
end

function ChibiKit.count(): number
	return #pieces.H + #pieces.B + #pieces.L
end

function ChibiKit.Init(dependencies: Deps)
	deps = dependencies
	dependencies.BuildHealth.addCheck("chibikit", function(addIssue)
		local id = GameConfig.assets.chibiKit
		if id == 0 then
			addIssue("WARN", "No chibi kit asset id: characters are drawn with primitives")
		elseif not isReady then
			addIssue("WARN", `Chibi kit {id} not in use: {failure or "still loading"}`)
		end
	end)
end

function ChibiKit.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	local id = GameConfig.assets.chibiKit
	if id == 0 then
		d.Log.info(TAG, "no asset id; using primitive figures")
		return
	end
	local done = false
	task.spawn(function()
		load(id)
		done = true
		if isReady then
			d.Log.info(TAG, "loaded", { assetId = id, pieces = ChibiKit.count() })
			Mark.ok("chibikit", `{ChibiKit.count()} pieces`)
		else
			d.Log.warn(TAG, "not loaded; using primitive figures", { assetId = id, why = failure })
			Mark.fail("chibikit", failure)
		end
	end)
	-- Bootstrap runs every Start in sequence, so never wait on the network without a limit
	-- (the LiveOps lesson). The first models are built right after this returns; give the load
	-- a few seconds to win that race, then carry on either way.
	local waited = 0
	while not done and waited < LOAD_WAIT_SECONDS do
		waited += task.wait(0.1)
	end
end

return ChibiKit
