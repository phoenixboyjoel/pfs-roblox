--!strict
-- Panel: rounded, stroked container with an optional title bar and close button. The body
-- is a ScrollingFrame with ClipsDescendants so content never bleeds past the chrome.
--
--   local root, trove, body = Panel.new({ title = "SHOP", size = UDim2.fromOffset(520, 420),
--       onClose = function() ... end })
--   -- parent children to `body` (a ScrollingFrame with a vertical list layout)

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)
local Button = require(script.Parent.Button)

local Panel = {}

export type Props = {
	title: string?,
	size: UDim2?,
	position: UDim2?,
	anchor: Vector2?,
	onClose: (() -> ())?,
	scrolling: boolean?, -- default true
	layer: Theme.Layer?, -- ZIndex base (default "panels")
	name: string?,
	listGap: Theme.SpaceKey?,
}

local TITLE_HEIGHT = 48

function Panel.new(props: Props): (Frame, Trove.Trove, ScrollingFrame)
	local trove = Trove.new()
	local layer: Theme.Layer = props.layer or "panels"
	local zBase = Theme.layers[layer]

	local root = Instance.new("Frame")
	root.Name = props.name or "Panel"
	root.Size = props.size or UDim2.fromOffset(Responsive.scale(480), Responsive.scale(360))
	root.Position = props.position or UDim2.fromScale(0.5, 0.5)
	root.AnchorPoint = props.anchor or Vector2.new(0.5, 0.5)
	root.ClipsDescendants = true
	root.ZIndex = zBase
	Theme.apply(root, { radius = "lg", raised = false, stroke = Theme.palette.stroke })
	Theme.shadowFor(root)

	local hasTitle = props.title ~= nil or props.onClose ~= nil
	local titleHeight = if hasTitle then Responsive.scale(TITLE_HEIGHT) else 0

	if hasTitle then
		local bar = Instance.new("Frame")
		bar.Name = "TitleBar"
		bar.Size = UDim2.new(1, 0, 0, titleHeight)
		bar.BackgroundColor3 = Theme.palette.bgRaised
		bar.BorderSizePixel = 0
		bar.ZIndex = zBase + 1
		Theme.corner(bar, "lg")
		Theme.gradient(bar, 0.1)

		-- Square off the bottom corners of the bar so it reads as a strip, not a pill.
		local fill = Instance.new("Frame")
		fill.Name = "Fill"
		fill.AnchorPoint = Vector2.new(0, 1)
		fill.Position = UDim2.fromScale(0, 1)
		fill.Size = UDim2.new(1, 0, 0, Theme.radius.lg)
		fill.BackgroundColor3 = Theme.palette.bgRaised
		fill.BorderSizePixel = 0
		fill.ZIndex = zBase + 1
		fill.Parent = bar

		local title = Theme.label(
			props.title or "",
			Responsive.textSize("lg"),
			Theme.fonts.display,
			Theme.palette.text
		)
		title.Name = "Title"
		title.AutomaticSize = Enum.AutomaticSize.None
		title.Size = UDim2.new(1, -(titleHeight + Theme.spacing.lg * 2), 1, 0)
		title.Position = UDim2.fromOffset(Theme.spacing.lg, 0)
		title.ZIndex = zBase + 2
		title.Parent = bar

		if props.onClose then
			local closeButton = Button.new({
				text = "X",
				variant = "danger",
				textSize = "md",
				size = UDim2.fromOffset(Responsive.minHit(), Responsive.minHit()),
				sound = "close",
				onClick = props.onClose,
				name = "Close",
			})
			trove:Add(closeButton)
			closeButton.AnchorPoint = Vector2.new(1, 0.5)
			closeButton.Position = UDim2.new(1, -Theme.spacing.sm, 0.5, 0)
			closeButton.ZIndex = zBase + 3
			closeButton.Parent = bar
			root:SetAttribute("HasClose", true)
		end
		bar.Parent = root
	end

	local body = Instance.new("ScrollingFrame")
	body.Name = "Body"
	body.Position = UDim2.fromOffset(0, titleHeight)
	body.Size = UDim2.new(1, 0, 1, -titleHeight)
	body.BackgroundTransparency = 1
	body.BorderSizePixel = 0
	body.ClipsDescendants = true
	body.ZIndex = zBase + 1
	body.ScrollingEnabled = props.scrolling ~= false
	body.ScrollingDirection = Enum.ScrollingDirection.Y
	body.AutomaticCanvasSize = Enum.AutomaticSize.Y
	body.CanvasSize = UDim2.new(0, 0, 0, 0)
	body.ScrollBarThickness = if Responsive.isTouch() then 0 else 6
	body.ScrollBarImageColor3 = Theme.palette.stroke
	body.ElasticBehavior = Enum.ElasticBehavior.WhenScrollable
	body.VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar
	body.Selectable = false
	Theme.padding(body, "lg", "md")
	local layout = Theme.list(body, Enum.FillDirection.Vertical, props.listGap or "sm")
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Top
	body.Parent = root

	trove:Add(root)
	return root, trove, body
end

-- Slide/scale in (reduced motion: snap). Call after parenting.
function Panel.show(root: Frame)
	root.Visible = true
	if Theme.reducedMotion() then
		return
	end
	local existing = root:FindFirstChildOfClass("UIScale")
	local scale: UIScale
	if existing then
		scale = existing
	else
		scale = Instance.new("UIScale")
		scale.Parent = root
	end
	scale.Scale = 0.92
	Theme.tween(scale, Theme.tweens.pop, { Scale = 1 })
end

function Panel.hide(root: Frame)
	root.Visible = false
end

return Panel
