--!strict
-- SpinMenuController: fits BloxBase's Spin Wheel menu (StarterGui.SpinWheelGui, mounted from
-- vendor/bloxbase-spinwheel) into this game's screen. The menu has no backdrop of its own, so
-- while it is open the HUD and the mannequin panel are hidden, and it sits on the modal layer
-- so nothing of ours draws over it. All the wheel's own behaviour stays in its own script.
-- The menu also makes its own Sound objects (SoundService.SpinTick and so on); their volume is
-- set here from GameConfig.audio and the player's SFX setting, which the menu knows nothing of.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Trove = require(ReplicatedStorage.PFS.Shared.Trove)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)

local SpinMenuController = {}

local GUI_NAME = "SpinWheelGui"
-- Screens of ours that would show through the open menu.
local HIDE_WHILE_OPEN = { "PFS_HUD", "PFS_Workbench" }
local WAIT_SECONDS = 20
-- Same attribute SettingsController writes.
local ATTR_SFX = "PFS_SfxVolume"
-- The menu's Sound name -> our GameConfig.audio key.
local MENU_SOUNDS: { [string]: string } = {
	SpinTick = "spin_tick",
	SpinWin = "spin_win",
	SpinJackpot = "spin_jackpot",
	SpinError = "error",
}

local trove = Trove.new()

local function setOthers(playerGui: Instance, visible: boolean)
	for _, name in HIDE_WHILE_OPEN do
		local screen = playerGui:FindFirstChild(name)
		if screen and screen:IsA("ScreenGui") then
			screen.Enabled = visible
		end
	end
end

local function bind(playerGui: Instance, gui: ScreenGui)
	gui.DisplayOrder = Theme.layers.modal
	local menu = gui:WaitForChild("SpinMenu", WAIT_SECONDS)
	if menu == nil or not menu:IsA("GuiObject") then
		return
	end
	local function sync()
		setOthers(playerGui, not menu.Visible)
	end
	trove:Add(menu:GetPropertyChangedSignal("Visible"):Connect(sync))
	-- The gui keeps itself across respawns (ResetOnSpawn is off). If it is ever removed, do
	-- not leave the HUD hidden behind a menu that no longer exists.
	trove:Add(gui.AncestryChanged:Connect(function()
		if gui.Parent == nil then
			setOthers(playerGui, true)
		end
	end))
	sync()
end

local function setVolume(sound: Instance)
	local key = MENU_SOUNDS[sound.Name]
	if key == nil or not sound:IsA("Sound") then
		return
	end
	local def = ((GameConfig.audio :: any) :: { [string]: { volume: number? } })[key]
	local sfx = Players.LocalPlayer:GetAttribute(ATTR_SFX)
	local scale = if typeof(sfx) == "number" then math.clamp(sfx, 0, 1) else 1
	sound.Volume = (if def and def.volume then def.volume else 0.5) * scale
end

local function setVolumes()
	for _, child in SoundService:GetChildren() do
		setVolume(child)
	end
end

function SpinMenuController.Start()
	trove:Add(SoundService.ChildAdded:Connect(setVolume))
	trove:Add(Players.LocalPlayer:GetAttributeChangedSignal(ATTR_SFX):Connect(setVolumes))
	setVolumes()
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	trove:Add(playerGui.ChildAdded:Connect(function(child: Instance)
		if child.Name == GUI_NAME and child:IsA("ScreenGui") then
			task.spawn(bind, playerGui, child)
		end
	end))
	local existing = playerGui:FindFirstChild(GUI_NAME)
	if existing and existing:IsA("ScreenGui") then
		task.spawn(bind, playerGui, existing)
	end
end

return SpinMenuController
