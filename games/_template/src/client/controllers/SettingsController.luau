--!strict
-- SettingsController: the Settings modal (reduced motion, SFX / music volume) persisted
-- client-side as attributes on the LocalPlayer (`SetAttribute`), so every controller can read
-- them without a remote. Reduced motion defaults to the Roblox system preference
-- (GuiService.ReducedMotionEnabled) and Theme.setReducedMotion mirrors it for the UI kit.

local Players = game:GetService("Players")
local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Audio = require(ReplicatedStorage.PFS.Client.Audio)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)
local UI = require(ReplicatedStorage.PFS.UI.Components)

local SettingsController = {}

local ATTR_REDUCED_MOTION = "PFS_ReducedMotion"
local ATTR_SFX = "PFS_SfxVolume"
local ATTR_MUSIC = "PFS_MusicVolume"

local player = Players.LocalPlayer
local trove = Trove.new()
local modal: Frame? = nil
local screen: ScreenGui? = nil

local function systemReducedMotion(): boolean
	local ok, value = pcall(function()
		return GuiService.ReducedMotionEnabled
	end)
	return ok and value == true
end

function SettingsController.reducedMotion(): boolean
	local value = player:GetAttribute(ATTR_REDUCED_MOTION)
	if typeof(value) == "boolean" then
		return value
	end
	return systemReducedMotion()
end

function SettingsController.setReducedMotion(on: boolean)
	player:SetAttribute(ATTR_REDUCED_MOTION, on)
	Theme.setReducedMotion(on)
end

local function applyVolumes()
	local sfx = player:GetAttribute(ATTR_SFX)
	local music = player:GetAttribute(ATTR_MUSIC)
	Audio.setChannelVolume("sfx", if typeof(sfx) == "number" then sfx else 1)
	Audio.setChannelVolume("ui", if typeof(sfx) == "number" then sfx else 1)
	Audio.setChannelVolume("music", if typeof(music) == "number" then music else 0.5)
end

local function toggleRow(
	body: Instance,
	label: string,
	initial: boolean,
	onToggle: (boolean) -> ()
): TextButton
	local state = initial
	local button: TextButton? = nil
	local created, buttonTrove = UI.Button.new({
		text = `{label}: {if state then "ON" else "OFF"}`,
		variant = if state then "success" else "neutral",
		size = UDim2.new(1, 0, 0, 48),
		textSize = "md",
		onClick = function()
			state = not state
			if button then
				UI.Button.setText(button, `{label}: {if state then "ON" else "OFF"}`)
			end
			onToggle(state)
		end,
	})
	button = created
	trove:Add(buttonTrove)
	created.Parent = body
	return created
end

local function volumeRow(body: Instance, label: string, attr: string, default: number)
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 48)
	local current = player:GetAttribute(attr)
	local value = if typeof(current) == "number" then current else default
	local caption = Theme.label(`{label} {math.floor(value * 100)}%`, 16, Theme.fonts.bodyBold)
	caption.Size = UDim2.fromScale(0.5, 1)
	caption.AutomaticSize = Enum.AutomaticSize.None
	caption.Parent = row
	local function set(v: number)
		value = math.clamp(v, 0, 1)
		player:SetAttribute(attr, value)
		caption.Text = `{label} {math.floor(value * 100)}%`
		applyVolumes()
	end
	local minus, minusTrove = UI.Button.new({
		text = "-",
		variant = "neutral",
		size = UDim2.fromOffset(48, 44),
		onClick = function()
			set(value - 0.1)
		end,
	})
	trove:Add(minusTrove)
	minus.AnchorPoint = Vector2.new(1, 0.5)
	minus.Position = UDim2.new(1, -56, 0.5, 0)
	minus.Parent = row
	local plus, plusTrove = UI.Button.new({
		text = "+",
		variant = "neutral",
		size = UDim2.fromOffset(48, 44),
		onClick = function()
			set(value + 0.1)
		end,
	})
	trove:Add(plusTrove)
	plus.AnchorPoint = Vector2.new(1, 0.5)
	plus.Position = UDim2.fromScale(1, 0.5)
	plus.Parent = row
	row.Parent = body
end

local function build()
	local gui = Theme.screenGui("PFS_Settings", "modal")
	local root, modalTrove, body = UI.Modal.new({ title = "SETTINGS", width = 420, height = 320 })
	trove:Add(modalTrove)
	toggleRow(body, "Reduced motion", SettingsController.reducedMotion(), function(on)
		SettingsController.setReducedMotion(on)
	end)
	volumeRow(body, "SFX", ATTR_SFX, 1)
	volumeRow(body, "Music", ATTR_MUSIC, 0.5)
	root.Parent = gui
	gui.Parent = player:WaitForChild("PlayerGui")
	trove:Add(gui)
	modal = root
	screen = gui
end

function SettingsController.open()
	if modal then
		UI.Modal.open(modal)
	end
end

function SettingsController.Init()
	Theme.setReducedMotion(SettingsController.reducedMotion())
	applyVolumes()
	trove:Connect(GuiService:GetPropertyChangedSignal("ReducedMotionEnabled"), function()
		if player:GetAttribute(ATTR_REDUCED_MOTION) == nil then
			Theme.setReducedMotion(systemReducedMotion())
		end
	end)
end

function SettingsController.Start()
	build()
	if screen then
		screen.Enabled = true
	end
end

return SettingsController
