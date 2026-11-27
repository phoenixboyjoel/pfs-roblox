--!strict
-- TutorialController: NO tutorial. One goal + threat banner for 6 seconds on first spawn
-- (RoWatcher onboarding research: open with a goal and a threat, pay out inside a minute):
--   "Buy a Critter -> it earns Coins -> lock your base before someone steals it"
-- Dismiss early with any tap/click/A. Shown once per session; a settings toggle is not needed.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Input = require(ReplicatedStorage.PFS.Client.Input)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)
local Responsive = require(ReplicatedStorage.PFS.UI.Responsive)
local UI = require(ReplicatedStorage.PFS.UI.Components)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)

local TutorialController = {}

local BANNER_SECONDS = 6

local trove = Trove.new()
local shown = false

local function show()
	if shown then
		return
	end
	shown = true
	local theme = GameConfig.theme
	local gui = Theme.screenGui("PFS_GoalBanner", "panels")
	local root = Instance.new("Frame")
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundTransparency = 1
	Responsive.applySafeArea(root, Theme.spacing.md)

	local panel, panelTrove, body = UI.Panel.new({
		size = UDim2.fromOffset(math.min(Responsive.scale(560), Responsive.viewport().X - 32), 0),
		position = UDim2.new(0.5, 0, 0, Responsive.scale(96)),
		anchor = Vector2.new(0.5, 0),
		scrolling = false,
		layer = "panels",
		name = "GoalBanner",
	})
	trove:Add(panelTrove)
	panel.AutomaticSize = Enum.AutomaticSize.Y
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.Size = UDim2.fromScale(1, 0)

	local title = Theme.label(
		"YOUR GOAL",
		Responsive.textSize("md"),
		Theme.fonts.display,
		Theme.palette.accent
	)
	title.Size = UDim2.new(1, 0, 0, Responsive.textSize("md") + 6)
	title.AutomaticSize = Enum.AutomaticSize.None
	title.TextXAlignment = Enum.TextXAlignment.Center
	title.ZIndex = Theme.layers.panels + 2
	title.Parent = body

	local goal = Theme.label(
		-- TODO(joel): placeholder copy for the first-minute goal.
		`Buy a head, a body and legs at the {theme.spawnerName} → your {theme.creatureNoun} earns {theme.currencyName} every second`,
		Responsive.textSize("md"),
		Theme.fonts.bodyBold,
		Theme.palette.text
	)
	goal.TextWrapped = true
	goal.TextTruncate = Enum.TextTruncate.None
	goal.Size = UDim2.fromScale(1, 0)
	goal.AutomaticSize = Enum.AutomaticSize.Y
	goal.TextXAlignment = Enum.TextXAlignment.Center
	goal.ZIndex = Theme.layers.panels + 2
	goal.Parent = body

	local threat = Theme.label(
		`LOCK your {theme.baseNoun} before someone steals it. Steal theirs when it's open.`,
		Responsive.textSize("md"),
		Theme.fonts.bodyBold,
		Theme.palette.danger
	)
	threat.TextWrapped = true
	threat.TextTruncate = Enum.TextTruncate.None
	threat.Size = UDim2.fromScale(1, 0)
	threat.AutomaticSize = Enum.AutomaticSize.Y
	threat.TextXAlignment = Enum.TextXAlignment.Center
	threat.ZIndex = Theme.layers.panels + 2
	threat.Parent = body

	local hint = Theme.label(
		"tap anywhere to dismiss",
		Responsive.textSize("xs"),
		Theme.fonts.body,
		Theme.palette.textMuted
	)
	hint.Size = UDim2.new(1, 0, 0, Responsive.textSize("xs") + 4)
	hint.AutomaticSize = Enum.AutomaticSize.None
	hint.TextXAlignment = Enum.TextXAlignment.Center
	hint.ZIndex = Theme.layers.panels + 2
	hint.Parent = body

	panel.Parent = root
	root.Parent = gui
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	UI.Panel.show(panel)

	local dismissed = false
	local function dismiss()
		if dismissed then
			return
		end
		dismissed = true
		if Theme.reducedMotion() then
			gui:Destroy()
			return
		end
		local tween = Theme.tween(
			panel,
			Theme.tweens.slide,
			{ Position = UDim2.new(0.5, 0, 0, -panel.AbsoluteSize.Y - 40) }
		)
		if tween then
			tween.Completed:Once(function()
				gui:Destroy()
			end)
		else
			gui:Destroy()
		end
	end
	local connection = Input.onPrimary(function()
		dismiss()
	end)
	task.delay(BANNER_SECONDS, function()
		connection:Disconnect()
		dismiss()
	end)
end

function TutorialController.Init()
	-- Nothing to wire; present for the Init/Start lifecycle.
end

function TutorialController.Start()
	local player = Players.LocalPlayer
	if player.Character then
		task.delay(1, show)
	else
		trove:Connect(player.CharacterAdded, function()
			task.delay(1, show)
		end)
	end
end

return TutorialController
