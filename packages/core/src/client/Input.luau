--!strict
-- Input: one "primary action" across touch tap, mouse click and gamepad A, plus device-class
-- detection so HUD layouts and hit targets can adapt. Controllers subscribe rather than
-- binding their own ContextActionService actions, so there is exactly one binding and one
-- place to gate it (e.g. while a modal is open).
--
--   Input.onPrimary(function(origin: Vector2?) ... end)   -- fires on press (Begin)
--   Input.deviceClass() -> "phone" | "tablet" | "desktop" | "console"
--   Input.onDeviceClassChanged(fn)
--   Input.setPrimaryEnabled(false)                         -- while a modal is open
--
-- Taps that land on a GUI button are ignored (Roblox sets `gameProcessedEvent`), so a
-- "primary" tap is always a world tap, never a double-fire with a UI button.

local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local ContextActionService = game:GetService("ContextActionService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Signal = require(Shared.Signal)
local Types = require(Shared.Types)

local Input = {}

local PRIMARY_ACTION = "PFS_Primary"
local PHONE_MAX_SHORT_EDGE = 660 -- matches Responsive.class()
local TABLET_MAX_SHORT_EDGE = 1024

export type DeviceClass = Types.DeviceClass
export type InputMode = "touch" | "mouse" | "gamepad"

local primarySignal = Signal.new() :: Signal.Signal<Vector2?>
local primaryReleasedSignal = Signal.new() :: Signal.Signal<Vector2?>
local deviceClassSignal = Signal.new() :: Signal.Signal<DeviceClass>
local inputModeSignal = Signal.new() :: Signal.Signal<InputMode>

local primaryEnabled = true
local started = false
local currentClass: DeviceClass? = nil
local currentMode: InputMode? = nil

local function viewport(): Vector2
	local camera = Workspace.CurrentCamera
	if camera then
		return camera.ViewportSize
	end
	return Vector2.new(1280, 720)
end

-- Console first (ten-foot UI), then touch devices sized by their short edge, else desktop.
local function computeDeviceClass(): DeviceClass
	if GuiService:IsTenFootInterface() then
		return "console"
	end
	if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then
		local size = viewport()
		local shortEdge = math.min(size.X, size.Y)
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
	return "desktop"
end

local function modeFor(inputType: Enum.UserInputType): InputMode?
	if inputType == Enum.UserInputType.Touch then
		return "touch"
	elseif
		inputType == Enum.UserInputType.Gamepad1
		or inputType == Enum.UserInputType.Gamepad2
		or inputType == Enum.UserInputType.Gamepad3
		or inputType == Enum.UserInputType.Gamepad4
	then
		return "gamepad"
	elseif
		inputType == Enum.UserInputType.MouseButton1
		or inputType == Enum.UserInputType.MouseMovement
		or inputType == Enum.UserInputType.Keyboard
	then
		return "mouse"
	end
	return nil
end

local function refreshDeviceClass()
	local class: DeviceClass = computeDeviceClass()
	if class ~= currentClass then
		currentClass = class
		deviceClassSignal:Fire(class)
	end
end

function Input.deviceClass(): DeviceClass
	if not currentClass then
		currentClass = computeDeviceClass()
	end
	return currentClass :: DeviceClass
end

function Input.isTouch(): boolean
	local class = Input.deviceClass()
	return class == "phone" or class == "tablet"
end

function Input.isConsole(): boolean
	return Input.deviceClass() == "console"
end

-- The most recent input mode, which is what icons/prompts should follow (a laptop with a
-- touchscreen is "touch" while the player taps and "mouse" while they click).
function Input.inputMode(): InputMode
	if not currentMode then
		currentMode = modeFor(UserInputService:GetLastInputType())
			or (if Input.isTouch() then "touch" else "mouse")
	end
	return currentMode :: InputMode
end

function Input.onPrimary(fn: (origin: Vector2?) -> ()): Signal.Connection
	return primarySignal:Connect(fn)
end

function Input.onPrimaryReleased(fn: (origin: Vector2?) -> ()): Signal.Connection
	return primaryReleasedSignal:Connect(fn)
end

function Input.onDeviceClassChanged(fn: (class: DeviceClass) -> ()): Signal.Connection
	return deviceClassSignal:Connect(fn)
end

function Input.onInputModeChanged(fn: (mode: InputMode) -> ()): Signal.Connection
	return inputModeSignal:Connect(fn)
end

-- Gate the primary action (modals, cutscenes, loading). Default on.
function Input.setPrimaryEnabled(enabled: boolean)
	primaryEnabled = enabled
end

function Input.isPrimaryEnabled(): boolean
	return primaryEnabled
end

local function onPrimaryAction(
	_actionName: string,
	state: Enum.UserInputState,
	inputObject: InputObject
): Enum.ContextActionResult
	if not primaryEnabled then
		return Enum.ContextActionResult.Pass
	end
	local origin: Vector2? = nil
	local inputType = inputObject.UserInputType
	if inputType == Enum.UserInputType.Touch or inputType == Enum.UserInputType.MouseButton1 then
		local position = inputObject.Position
		origin = Vector2.new(position.X, position.Y)
	end
	if state == Enum.UserInputState.Begin then
		primarySignal:Fire(origin)
	elseif state == Enum.UserInputState.End or state == Enum.UserInputState.Cancel then
		primaryReleasedSignal:Fire(origin)
	end
	-- Pass so the default camera/character controls still see the input.
	return Enum.ContextActionResult.Pass
end

function Input.Init()
	-- Nothing to wire; present for the Init/Start lifecycle.
end

function Input.Start()
	if started then
		return
	end
	started = true

	ContextActionService:BindAction(
		PRIMARY_ACTION,
		onPrimaryAction,
		false,
		Enum.UserInputType.MouseButton1,
		Enum.UserInputType.Touch,
		Enum.KeyCode.ButtonA
	)

	refreshDeviceClass()
	UserInputService.LastInputTypeChanged:Connect(function(inputType)
		local mode: InputMode? = modeFor(inputType)
		if mode and mode ~= currentMode then
			currentMode = mode
			inputModeSignal:Fire(mode)
		end
		refreshDeviceClass()
	end)
	local camera = Workspace.CurrentCamera
	if camera then
		camera:GetPropertyChangedSignal("ViewportSize"):Connect(refreshDeviceClass)
	end
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
		local newCamera = Workspace.CurrentCamera
		if newCamera then
			newCamera:GetPropertyChangedSignal("ViewportSize"):Connect(refreshDeviceClass)
			refreshDeviceClass()
		end
	end)
end

function Input.Stop()
	if not started then
		return
	end
	started = false
	ContextActionService:UnbindAction(PRIMARY_ACTION)
end

return Input
