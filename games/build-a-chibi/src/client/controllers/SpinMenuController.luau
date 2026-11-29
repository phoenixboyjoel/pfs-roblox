--!strict
-- SpinMenuController: fits BloxBase's Spin Wheel menu (StarterGui.SpinWheelGui, mounted from
-- vendor/bloxbase-spinwheel) into this game's screen. The menu has no backdrop of its own, so
-- while it is open the HUD and the mannequin panel are hidden, and it sits on the modal layer
-- so nothing of ours draws over it. All the wheel's own behaviour stays in its own script.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Trove = require(ReplicatedStorage.PFS.Shared.Trove)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)

local SpinMenuController = {}

local GUI_NAME = "SpinWheelGui"
-- Screens of ours that would show through the open menu.
local HIDE_WHILE_OPEN = { "PFS_HUD", "PFS_Workbench" }
local WAIT_SECONDS = 20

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

function SpinMenuController.Start()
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
