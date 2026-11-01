--!strict
-- Theme: the one table of visual tokens every PFS prototype draws from. Warm, saturated and
-- deliberately not the default cyan/magenta sludge (trend-prototype skill, "anti-slop tells").
--
--   deep navy surfaces, cream text, one orange accent, one green for success, one red for danger,
--   gold for currency; rarity and mutation colors delegate to core (Rarity.color / Mutations.color)
--   so the HUD never drifts from the roll tables.
--
-- Only Roblox built-in fonts (`Font.fromEnum`) are used: FredokaOne for display numbers and
-- titles, the Gotham family for body copy. Text is ALWAYS sized explicitly (TextScaled = false)
-- from `Theme.sizes`; mixing TextScaled and TextSize is what produced the overflow bugs in the
-- CaptureClash import, so components never set TextScaled.
--
-- Safe to require on the server (plot nameplates): nothing here touches client-only services.

local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Rarity = require(Shared.Rarity)
local Mutations = require(Shared.Mutations)

local Theme = {}

export type Palette = {
	bg: Color3,
	bgRaised: Color3,
	bgSunken: Color3,
	stroke: Color3,
	strokeStrong: Color3,
	text: Color3,
	textMuted: Color3,
	textOnAccent: Color3,
	accent: Color3,
	accentHover: Color3,
	accentPressed: Color3,
	success: Color3,
	successPressed: Color3,
	danger: Color3,
	dangerPressed: Color3,
	warning: Color3,
	currency: Color3,
	backdrop: Color3,
	disabled: Color3,
	disabledText: Color3,
}

export type SizeKey = "xs" | "sm" | "md" | "lg" | "xl"
export type SpaceKey = "xs" | "sm" | "md" | "lg" | "xl"
export type RadiusKey = "sm" | "md" | "lg" | "pill"
export type Layer = "world" | "hud" | "panels" | "modal" | "toast"

Theme.palette = {
	bg = Color3.fromRGB(27, 34, 56),
	bgRaised = Color3.fromRGB(37, 46, 74),
	bgSunken = Color3.fromRGB(19, 24, 40),
	stroke = Color3.fromRGB(70, 82, 120),
	strokeStrong = Color3.fromRGB(255, 244, 222),
	text = Color3.fromRGB(255, 244, 222),
	textMuted = Color3.fromRGB(178, 186, 210),
	textOnAccent = Color3.fromRGB(32, 20, 10),
	accent = Color3.fromRGB(255, 138, 61),
	accentHover = Color3.fromRGB(255, 160, 96),
	accentPressed = Color3.fromRGB(224, 110, 40),
	success = Color3.fromRGB(92, 203, 107),
	successPressed = Color3.fromRGB(66, 168, 80),
	danger = Color3.fromRGB(255, 92, 92),
	dangerPressed = Color3.fromRGB(214, 64, 64),
	warning = Color3.fromRGB(255, 201, 77),
	currency = Color3.fromRGB(255, 201, 77),
	backdrop = Color3.fromRGB(8, 10, 18),
	disabled = Color3.fromRGB(70, 76, 96),
	disabledText = Color3.fromRGB(150, 156, 176),
} :: Palette

-- Display for numbers/titles, body for everything else. Built-in fonts only (A-4 asset rules).
Theme.fonts = {
	display = Font.fromEnum(Enum.Font.FredokaOne),
	body = Font.fromEnum(Enum.Font.GothamMedium),
	bodyBold = Font.fromEnum(Enum.Font.GothamBold),
	bodyBlack = Font.fromEnum(Enum.Font.GothamBlack),
}

-- Forge QC axis B floors: >= 14 readable, >= 18 primary CTA, >= 36 currency counter.
Theme.sizes = {
	xs = 14,
	sm = 16,
	md = 18,
	lg = 24,
	xl = 36,
}

Theme.spacing = {
	xs = 4,
	sm = 8,
	md = 12,
	lg = 16,
	xl = 24,
}

Theme.radius = {
	sm = 8,
	md = 12,
	lg = 18,
	pill = 999,
}

Theme.stroke = {
	thin = 1.5,
	normal = 2,
	bold = 3,
}

Theme.shadow = {
	offset = UDim2.fromOffset(0, 3),
	transparency = 0.55,
	blur = UDim.new(0, 10),
}

-- ZIndex ladder (ARCHITECTURE: 0 world, 10 hud, 20 panels, 30 modal, 40 toast). Each layer is
-- also the ScreenGui DisplayOrder so separate ScreenGuis stack the same way.
Theme.layers = {
	world = 0,
	hud = 10,
	panels = 20,
	modal = 30,
	toast = 40,
}

-- Minimum touch target on the smaller axis (Forge QC axis B).
Theme.minHit = 44

Theme.tweens = {
	fast = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
	press = TweenInfo.new(0.08, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
	release = TweenInfo.new(0.16, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
	pop = TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
	slide = TweenInfo.new(0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
	pulse = TweenInfo.new(0.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
}

local reducedMotion = false
local soundHook: ((key: string) -> ())? = nil

-- Reduced-motion flag (Settings controller). When on, components skip decorative tweens and
-- pulses and snap to their final state. Shake/FOV punches are halved by the game's VFX.
function Theme.reducedMotion(): boolean
	return reducedMotion
end

function Theme.setReducedMotion(value: boolean)
	reducedMotion = value
end

-- The game's client Bootstrap wires `Audio.play` here so every Button click plays the same SFX.
function Theme.setSoundHook(fn: ((key: string) -> ())?)
	soundHook = fn
end

function Theme.playSound(key: string)
	local hook = soundHook
	if hook ~= nil then
		local ok, err = pcall(function()
			hook(key)
		end)
		if not ok then
			warn(`[PFS][Theme] sound hook failed: {tostring(err)}`)
		end
	end
end

-- Tween helper that honors reduced motion: snaps instantly instead of animating.
function Theme.tween(object: Instance, info: TweenInfo, props: { [string]: any }): Tween?
	if reducedMotion then
		for key, value in props do
			(object :: any)[key] = value
		end
		return nil
	end
	local tween = TweenService:Create(object, info, props)
	tween:Play()
	return tween
end

-- Rarity / mutation colors come from core so UI and odds tables never disagree.
function Theme.rarityColor(name: string): Color3
	return Rarity.color(name)
end

function Theme.mutationColor(name: string): Color3
	return Mutations.color(name)
end

-- Readable text color for a background (cream on dark, ink on bright).
function Theme.contrastText(background: Color3): Color3
	local r, g, b = background.R, background.G, background.B
	local luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
	return if luminance > 0.6 then Theme.palette.textOnAccent else Theme.palette.text
end

function Theme.corner(parent: Instance, radius: RadiusKey?): UICorner
	local key: RadiusKey = radius or "md"
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, Theme.radius[key])
	corner.Parent = parent
	return corner
end

function Theme.strokeFor(parent: Instance, color: Color3?, thickness: number?): UIStroke
	local stroke = Instance.new("UIStroke")
	stroke.Color = color or Theme.palette.stroke
	stroke.Thickness = thickness or Theme.stroke.normal
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.LineJoinMode = Enum.LineJoinMode.Round
	stroke.Parent = parent
	return stroke
end

function Theme.padding(parent: Instance, all: SpaceKey?, vertical: SpaceKey?): UIPadding
	local hKey: SpaceKey = all or "md"
	local vKey: SpaceKey = vertical or all or "md"
	local h = Theme.spacing[hKey]
	local v = Theme.spacing[vKey]
	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, h)
	padding.PaddingRight = UDim.new(0, h)
	padding.PaddingTop = UDim.new(0, v)
	padding.PaddingBottom = UDim.new(0, v)
	padding.Parent = parent
	return padding
end

function Theme.list(
	parent: Instance,
	direction: Enum.FillDirection?,
	gap: SpaceKey?,
	align: Enum.HorizontalAlignment?
): UIListLayout
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = direction or Enum.FillDirection.Vertical
	local gapKey: SpaceKey = gap or "sm"
	layout.Padding = UDim.new(0, Theme.spacing[gapKey])
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.HorizontalAlignment = align or Enum.HorizontalAlignment.Left
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Parent = parent
	return layout
end

-- Subtle vertical gradient so panels read as "chunky rounded panel with gradient + stroke".
function Theme.gradient(parent: Instance, strength: number?): UIGradient
	local s = math.clamp(strength or 0.12, 0, 1)
	local gradient = Instance.new("UIGradient")
	gradient.Rotation = 90
	gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.new(1, 1, 1)),
		ColorSequenceKeypoint.new(1, Color3.new(1 - s, 1 - s, 1 - s)),
	})
	gradient.Parent = parent
	return gradient
end

-- Drop shadow; UIShadow is a 2026 instance so it is created under pcall and skipped if absent.
function Theme.shadowFor(parent: Instance): Instance?
	local ok, shadow = pcall(function()
		local s: any = Instance.new("UIShadow")
		s.Color = Theme.palette.backdrop
		s.Transparency = Theme.shadow.transparency
		s.Offset = Theme.shadow.offset
		s.BlurRadius = Theme.shadow.blur
		s.Parent = parent
		return s
	end)
	return if ok then shadow else nil
end

-- Applies the standard panel chrome (corner, stroke, gradient, background) to any GuiObject.
export type ApplyOpts = { radius: RadiusKey?, raised: boolean?, stroke: Color3? }

function Theme.apply(gui: GuiObject, opts: ApplyOpts?)
	local o: ApplyOpts = opts or {}
	gui.BackgroundColor3 = if o.raised then Theme.palette.bgRaised else Theme.palette.bg
	gui.BorderSizePixel = 0
	Theme.corner(gui, o.radius)
	Theme.strokeFor(gui, o.stroke, Theme.stroke.normal)
	Theme.gradient(gui)
	return gui
end

-- A plain, correctly configured TextLabel: explicit size, built-in font, never TextScaled.
function Theme.label(text: string, size: number, font: Font?, color: Color3?): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.BorderSizePixel = 0
	label.Text = text
	label.TextSize = size
	label.TextScaled = false
	label.TextWrapped = false
	label.TextTruncate = Enum.TextTruncate.AtEnd
	label.FontFace = font or Theme.fonts.body
	label.TextColor3 = color or Theme.palette.text
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Center
	label.Size = UDim2.new(1, 0, 0, size + 6)
	label.AutomaticSize = Enum.AutomaticSize.X
	return label
end

-- ScreenGui factory with the house settings: IgnoreGuiInset (components pad with
-- Responsive.safeInsets), Sibling ZIndex, DisplayOrder from the layer ladder.
function Theme.screenGui(name: string, layer: Layer): ScreenGui
	local screen = Instance.new("ScreenGui")
	screen.Name = name
	screen.IgnoreGuiInset = true
	screen.ResetOnSpawn = false
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.DisplayOrder = Theme.layers[layer]
	screen.ScreenInsets = Enum.ScreenInsets.None
	return screen
end

return Theme
