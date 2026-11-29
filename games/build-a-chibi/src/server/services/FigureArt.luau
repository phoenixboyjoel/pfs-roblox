--!strict
-- FigureArt: draws one mannequin slot's worth of a character. Each of the three builders adds
-- parts to `model` around `cframe` (the centre of that slot's core piece) and returns the core
-- piece. Front is local -Z.
--
-- Two ways to draw, same looks, same proportions:
--   * meshes from ChibiKit (one uploaded Model, modelled in Blender), when the kit is loaded;
--   * otherwise primitives, built here from Parts with no assets at all, so `rojo build` works
--     on a clean checkout and the game is playable before anything is uploaded.
--
-- A character's look is data in Roster.luau (`look`): skin, hair style and color, hat, outfit,
-- shoes, accent color. Styles are plain names switched on below; an unknown name just adds
-- nothing, so a typo degrades to a plainer figure instead of an error.
--
-- Content rules (docs/decisions/ADR-0003): toy proportions, everyone fully and plainly dressed,
-- neutral faces. Nothing here may read as suggestive or romantic.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Roster = require(ReplicatedStorage.Game.Shared.Roster)
local ChibiKit = require(script.Parent.ChibiKit)

local FigureArt = {}

export type Look = Roster.Look

FigureArt.HEAD = 2.4
FigureArt.BODY = Vector3.new(1.5, 1.4, 1.1)
FigureArt.LEGS = Vector3.new(1.3, 1, 0.9)

local R = FigureArt.HEAD / 2
local WHITE = Color3.fromRGB(250, 248, 244)
local INK = Color3.fromRGB(26, 24, 30)
local BLUSH = Color3.fromRGB(255, 160, 160)
local STEEL = Color3.fromRGB(170, 176, 188)
local LEATHER = Color3.fromRGB(92, 62, 44)
local SOLE = Color3.fromRGB(240, 238, 232)

type Ctx = { model: Model, at: CFrame }

-- Hats that replace the hair silhouette instead of sitting on it.
local HAT_HIDES_HAIR: { [string]: boolean } = { helmet = true, aviator = true }
-- The kit piece each slot's model pivots on.
local CORE_STYLE: { [string]: string } = { Head = "head", Body = "torso", Legs = "hips" }

local function rgb(c: { number }): Color3
	return Color3.fromRGB(c[1], c[2], c[3])
end

local function shade(c: Color3, amount: number): Color3
	return if amount >= 0
		then c:Lerp(Color3.new(1, 1, 1), amount)
		else c:Lerp(Color3.new(0, 0, 0), -amount)
end

local function raw(
	ctx: Ctx,
	name: string,
	shape: Enum.PartType,
	size: Vector3,
	offset: CFrame,
	color: Color3,
	material: Enum.Material?
): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Shape = shape
	p.Size = size
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.CFrame = ctx.at * offset
	p.Parent = ctx.model
	return p
end

local function box(
	ctx: Ctx,
	name: string,
	size: Vector3,
	offset: CFrame,
	color: Color3,
	material: Enum.Material?
): Part
	return raw(ctx, name, Enum.PartType.Block, size, offset, color, material)
end

local function ball(
	ctx: Ctx,
	name: string,
	diameter: number,
	pos: Vector3,
	color: Color3,
	material: Enum.Material?
): Part
	return raw(
		ctx,
		name,
		Enum.PartType.Ball,
		Vector3.new(diameter, diameter, diameter),
		CFrame.new(pos),
		color,
		material
	)
end

-- Cylinders are long on X. `up` stands one on end; `fwd` points one at the viewer.
local function up(
	ctx: Ctx,
	name: string,
	diameter: number,
	height: number,
	pos: Vector3,
	color: Color3,
	material: Enum.Material?
): Part
	return raw(
		ctx,
		name,
		Enum.PartType.Cylinder,
		Vector3.new(height, diameter, diameter),
		CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90)),
		color,
		material
	)
end

local function fwd(
	ctx: Ctx,
	name: string,
	diameter: number,
	length: number,
	pos: Vector3,
	color: Color3,
	material: Enum.Material?
): Part
	return raw(
		ctx,
		name,
		Enum.PartType.Cylinder,
		Vector3.new(length, diameter, diameter),
		CFrame.new(pos) * CFrame.Angles(0, math.rad(90), 0),
		color,
		material
	)
end

local function side(
	ctx: Ctx,
	name: string,
	diameter: number,
	length: number,
	pos: Vector3,
	color: Color3
): Part
	return raw(
		ctx,
		name,
		Enum.PartType.Cylinder,
		Vector3.new(length, diameter, diameter),
		CFrame.new(pos),
		color,
		nil
	)
end

-- Kit meshes -------------------------------------------------------------------------------------

-- The color a kit piece takes, by the role in its name. Mirrors `role_color` in
-- scripts/assets/chibi_kit/build_kit.py, which is what the Blender previews are drawn with.
local function roleColor(role: string, look: Look): Color3
	local main = rgb(look.outfitRgb)
	local accent = rgb(look.accent)
	local plain = look.outfit == "chefcoat" or look.outfit == "suit"
	if role == "skin" then
		return rgb(look.skin)
	elseif role == "hair" then
		return rgb(look.hairRgb)
	elseif role == "main" then
		return main
	elseif role == "maindark" then
		return shade(main, -0.3)
	elseif role == "accent" then
		return accent
	elseif role == "accentdark" then
		return shade(accent, -0.25)
	elseif role == "torso" then
		return if plain then WHITE else main
	elseif role == "sleeve" then
		return shade(if plain then WHITE else main, -0.08)
	elseif role == "hatmain" then
		return shade(main, -0.35)
	elseif role == "white" then
		return WHITE
	elseif role == "ink" then
		return INK
	elseif role == "steel" then
		return STEEL
	elseif role == "leather" then
		return LEATHER
	elseif role == "leatherdark" then
		return shade(LEATHER, -0.3)
	elseif role == "sole" then
		return SOLE
	elseif role == "blush" then
		return BLUSH
	elseif role == "mouth" then
		return shade(BLUSH, -0.45)
	elseif role == "glass" then
		return Color3.fromRGB(190, 225, 255)
	end
	return main
end

local function wears(piece: ChibiKit.Piece, look: Look): boolean
	if piece.group == "base" or piece.group == "face" then
		return true
	elseif piece.group == "hair" then
		return piece.style == look.hair and not HAT_HIDES_HAIR[look.hat]
	elseif piece.group == "hat" then
		return piece.style == look.hat
	elseif piece.group == "outfit" then
		return piece.style == look.outfit
	elseif piece.group == "shoes" then
		return piece.style == look.shoes
	end
	return false
end

-- Builds `slot` from kit meshes. Returns the core piece, or nil when the kit is not loaded (or
-- has no core piece for the slot), in which case nothing was added and the caller draws with
-- primitives instead.
local function fromKit(model: Model, slot: string, look: Look, cframe: CFrame): BasePart?
	if not ChibiKit.ready() then
		return nil
	end
	local list = ChibiKit.slot(slot)
	local coreStyle = CORE_STYLE[slot]
	local hasCore = false
	for _, piece in list do
		if piece.group == "base" and piece.style == coreStyle then
			hasCore = true
			break
		end
	end
	if not hasCore then
		return nil
	end
	local core: BasePart? = nil
	for _, piece in list do
		if wears(piece, look) then
			local part = piece.template:Clone()
			part.Name = `{piece.group}_{piece.style}_{piece.role}`
			part.CFrame = cframe * piece.offset
			part.Color = roleColor(piece.role, look)
			if piece.role == "glass" then
				part.Material = Enum.Material.Glass
				part.Transparency = 0.7
			elseif piece.role == "steel" then
				part.Material = Enum.Material.Metal
			elseif piece.role == "blush" then
				part.Transparency = 0.15
			end
			if piece.group == "base" and piece.style == coreStyle then
				part.Name = if slot == "Head"
					then "Head"
					elseif slot == "Body" then "Torso"
					else "Legs"
				part.CastShadow = true
				core = part
			end
			part.Parent = model
		end
	end
	return core
end

-- Head ------------------------------------------------------------------------------------------

local function face(ctx: Ctx)
	for i, x in { -0.42, 0.42 } do
		ball(ctx, `Eye{i}`, 0.42, Vector3.new(x, 0.02, -R + 0.15), INK)
		ball(ctx, `Glint{i}`, 0.14, Vector3.new(x - 0.07, 0.13, -R - 0.02), WHITE)
		local cheek =
			fwd(ctx, `Cheek{i}`, 0.34, 0.05, Vector3.new(x * 1.75, -0.24, -R + 0.3), BLUSH)
		cheek.Transparency = 0.35
	end
	box(
		ctx,
		"Mouth",
		Vector3.new(0.2, 0.06, 0.05),
		CFrame.new(0, -0.32, -R + 0.05),
		shade(BLUSH, -0.45)
	)
end

-- Every style starts from the same cap: a ball a little larger than the head, pushed up and back
-- so the face stays clear, plus a fringe across the forehead.
local function hair(ctx: Ctx, style: string, color: Color3)
	if style == "none" then
		return
	end
	ball(ctx, "HairCap", 2.52, Vector3.new(0, 0.22, 0.28), color)
	box(
		ctx,
		"Fringe",
		Vector3.new(1.85, 0.42, 0.3),
		CFrame.new(0, 0.86, -0.92) * CFrame.Angles(math.rad(-28), 0, 0),
		color
	)
	if style == "bob" then
		for i, x in { -1, 1 } do
			box(
				ctx,
				`HairSide{i}`,
				Vector3.new(0.34, 1.35, 1.3),
				CFrame.new(x * 1.12, -0.2, 0.22),
				color
			)
		end
	elseif style == "bun" then
		ball(ctx, "HairBun", 0.85, Vector3.new(0, 1.5, 0.4), color)
	elseif style == "twin" then
		for i, x in { -1, 1 } do
			ball(ctx, `HairKnot{i}`, 0.7, Vector3.new(x * 1.28, 0.45, 0.3), color)
			up(ctx, `HairTail{i}`, 0.48, 1.2, Vector3.new(x * 1.42, -0.3, 0.36), color)
		end
	elseif style == "spiky" then
		for i, spec in
			{
				{ -0.7, 1.25, -15 },
				{ -0.25, 1.5, -5 },
				{ 0.25, 1.5, 5 },
				{ 0.7, 1.25, 15 },
				{ 0, 1.35, 0 },
			}
		do
			raw(
				ctx,
				`HairSpike{i}`,
				Enum.PartType.Wedge,
				Vector3.new(0.4, 0.75, 0.6),
				CFrame.new(spec[1], spec[2], if i == 5 then 0.75 else 0.1)
					* CFrame.Angles(0, 0, math.rad(-spec[3])),
				color,
				nil
			)
		end
	elseif style == "long" then
		box(ctx, "HairBack", Vector3.new(1.9, 2, 0.45), CFrame.new(0, -0.6, 1.08), color)
		for i, x in { -1, 1 } do
			box(
				ctx,
				`HairLock{i}`,
				Vector3.new(0.3, 1.5, 0.5),
				CFrame.new(x * 1.14, -0.35, 0.3),
				color
			)
		end
	elseif style == "mohawk" then
		for i, z in { -0.55, -0.05, 0.45, 0.95 } do
			box(
				ctx,
				`HairCrest{i}`,
				Vector3.new(0.34, 0.7, 0.46),
				CFrame.new(0, 1.42 - math.abs(z - 0.2) * 0.25, z),
				color
			)
		end
	elseif style == "tied" then
		ball(ctx, "HairKnot", 0.6, Vector3.new(0, 0.55, 1.42), color)
		up(ctx, "HairTail", 0.4, 1, Vector3.new(0, -0.1, 1.55), color)
	end
end

local function hat(ctx: Ctx, style: string, look: Look)
	local accent = rgb(look.accent)
	if style == "toque" then
		up(ctx, "HatBand", 1.75, 0.45, Vector3.new(0, 1.32, 0.2), WHITE)
		ball(ctx, "HatPuff", 1.7, Vector3.new(0, 1.95, 0.2), WHITE)
	elseif style == "cap" then
		up(ctx, "HatCrown", 2.3, 0.55, Vector3.new(0, 1.12, 0.2), accent)
		box(
			ctx,
			"HatBrim",
			Vector3.new(1.5, 0.12, 0.9),
			CFrame.new(0, 0.98, -1.15),
			shade(accent, -0.2)
		)
	elseif style == "bandana" then
		up(ctx, "Bandana", 2.6, 0.34, Vector3.new(0, 0.9, 0.24), accent)
		ball(ctx, "BandanaKnot", 0.42, Vector3.new(0, 0.85, 1.55), accent)
	elseif style == "headset" then
		box(ctx, "HeadsetBand", Vector3.new(2.5, 0.2, 0.32), CFrame.new(0, 1.5, 0.2), INK)
		for i, x in { -1, 1 } do
			box(
				ctx,
				`HeadsetArm{i}`,
				Vector3.new(0.2, 1.3, 0.32),
				CFrame.new(x * 1.32, 0.85, 0.2),
				INK
			)
			side(ctx, `HeadsetCup{i}`, 0.95, 0.36, Vector3.new(x * 1.36, 0.05, 0.1), accent)
		end
		box(ctx, "HeadsetMic", Vector3.new(0.1, 0.1, 0.9), CFrame.new(-1.2, -0.35, -0.5), INK)
	elseif style == "aviator" then
		ball(ctx, "AviatorCap", 2.64, Vector3.new(0, 0.3, 0.22), LEATHER)
		box(ctx, "GoggleStrap", Vector3.new(2.3, 0.22, 0.2), CFrame.new(0, 0.86, -0.82), INK)
		for i, x in { -0.44, 0.44 } do
			local lens = fwd(ctx, `Goggle{i}`, 0.62, 0.22, Vector3.new(x, 0.86, -0.98), accent)
			lens.Material = Enum.Material.Glass
		end
	elseif style == "helmet" then
		ball(ctx, "Helmet", 2.68, Vector3.new(0, 0.24, 0.14), STEEL, Enum.Material.Metal)
		box(
			ctx,
			"HelmetVisor",
			Vector3.new(1.8, 0.2, 0.22),
			CFrame.new(0, 0.66, -1.06),
			shade(STEEL, -0.35),
			Enum.Material.Metal
		)
		box(ctx, "HelmetCrest", Vector3.new(0.26, 0.55, 1.7), CFrame.new(0, 1.62, 0.2), accent)
	elseif style == "witch" then
		local felt = shade(rgb(look.outfitRgb), -0.35)
		up(ctx, "HatBrim", 3.3, 0.14, Vector3.new(0, 1.02, 0.2), felt)
		up(ctx, "HatRibbon", 1.82, 0.22, Vector3.new(0, 1.2, 0.2), accent)
		for i, tier in { { 1.75, 1.55 }, { 1.25, 2.05 }, { 0.75, 2.5 }, { 0.35, 2.88 } } do
			up(ctx, `HatCone{i}`, tier[1], 0.52, Vector3.new(0, tier[2], 0.2 + i * 0.08), felt)
		end
	elseif style == "bubble" then
		local glass = ball(
			ctx,
			"Bubble",
			3.05,
			Vector3.new(0, 0.1, 0),
			Color3.fromRGB(190, 225, 255),
			Enum.Material.Glass
		)
		glass.Transparency = 0.72
		up(ctx, "BubbleCollar", 2.3, 0.3, Vector3.new(0, -1.15, 0), WHITE)
	elseif style == "glasses" then
		box(
			ctx,
			"GlassesBridge",
			Vector3.new(0.34, 0.07, 0.07),
			CFrame.new(0, 0.05, -R - 0.06),
			INK
		)
		for i, x in { -0.42, 0.42 } do
			local lens = fwd(
				ctx,
				`Lens{i}`,
				0.64,
				0.07,
				Vector3.new(x, 0.03, -R - 0.05),
				Color3.fromRGB(225, 238, 255),
				Enum.Material.Glass
			)
			lens.Transparency = 0.45
		end
	elseif style == "star" then
		for i, turn in { 0, 45 } do
			box(
				ctx,
				`HairStar{i}`,
				Vector3.new(0.4, 0.4, 0.1),
				CFrame.new(0.82, 0.98, -0.78) * CFrame.Angles(0, 0, math.rad(turn)),
				accent
			)
		end
	end
end

function FigureArt.head(model: Model, look: Look, cframe: CFrame): BasePart
	local kitCore = fromKit(model, "Head", look, cframe)
	if kitCore ~= nil then
		return kitCore
	end
	local ctx: Ctx = { model = model, at = cframe }
	local skin = ball(ctx, "Head", FigureArt.HEAD, Vector3.zero, rgb(look.skin))
	skin.CastShadow = true
	face(ctx)
	-- A helmet or flight cap replaces the hair silhouette; everything else sits on top of it.
	if not HAT_HIDES_HAIR[look.hat] then
		hair(ctx, look.hair, rgb(look.hairRgb))
	end
	hat(ctx, look.hat, look)
	return skin
end

-- Body ------------------------------------------------------------------------------------------

function FigureArt.body(model: Model, look: Look, cframe: CFrame): BasePart
	local kitCore = fromKit(model, "Body", look, cframe)
	if kitCore ~= nil then
		return kitCore
	end
	local ctx: Ctx = { model = model, at = cframe }
	local B = FigureArt.BODY
	local main = rgb(look.outfitRgb)
	local accent = rgb(look.accent)
	local style = look.outfit
	local torsoColor = if style == "chefcoat" or style == "suit" then WHITE else main
	local torso = box(
		ctx,
		"Torso",
		B,
		CFrame.identity,
		torsoColor,
		if style == "armor" then Enum.Material.Metal else nil
	)
	torso.CastShadow = true
	local front = -B.Z / 2
	for i, x in { -1, 1 } do
		box(
			ctx,
			`Arm{i}`,
			Vector3.new(0.42, 0.95, 0.5),
			CFrame.new(x * (B.X / 2 + 0.2), 0.12, 0),
			shade(torsoColor, -0.08)
		)
		ball(ctx, `Hand{i}`, 0.4, Vector3.new(x * (B.X / 2 + 0.2), -0.5, 0), rgb(look.skin))
	end

	if style == "apron" then
		box(ctx, "Apron", Vector3.new(1.15, 1.05, 0.08), CFrame.new(0, -0.12, front - 0.03), accent)
		box(
			ctx,
			"ApronPocket",
			Vector3.new(0.5, 0.3, 0.06),
			CFrame.new(0, -0.3, front - 0.08),
			shade(accent, -0.15)
		)
	elseif style == "jacket" or style == "flightjacket" then
		box(ctx, "Zip", Vector3.new(0.08, 1.25, 0.06), CFrame.new(0, 0, front - 0.02), accent)
		for i, x in { -1, 1 } do
			box(
				ctx,
				`Collar{i}`,
				Vector3.new(0.5, 0.26, 0.1),
				CFrame.new(x * 0.32, 0.56, front - 0.03) * CFrame.Angles(0, 0, math.rad(x * 22)),
				shade(main, -0.25)
			)
		end
		if style == "flightjacket" then
			up(ctx, "Scarf", 1.35, 0.3, Vector3.new(0, 0.74, 0), accent)
			box(
				ctx,
				"ScarfTail",
				Vector3.new(0.3, 0.7, 0.1),
				CFrame.new(0.35, 0.3, front - 0.06),
				accent
			)
		end
	elseif style == "vest" or style == "cardigan" then
		for i, x in { -1, 1 } do
			box(
				ctx,
				`Vest{i}`,
				Vector3.new(0.52, 1.25, 0.08),
				CFrame.new(x * 0.48, 0, front - 0.03),
				accent
			)
		end
		if style == "cardigan" then
			box(
				ctx,
				"Book",
				Vector3.new(0.52, 0.68, 0.16),
				CFrame.new(-(B.X / 2 + 0.2), -0.52, -0.36),
				shade(accent, -0.1)
			)
			box(
				ctx,
				"BookPages",
				Vector3.new(0.44, 0.6, 0.18),
				CFrame.new(-(B.X / 2 + 0.16), -0.52, -0.36),
				WHITE
			)
		end
	elseif style == "chefcoat" then
		for row, y in { 0.35, 0, -0.35 } do
			for col, x in { -0.22, 0.22 } do
				ball(ctx, `Button{row}{col}`, 0.15, Vector3.new(x, y, front - 0.02), accent)
			end
		end
		up(ctx, "Neckerchief", 1.2, 0.2, Vector3.new(0, 0.68, 0), accent)
	elseif style == "hoodie" then
		ball(ctx, "Hood", 1.05, Vector3.new(0, 0.62, 0.48), shade(main, -0.12))
		box(
			ctx,
			"Pouch",
			Vector3.new(0.95, 0.4, 0.08),
			CFrame.new(0, -0.35, front - 0.03),
			shade(main, -0.2)
		)
		for i, x in { -0.16, 0.16 } do
			box(
				ctx,
				`Cord{i}`,
				Vector3.new(0.06, 0.45, 0.06),
				CFrame.new(x, 0.3, front - 0.03),
				accent
			)
		end
	elseif style == "armor" then
		box(
			ctx,
			"ChestPlate",
			Vector3.new(1.2, 0.75, 0.12),
			CFrame.new(0, 0.2, front - 0.04),
			accent
		)
		for i, x in { -1, 1 } do
			ball(
				ctx,
				`Pauldron{i}`,
				0.72,
				Vector3.new(x * (B.X / 2 + 0.22), 0.52, 0),
				STEEL,
				Enum.Material.Metal
			)
		end
	elseif style == "robe" then
		up(ctx, "RobeHem", 1.95, 0.5, Vector3.new(0, -0.62, 0), shade(main, -0.18))
		up(ctx, "Sash", 1.62, 0.2, Vector3.new(0, -0.15, 0), accent)
	elseif style == "suit" then
		box(
			ctx,
			"ChestPanel",
			Vector3.new(0.75, 0.48, 0.1),
			CFrame.new(0, 0.2, front - 0.03),
			accent
		)
		for i, x in { -0.18, 0.02, 0.22 } do
			ball(
				ctx,
				`PanelLight{i}`,
				0.12,
				Vector3.new(x, 0.26, front - 0.1),
				if i == 2 then WHITE else main
			)
		end
		box(
			ctx,
			"Backpack",
			Vector3.new(1.05, 1.15, 0.5),
			CFrame.new(0, 0.05, B.Z / 2 + 0.24),
			STEEL
		)
	elseif style == "stage" then
		for i, x in { -1, 1 } do
			box(
				ctx,
				`Lapel{i}`,
				Vector3.new(0.4, 0.95, 0.08),
				CFrame.new(x * 0.42, 0.14, front - 0.03) * CFrame.Angles(0, 0, math.rad(x * -12)),
				accent
			)
		end
		for i, turn in { 0, 45 } do
			box(
				ctx,
				`Emblem{i}`,
				Vector3.new(0.3, 0.3, 0.08),
				CFrame.new(0, -0.3, front - 0.04) * CFrame.Angles(0, 0, math.rad(turn)),
				accent
			)
		end
		up(ctx, "MicHandle", 0.14, 0.5, Vector3.new(B.X / 2 + 0.2, -0.5, -0.3), INK)
		ball(ctx, "MicHead", 0.3, Vector3.new(B.X / 2 + 0.2, -0.18, -0.3), STEEL)
	end
	return torso
end

-- Legs ------------------------------------------------------------------------------------------

function FigureArt.legs(model: Model, look: Look, cframe: CFrame): BasePart
	local kitCore = fromKit(model, "Legs", look, cframe)
	if kitCore ~= nil then
		return kitCore
	end
	local ctx: Ctx = { model = model, at = cframe }
	local L = FigureArt.LEGS
	local main = rgb(look.outfitRgb)
	local accent = rgb(look.accent)
	local style = look.shoes
	local hips = box(ctx, "Legs", L, CFrame.identity, shade(main, -0.32))
	hips.CastShadow = true
	box(
		ctx,
		"LegGap",
		Vector3.new(0.1, 0.55, L.Z + 0.02),
		CFrame.new(0, -0.24, 0),
		shade(main, -0.6)
	)
	local floor = -L.Y / 2
	for i, x in { -1, 1 } do
		local at = x * 0.35
		if style == "sneakers" then
			box(
				ctx,
				`Shoe{i}`,
				Vector3.new(0.56, 0.26, 1.12),
				CFrame.new(at, floor + 0.2, -0.16),
				accent
			)
			box(
				ctx,
				`Sole{i}`,
				Vector3.new(0.6, 0.1, 1.16),
				CFrame.new(at, floor + 0.05, -0.16),
				SOLE
			)
		elseif style == "boots" then
			box(
				ctx,
				`Boot{i}`,
				Vector3.new(0.58, 0.6, 0.98),
				CFrame.new(at, floor + 0.3, -0.1),
				shade(LEATHER, -0.3)
			)
			box(
				ctx,
				`BootCuff{i}`,
				Vector3.new(0.64, 0.14, 1.02),
				CFrame.new(at, floor + 0.56, -0.1),
				accent
			)
		elseif style == "clogs" then
			box(
				ctx,
				`Clog{i}`,
				Vector3.new(0.6, 0.3, 1.05),
				CFrame.new(at, floor + 0.15, -0.14),
				LEATHER
			)
			ball(ctx, `ClogToe{i}`, 0.58, Vector3.new(at, floor + 0.2, -0.6), LEATHER)
		elseif style == "loafers" then
			box(
				ctx,
				`Loafer{i}`,
				Vector3.new(0.56, 0.22, 1.08),
				CFrame.new(at, floor + 0.11, -0.14),
				shade(LEATHER, -0.2)
			)
			box(
				ctx,
				`LoaferBar{i}`,
				Vector3.new(0.5, 0.08, 0.2),
				CFrame.new(at, floor + 0.25, -0.3),
				accent
			)
		elseif style == "greaves" then
			box(
				ctx,
				`Greave{i}`,
				Vector3.new(0.56, 0.75, 0.7),
				CFrame.new(at, floor + 0.42, -0.14),
				STEEL,
				Enum.Material.Metal
			)
			box(
				ctx,
				`Sabaton{i}`,
				Vector3.new(0.6, 0.24, 1.1),
				CFrame.new(at, floor + 0.12, -0.18),
				shade(STEEL, -0.25),
				Enum.Material.Metal
			)
		elseif style == "moonboots" then
			box(
				ctx,
				`MoonBoot{i}`,
				Vector3.new(0.66, 0.5, 1.16),
				CFrame.new(at, floor + 0.25, -0.14),
				WHITE
			)
			box(
				ctx,
				`MoonStripe{i}`,
				Vector3.new(0.7, 0.12, 1.2),
				CFrame.new(at, floor + 0.34, -0.14),
				accent
			)
		else
			box(
				ctx,
				`Foot{i}`,
				Vector3.new(0.55, 0.3, 1.1),
				CFrame.new(at, floor + 0.15, -0.15),
				shade(main, -0.5)
			)
		end
	end
	return hips
end

-- The look for a roster character, or a plain grey one for a character that no longer exists.
function FigureArt.lookFor(character: string?): Look
	local found = if character ~= nil then Roster.byKey[character] else nil
	return if found then found.look else FigureArt.FALLBACK
end

FigureArt.FALLBACK = {
	skin = { 220, 220, 220 },
	hair = "none",
	hairRgb = { 150, 150, 150 },
	hat = "none",
	outfit = "plain",
	outfitRgb = { 170, 170, 170 },
	shoes = "plain",
	accent = { 120, 120, 120 },
} :: Look

return FigureArt
