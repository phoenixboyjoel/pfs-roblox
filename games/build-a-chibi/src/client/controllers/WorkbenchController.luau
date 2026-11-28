--!strict
-- WorkbenchController: the mannequin on the HUD. A small panel under the currency pill with
-- one chip per slot (Head, Body, Legs) showing what is mounted, and the collection count.
-- Tapping a filled chip arms it ("REMOVE?"); a second tap within three seconds asks the server
-- to discard that part for a partial refund. Two taps, no hover, no hold: works on touch.
--
-- Everything shown comes from the 2 Hz `HUD_State` push (AssemblyService's state provider adds
-- `workbench`, `workbenchCount`, `indexCount`, `indexTotal`). The only intent sent is
-- `Assembly_Discard` with a slot name; the server decides what, if anything, comes off.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)
local Responsive = require(ReplicatedStorage.PFS.UI.Responsive)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local FigureRules = require(ReplicatedStorage.Game.Shared.FigureRules)
local HUDController = require(script.Parent.HUDController)

local WorkbenchController = {}

-- TODO(joel): placeholder copy for the panel.
local TITLE = "MANNEQUIN"
local COLLECTION = "COLLECTION"
local EMPTY = "empty"
local CONFIRM = "REMOVE?"
local SLOT_TEXT: { [string]: string } = { Head = "HEAD", Body = "BODY", Legs = "LEGS" }

local ARM_SECONDS = 3
-- Vertical room left for the currency pill above this panel.
local TOP_OFFSET = 116

type Chip = {
	button: TextButton,
	stroke: UIStroke,
	slotLabel: TextLabel,
	partLabel: TextLabel,
	filled: boolean,
	text: string,
	color: Color3,
}

local trove = Trove.new()
local chips: { [string]: Chip } = {}
local titleLabel: TextLabel? = nil
local collectionLabel: TextLabel? = nil
local armedSlot: string? = nil
local armedToken = 0

local function paint(slot: string)
	local chip = chips[slot]
	if chip == nil then
		return
	end
	if armedSlot == slot and chip.filled then
		chip.partLabel.Text = CONFIRM
		chip.partLabel.TextColor3 = Theme.palette.danger
		chip.stroke.Color = Theme.palette.danger
		return
	end
	chip.partLabel.Text = chip.text
	chip.partLabel.TextColor3 = if chip.filled then Theme.palette.text else Theme.palette.textMuted
	chip.stroke.Color = if chip.filled then chip.color else Theme.palette.stroke
end

local function disarm()
	local previous = armedSlot
	armedSlot = nil
	if previous ~= nil then
		paint(previous)
	end
end

local function onChip(slot: string)
	local chip = chips[slot]
	if chip == nil or not chip.filled then
		return
	end
	if armedSlot == slot then
		disarm()
		if ClientNet.debounce("assembly_discard", 0.5) then
			Theme.playSound("close")
			ClientNet.event("Assembly_Discard"):FireServer(slot)
		end
		return
	end
	disarm()
	armedSlot = slot
	armedToken += 1
	local token = armedToken
	Theme.playSound("click")
	paint(slot)
	task.delay(ARM_SECONDS, function()
		if armedToken == token and armedSlot == slot then
			disarm()
		end
	end)
end

local function apply(rawState: any)
	local state = rawState :: { [string]: any }
	local bench: { [string]: any } = if typeof(state.workbench) == "table"
		then state.workbench
		else {}
	local mounted = 0
	for _, slot in FigureRules.SLOTS do
		local chip = chips[slot]
		local entry = bench[slot]
		local def = if typeof(entry) == "table" and typeof(entry.key) == "string"
			then GameConfig.itemByKey[entry.key]
			else nil
		if chip ~= nil then
			chip.filled = def ~= nil
			if def ~= nil then
				mounted += 1
				chip.text = def.fragment or def.name
				chip.color = Theme.rarityColor(def.rarity)
			else
				chip.text = EMPTY
			end
			if not chip.filled and armedSlot == slot then
				armedSlot = nil
			end
			paint(slot)
		end
	end
	local title = titleLabel
	if title then
		title.Text = `{TITLE} {mounted}/{#FigureRules.SLOTS}`
	end
	local collection = collectionLabel
	if collection then
		local have = if typeof(state.indexCount) == "number" then state.indexCount else 0
		local total = if typeof(state.indexTotal) == "number" then state.indexTotal else 0
		collection.Text = `{COLLECTION} {have}/{total}`
	end
end

local function build()
	local screen = Theme.screenGui("PFS_Workbench", "hud")
	local root = Instance.new("Frame")
	root.Name = "Root"
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0
	Responsive.applySafeArea(root, Theme.spacing.md)
	root.Parent = screen

	local panel = Instance.new("Frame")
	panel.Name = "Workbench"
	panel.Position = UDim2.fromOffset(0, Responsive.scale(TOP_OFFSET))
	panel.AutomaticSize = Enum.AutomaticSize.XY
	panel.ClipsDescendants = true
	panel.ZIndex = Theme.layers.hud
	Theme.apply(panel, { radius = "md", raised = false, stroke = Theme.palette.stroke })
	Theme.padding(panel, "sm")
	panel.Parent = root

	local column = Instance.new("UIListLayout")
	column.FillDirection = Enum.FillDirection.Vertical
	column.SortOrder = Enum.SortOrder.LayoutOrder
	column.Padding = UDim.new(0, Theme.spacing.xs)
	column.Parent = panel

	local chipWidth = Responsive.scale(92)
	local chipHeight = math.max(Responsive.minHit(), Responsive.scale(50))
	local rowWidth = chipWidth * 3 + Theme.spacing.xs * 2

	local title = Theme.label(
		`{TITLE} 0/3`,
		Responsive.textSize("sm"),
		Theme.fonts.display,
		Theme.palette.warning
	)
	title.LayoutOrder = 1
	title.AutomaticSize = Enum.AutomaticSize.None
	title.Size = UDim2.fromOffset(rowWidth, Responsive.textSize("sm") + 6)
	title.ZIndex = Theme.layers.hud + 1
	title.Parent = panel
	titleLabel = title

	local row = Instance.new("Frame")
	row.Name = "Chips"
	row.LayoutOrder = 2
	row.BackgroundTransparency = 1
	row.BorderSizePixel = 0
	row.Size = UDim2.fromOffset(rowWidth, chipHeight)
	row.ZIndex = Theme.layers.hud + 1
	row.Parent = panel
	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Padding = UDim.new(0, Theme.spacing.xs)
	rowLayout.Parent = row

	for order, slot in FigureRules.SLOTS do
		local button = Instance.new("TextButton")
		button.Name = `Chip{slot}`
		button.LayoutOrder = order
		button.Size = UDim2.fromOffset(chipWidth, chipHeight)
		button.AutoButtonColor = false
		button.Text = ""
		button.ClipsDescendants = true
		button.ZIndex = Theme.layers.hud + 2
		button.BackgroundColor3 = Theme.palette.bgRaised
		button.BorderSizePixel = 0
		Theme.corner(button, "sm")
		local stroke = Theme.strokeFor(button, Theme.palette.stroke, Theme.stroke.normal)

		local slotLabel = Theme.label(
			SLOT_TEXT[slot] or string.upper(slot),
			Responsive.textSize("xs"),
			Theme.fonts.bodyBold,
			Theme.palette.textMuted
		)
		slotLabel.AutomaticSize = Enum.AutomaticSize.None
		slotLabel.Size = UDim2.new(1, -8, 0.45, 0)
		slotLabel.Position = UDim2.fromOffset(4, 2)
		slotLabel.TextXAlignment = Enum.TextXAlignment.Center
		slotLabel.ZIndex = Theme.layers.hud + 3
		slotLabel.Parent = button

		local partLabel = Theme.label(
			EMPTY,
			Responsive.textSize("xs"),
			Theme.fonts.bodyBold,
			Theme.palette.textMuted
		)
		partLabel.AutomaticSize = Enum.AutomaticSize.None
		partLabel.Size = UDim2.new(1, -8, 0.5, 0)
		partLabel.Position = UDim2.new(0, 4, 0.46, 0)
		partLabel.TextXAlignment = Enum.TextXAlignment.Center
		partLabel.ZIndex = Theme.layers.hud + 3
		partLabel.Parent = button

		chips[slot] = {
			button = button,
			stroke = stroke,
			slotLabel = slotLabel,
			partLabel = partLabel,
			filled = false,
			text = EMPTY,
			color = Theme.palette.stroke,
		}
		trove:Add(button.Activated:Connect(function()
			onChip(slot)
		end))
		button.Parent = row
	end

	local collection = Theme.label(
		`{COLLECTION} 0/0`,
		Responsive.textSize("xs"),
		Theme.fonts.bodyBold,
		Theme.palette.textMuted
	)
	collection.LayoutOrder = 3
	collection.AutomaticSize = Enum.AutomaticSize.None
	collection.Size = UDim2.fromOffset(rowWidth, Responsive.textSize("xs") + 6)
	collection.ZIndex = Theme.layers.hud + 1
	collection.Parent = panel
	collectionLabel = collection

	screen.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	trove:Add(screen)
end

function WorkbenchController.Init()
	build()
end

function WorkbenchController.Start()
	trove:Add(HUDController.onState(apply))
	local current = HUDController.state()
	if current then
		apply(current)
	end
end

return WorkbenchController
