--!strict
-- Responsive: device class, scale and safe-area insets for every component.
--
--   Responsive.class() -> "phone" | "tablet" | "desktop" | "console"
--     console = GuiService:IsTenFootInterface(); phone = touch + short edge < 660 px;
--     tablet = touch + short edge < 1100 px; everything else desktop.
--   Responsive.scale(px)       px scaled for the current class (phone 0.85 … console 1.25)
--   Responsive.safeInsets()    { top, bottom, left, right } in pixels: GuiService:GetGuiInset
--                              plus a 5% console safe area, plus a touch bottom gutter
--   Responsive.onChanged(fn)   fires with the new class whenever the viewport or input changes
--                              the device CLASS (not on every resize)
--   Responsive.onResize(fn)    fires with the viewport size on every size change (size-based
--                              layout such as Modal.fit; the camera starts near 0×0 on join)
--   Responsive.minHit()        44 px (Forge QC axis B)
--   Responsive.textSize(key)   Theme size clamped per class (never below 14)
--   Responsive.isTenFoot()
--
-- Pure reads; nothing is created until `onChanged` or `onResize` is first called (one
-- ViewportSize connection, shared).

local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Signal = require(Shared.Signal)
local Types = require(Shared.Types)
local Theme = require(script.Parent.Theme)

local Responsive = {}

export type DeviceClass = Types.DeviceClass
export type Insets = { top: number, bottom: number, left: number, right: number }

local PHONE_MAX_SHORT_EDGE = 660
local TABLET_MAX_SHORT_EDGE = 1100
local CONSOLE_SAFE_FRACTION = 0.05
local TOUCH_BOTTOM_GUTTER = 8

local SCALE_BY_CLASS: { [DeviceClass]: number } = {
	phone = 0.85,
	tablet = 1,
	desktop = 1,
	console = 1.25,
}

-- Per-class minimum text sizes: phones get the floor, consoles are read from a couch.
local TEXT_FLOOR: { [DeviceClass]: number } = {
	phone = 14,
	tablet = 14,
	desktop = 14,
	console = 18,
}

local changed = Signal.new() :: Signal.Signal<DeviceClass>
local resized = Signal.new() :: Signal.Signal<Vector2>
local current: DeviceClass? = nil
local wired = false

local function viewport(): Vector2
	local camera = Workspace.CurrentCamera
	if camera then
		return camera.ViewportSize
	end
	return Vector2.new(1280, 720)
end

local function compute(): DeviceClass
	local tenFootOk, tenFoot = pcall(function()
		return GuiService:IsTenFootInterface()
	end)
	if tenFootOk and tenFoot then
		return "console"
	end
	local size = viewport()
	local shortEdge = math.min(size.X, size.Y)
	if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then
		if shortEdge < PHONE_MAX_SHORT_EDGE then
			return "phone"
		elseif shortEdge < TABLET_MAX_SHORT_EDGE then
			return "tablet"
		end
		return "tablet"
	end
	if
		UserInputService.GamepadEnabled
		and not UserInputService.KeyboardEnabled
		and not UserInputService.MouseEnabled
	then
		return "console"
	end
	-- A narrow desktop window still needs phone-style layout (Forge: modals scale < 660 px).
	if shortEdge < PHONE_MAX_SHORT_EDGE and UserInputService.TouchEnabled then
		return "phone"
	end
	return "desktop"
end

local function refresh()
	local class: DeviceClass = compute()
	if class ~= current then
		current = class
		changed:Fire(class)
	end
end

local function onViewport()
	-- Class first: onResize callbacks run immediately and read Responsive.class().
	refresh()
	resized:Fire(viewport())
end

local function wire()
	if wired then
		return
	end
	wired = true
	local camera = Workspace.CurrentCamera
	if camera then
		camera:GetPropertyChangedSignal("ViewportSize"):Connect(onViewport)
	end
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
		local cam = Workspace.CurrentCamera
		if cam then
			cam:GetPropertyChangedSignal("ViewportSize"):Connect(onViewport)
		end
		onViewport()
	end)
	UserInputService.LastInputTypeChanged:Connect(refresh)
end

function Responsive.class(): DeviceClass
	if current == nil then
		current = compute()
	end
	return current :: DeviceClass
end

function Responsive.isTenFoot(): boolean
	return Responsive.class() == "console"
end

function Responsive.isTouch(): boolean
	local class = Responsive.class()
	return class == "phone" or class == "tablet"
end

function Responsive.isPhone(): boolean
	return Responsive.class() == "phone"
end

function Responsive.viewport(): Vector2
	return viewport()
end

-- Pixel value scaled for the device class. Hit targets never scale below minHit.
function Responsive.scale(px: number): number
	return math.floor(px * SCALE_BY_CLASS[Responsive.class()] + 0.5)
end

function Responsive.minHit(): number
	return Theme.minHit
end

-- Theme text size for `key`, scaled per class and clamped to the class floor.
function Responsive.textSize(key: Theme.SizeKey): number
	local base: number = Theme.sizes[key]
	local scaled = math.floor(base * SCALE_BY_CLASS[Responsive.class()] + 0.5)
	return math.max(TEXT_FLOOR[Responsive.class()], scaled)
end

-- Insets to pad a ScreenGui that has IgnoreGuiInset = true. GetGuiInset covers the top bar
-- (and bottom on some devices); consoles add a 5% TV-safe margin on every edge; touch adds a
-- small bottom gutter so the action bar clears the home indicator.
function Responsive.safeInsets(): Insets
	local topLeft, bottomRight = Vector2.zero, Vector2.zero
	local ok, a, b = pcall(function()
		return GuiService:GetGuiInset()
	end)
	if ok and typeof(a) == "Vector2" and typeof(b) == "Vector2" then
		topLeft, bottomRight = a, b
	end
	local insets: Insets = {
		top = topLeft.Y,
		left = topLeft.X,
		bottom = bottomRight.Y,
		right = bottomRight.X,
	}
	local class = Responsive.class()
	if class == "console" then
		local size = viewport()
		local safeX = math.floor(size.X * CONSOLE_SAFE_FRACTION)
		local safeY = math.floor(size.Y * CONSOLE_SAFE_FRACTION)
		insets.top = math.max(insets.top, safeY)
		insets.bottom = math.max(insets.bottom, safeY)
		insets.left = math.max(insets.left, safeX)
		insets.right = math.max(insets.right, safeX)
	elseif class == "phone" or class == "tablet" then
		insets.bottom = math.max(insets.bottom, TOUCH_BOTTOM_GUTTER)
	end
	return insets
end

-- Applies safeInsets as UIPadding on a root frame (re-applied on change via the returned fn).
function Responsive.applySafeArea(root: GuiObject, extra: number?): () -> ()
	local padding = Instance.new("UIPadding")
	padding.Name = "SafeArea"
	local function apply()
		local insets = Responsive.safeInsets()
		local e = extra or 0
		padding.PaddingTop = UDim.new(0, insets.top + e)
		padding.PaddingBottom = UDim.new(0, insets.bottom + e)
		padding.PaddingLeft = UDim.new(0, insets.left + e)
		padding.PaddingRight = UDim.new(0, insets.right + e)
	end
	apply()
	padding.Parent = root
	return apply
end

-- Fires `fn(class)` on every device-class change; also fires once immediately so a layout can
-- be built from the current class in one code path. Returns the connection.
function Responsive.onChanged(fn: (class: DeviceClass) -> ()): Signal.Connection
	wire()
	local connection = changed:Connect(fn)
	task.defer(fn, Responsive.class())
	return connection
end

-- Fires `fn(viewport)` on every viewport size change (window resize, rotation, the camera's
-- first real size after join), plus once deferred. Returns the connection.
function Responsive.onResize(fn: (viewport: Vector2) -> ()): Signal.Connection
	wire()
	local connection = resized:Connect(fn)
	task.defer(function()
		fn(viewport())
	end)
	return connection
end

-- Responsive column count for grids (ShopGrid): 1 on phone, 2 on tablet, 3 on desktop/console.
function Responsive.columns(): number
	local class = Responsive.class()
	if class == "phone" then
		return 1
	elseif class == "tablet" then
		return 2
	end
	return 3
end

return Responsive
