--!strict
-- IconLabel: a glyph tile + text row (stat lines, menu rows, list items). The glyph is text
-- so no image assets are needed; pass `image` (rbxassetid) to use an ImageLabel instead.
--
--   local root, trove = IconLabel.new({ icon = "⚡", text = "Income 1.2K/s" })
--   IconLabel.setText(root, "Income 2.4K/s")

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)

local IconLabel = {}

export type Props = {
	icon: string?,
	image: string?,
	text: string,
	color: Color3?, -- glyph tile color
	textColor: Color3?,
	textSize: Theme.SizeKey?,
	font: Font?,
	width: number?,
	layer: Theme.Layer?,
	layoutOrder: number?,
	name: string?,
}

function IconLabel.new(props: Props): (Frame, Trove.Trove)
	local trove = Trove.new()
	local layer: Theme.Layer = props.layer or "panels"
	local zBase = Theme.layers[layer]
	local size = Responsive.textSize((props.textSize or "sm") :: Theme.SizeKey)
	local tile = size + 12

	local root = Instance.new("Frame")
	root.Name = props.name or "IconLabel"
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0
	root.Size = UDim2.new(if props.width then 0 else 1, props.width or 0, 0, tile)
	root.ZIndex = zBase
	root.LayoutOrder = props.layoutOrder or 0

	local tileFrame: GuiObject
	if props.image then
		local image = Instance.new("ImageLabel")
		image.Image = props.image
		image.BackgroundTransparency = 1
		image.ImageColor3 = props.color or Theme.palette.text
		image.ScaleType = Enum.ScaleType.Fit
		tileFrame = image
	else
		local frame = Instance.new("Frame")
		frame.BackgroundColor3 = props.color or Theme.palette.bgRaised
		frame.BorderSizePixel = 0
		Theme.corner(frame, "sm")
		local glyph = Theme.label(
			props.icon or "•",
			math.floor(tile * 0.6),
			Theme.fonts.display,
			Theme.contrastText(props.color or Theme.palette.bgRaised)
		)
		glyph.Name = "Glyph"
		glyph.AutomaticSize = Enum.AutomaticSize.None
		glyph.Size = UDim2.fromScale(1, 1)
		glyph.TextXAlignment = Enum.TextXAlignment.Center
		glyph.ZIndex = zBase + 2
		glyph.Parent = frame
		tileFrame = frame
	end
	tileFrame.Name = "Tile"
	tileFrame.Size = UDim2.fromOffset(tile, tile)
	tileFrame.ZIndex = zBase + 1
	tileFrame.Parent = root

	local label = Theme.label(
		props.text,
		size,
		props.font or Theme.fonts.bodyBold,
		props.textColor or Theme.palette.text
	)
	label.Name = "Text"
	label.AutomaticSize = Enum.AutomaticSize.None
	label.Position = UDim2.fromOffset(tile + Theme.spacing.sm, 0)
	label.Size = UDim2.new(1, -(tile + Theme.spacing.sm), 1, 0)
	label.ZIndex = zBase + 1
	label.Parent = root

	trove:Add(root)
	return root, trove
end

function IconLabel.setText(root: Frame, text: string)
	local label = root:FindFirstChild("Text")
	if label and label:IsA("TextLabel") then
		label.Text = text
	end
end

function IconLabel.setColor(root: Frame, color: Color3)
	local tile = root:FindFirstChild("Tile")
	if tile and tile:IsA("Frame") then
		tile.BackgroundColor3 = color
		local glyph = tile:FindFirstChild("Glyph")
		if glyph and glyph:IsA("TextLabel") then
			glyph.TextColor3 = Theme.contrastText(color)
		end
	elseif tile and tile:IsA("ImageLabel") then
		tile.ImageColor3 = color
	end
end

return IconLabel
