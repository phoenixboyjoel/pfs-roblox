--!strict
-- ProgressBar: a stroked track with a tinted fill and an optional centered label. Used for
-- rebirth progress, lock cooldown and carry speed. Fill is tweened (snap under reduced motion).
--
--   local root, trove = ProgressBar.new({ color = Theme.palette.success, width = 240 })
--   ProgressBar.set(root, 0.42, "42%")

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)

local ProgressBar = {}

export type Props = {
	color: Color3?,
	width: number?,
	height: number?,
	label: string?,
	layer: Theme.Layer?,
	layoutOrder: number?,
	name: string?,
}

function ProgressBar.new(props: Props): (Frame, Trove.Trove)
	local trove = Trove.new()
	local layer: Theme.Layer = props.layer or "hud"
	local zBase = Theme.layers[layer]
	local height = props.height or math.max(Responsive.textSize("xs") + 8, 22)

	local root = Instance.new("Frame")
	root.Name = props.name or "ProgressBar"
	root.Size = UDim2.fromOffset(props.width or Responsive.scale(220), height)
	root.BackgroundColor3 = Theme.palette.bgSunken
	root.BorderSizePixel = 0
	root.ClipsDescendants = true
	root.ZIndex = zBase
	root.LayoutOrder = props.layoutOrder or 0
	Theme.corner(root, "pill")
	Theme.strokeFor(root, Theme.palette.stroke, Theme.stroke.thin)

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = props.color or Theme.palette.accent
	fill.BorderSizePixel = 0
	fill.ZIndex = zBase + 1
	Theme.corner(fill, "pill")
	Theme.gradient(fill, 0.2)
	fill.Parent = root

	local label = Theme.label(
		props.label or "",
		Responsive.textSize("xs"),
		Theme.fonts.bodyBlack,
		Theme.palette.text
	)
	label.Name = "Label"
	label.AutomaticSize = Enum.AutomaticSize.None
	label.Size = UDim2.fromScale(1, 1)
	label.TextXAlignment = Enum.TextXAlignment.Center
	label.ZIndex = zBase + 2
	label.Parent = root

	trove:Add(root)
	return root, trove
end

function ProgressBar.set(root: Frame, fraction: number, text: string?)
	local fill = root:FindFirstChild("Fill")
	if fill and fill:IsA("Frame") then
		local f = math.clamp(if fraction ~= fraction then 0 else fraction, 0, 1)
		Theme.tween(fill, Theme.tweens.slide, { Size = UDim2.fromScale(f, 1) })
	end
	if text ~= nil then
		local label = root:FindFirstChild("Label")
		if label and label:IsA("TextLabel") then
			label.Text = text
		end
	end
end

function ProgressBar.setColor(root: Frame, color: Color3)
	local fill = root:FindFirstChild("Fill")
	if fill and fill:IsA("Frame") then
		fill.BackgroundColor3 = color
	end
end

return ProgressBar
