--!strict
-- Modal: dimmed backdrop + centered Panel, focus trap for gamepad (selection moves to the first
-- selectable inside and is restored on close), Esc / gamepad B closes, tap on the backdrop
-- closes. Scales down on phones (< 660 px short edge) so it never overflows the viewport.
--
--   local root, trove, body = Modal.new({ title = "SHOP", onClose = fn })
--   root.Parent = screenGui (layer "modal")
--   Modal.open(root) / Modal.close(root)

local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)
local Panel = require(script.Parent.Panel)

local Modal = {}

export type Props = {
	title: string?,
	width: number?, -- desired px (clamped to viewport)
	height: number?,
	onClose: (() -> ())?,
	onOpen: (() -> ())?,
	name: string?,
	listGap: Theme.SpaceKey?,
}

type State = {
	previousSelection: GuiObject?,
	onClose: (() -> ())?,
	onOpen: (() -> ())?,
	panel: Frame,
	fit: () -> (),
}

local states: { [Instance]: State } = {}
local openCount = 0

local function firstSelectable(root: Instance): GuiObject?
	for _, descendant in root:GetDescendants() do
		if descendant:IsA("GuiObject") and descendant.Selectable and descendant.Visible then
			return descendant
		end
	end
	return nil
end

function Modal.isAnyOpen(): boolean
	return openCount > 0
end

function Modal.new(props: Props): (Frame, Trove.Trove, ScrollingFrame)
	local trove = Trove.new()
	local zBase = Theme.layers.modal

	local root = Instance.new("Frame")
	root.Name = props.name or "Modal"
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundColor3 = Theme.palette.backdrop
	root.BackgroundTransparency = 0.45
	root.BorderSizePixel = 0
	root.ZIndex = zBase
	root.Visible = false
	root.Active = true

	-- Backdrop tap closes; the panel sits above and swallows its own input.
	local backdrop = Instance.new("TextButton")
	backdrop.Name = "Backdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.BackgroundTransparency = 1
	backdrop.Text = ""
	backdrop.AutoButtonColor = false
	backdrop.Selectable = false
	backdrop.ZIndex = zBase
	backdrop.Parent = root

	local function close()
		Modal.close(root)
	end

	local panel, panelTrove, body = Panel.new({
		title = props.title,
		onClose = close,
		layer = "modal",
		name = "ModalPanel",
		listGap = props.listGap,
	})
	trove:Add(panelTrove)
	panel.ZIndex = zBase + 1
	panel.Active = true
	panel.Parent = root

	local function fit()
		local view = Responsive.viewport()
		local insets = Responsive.safeInsets()
		local availW = view.X - insets.left - insets.right - Theme.spacing.lg * 2
		local availH = view.Y - insets.top - insets.bottom - Theme.spacing.lg * 2
		local w = math.min(props.width or Responsive.scale(560), availW)
		local h = math.min(props.height or Responsive.scale(440), availH)
		if Responsive.isPhone() then
			w = availW
			h = math.min(h, availH)
		end
		panel.Size = UDim2.fromOffset(math.max(200, w), math.max(160, h))
	end
	-- Size follows the viewport, not just the device class: built at join, the camera can still
	-- report ~0×0 and the panel stuck at its 200×160 floor (2026-11-01 playtest, T4). Open re-fits.
	fit()
	trove:Add(Responsive.onResize(function()
		fit()
	end))
	trove:Add(Responsive.onChanged(function()
		fit()
	end))

	trove:Connect(backdrop.Activated, close)
	trove:Connect(UserInputService.InputBegan, function(input: InputObject, processed: boolean)
		if not root.Visible or processed then
			return
		end
		if input.KeyCode == Enum.KeyCode.Escape or input.KeyCode == Enum.KeyCode.ButtonB then
			close()
		end
	end)

	states[root] = {
		previousSelection = nil,
		onClose = props.onClose,
		onOpen = props.onOpen,
		panel = panel,
		fit = fit,
	}
	trove:Add(function()
		if root.Visible then
			openCount = math.max(0, openCount - 1)
		end
		states[root] = nil
	end)
	trove:Add(root)
	return root, trove, body
end

function Modal.open(root: Frame)
	local state = states[root]
	if state == nil or root.Visible then
		return
	end
	state.fit()
	root.Visible = true
	openCount += 1
	Theme.playSound("open")
	Panel.show(state.panel)
	if Theme.reducedMotion() then
		root.BackgroundTransparency = 0.45
	else
		root.BackgroundTransparency = 1
		Theme.tween(root, Theme.tweens.fast, { BackgroundTransparency = 0.45 })
	end
	-- Focus trap: remember the current gamepad selection and move it inside.
	local okSel, selected = pcall(function()
		return GuiService.SelectedObject
	end)
	state.previousSelection = if okSel then selected else nil
	local target = firstSelectable(state.panel)
	if target then
		pcall(function()
			GuiService.SelectedObject = target
		end)
	end
	if state.onOpen then
		task.spawn(state.onOpen)
	end
end

function Modal.close(root: Frame)
	local state = states[root]
	if state == nil or not root.Visible then
		return
	end
	root.Visible = false
	openCount = math.max(0, openCount - 1)
	pcall(function()
		local previous = state.previousSelection
		if previous ~= nil and previous.Parent ~= nil and previous.Visible then
			GuiService.SelectedObject = previous
		elseif
			GuiService.SelectedObject ~= nil and GuiService.SelectedObject:IsDescendantOf(root)
		then
			GuiService.SelectedObject = nil
		end
	end)
	state.previousSelection = nil
	if state.onClose then
		task.spawn(state.onClose)
	end
end

function Modal.toggle(root: Frame)
	if root.Visible then
		Modal.close(root)
	else
		Modal.open(root)
	end
end

return Modal
