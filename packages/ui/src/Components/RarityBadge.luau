--!strict
-- RarityBadge: small pill showing a rarity tier (and optionally a mutation) in the tier color
-- from core Rarity/Mutations so the shop, reveal and nameplates agree.
--
--   local root, trove = RarityBadge.new({ rarity = "Epic", mutation = "Gold" })
--   RarityBadge.set(root, "Legendary", "Rainbow")

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Mutations = require(Shared.Mutations)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)

local RarityBadge = {}

export type Props = {
	rarity: string,
	mutation: string?,
	textSize: Theme.SizeKey?,
	layer: Theme.Layer?,
	layoutOrder: number?,
}

local function textFor(rarity: string, mutation: string?): string
	if mutation ~= nil and mutation ~= Mutations.NONE then
		return `{mutation} {rarity}`
	end
	return rarity
end

function RarityBadge.new(props: Props): (Frame, Trove.Trove)
	local trove = Trove.new()
	local layer: Theme.Layer = props.layer or "panels"
	local zBase = Theme.layers[layer]
	local size = Responsive.textSize((props.textSize or "xs") :: Theme.SizeKey)
	local color = Theme.rarityColor(props.rarity)

	local root = Instance.new("Frame")
	root.Name = "RarityBadge"
	root.Size = UDim2.fromOffset(0, size + 10)
	root.AutomaticSize = Enum.AutomaticSize.X
	root.BackgroundColor3 = color
	root.BorderSizePixel = 0
	root.ZIndex = zBase + 1
	root.LayoutOrder = props.layoutOrder or 0
	Theme.corner(root, "pill")
	Theme.strokeFor(root, Theme.palette.backdrop, Theme.stroke.thin)
	Theme.padding(root, "sm", "xs")

	local label = Theme.label(
		textFor(props.rarity, props.mutation),
		size,
		Theme.fonts.bodyBlack,
		Theme.contrastText(color)
	)
	label.Name = "Label"
	label.Size = UDim2.fromScale(0, 1)
	label.AutomaticSize = Enum.AutomaticSize.X
	label.ZIndex = zBase + 2
	label.Parent = root

	-- Mutation stripe on the left edge in the mutation color.
	local stripe = Instance.new("Frame")
	stripe.Name = "Mutation"
	stripe.Size = UDim2.new(0, 4, 1, 0)
	stripe.Position = UDim2.fromOffset(-Theme.spacing.sm, -Theme.spacing.xs)
	stripe.BorderSizePixel = 0
	stripe.ZIndex = zBase + 2
	stripe.Visible = props.mutation ~= nil and props.mutation ~= Mutations.NONE
	stripe.BackgroundColor3 = Theme.mutationColor(props.mutation or Mutations.NONE)
	stripe.Parent = root

	trove:Add(root)
	return root, trove
end

function RarityBadge.set(root: Frame, rarity: string, mutation: string?)
	local color = Theme.rarityColor(rarity)
	root.BackgroundColor3 = color
	local label = root:FindFirstChild("Label")
	if label and label:IsA("TextLabel") then
		label.Text = textFor(rarity, mutation)
		label.TextColor3 = Theme.contrastText(color)
	end
	local stripe = root:FindFirstChild("Mutation")
	if stripe and stripe:IsA("Frame") then
		local has = mutation ~= nil and mutation ~= Mutations.NONE
		stripe.Visible = has
		stripe.BackgroundColor3 = Theme.mutationColor(mutation or Mutations.NONE)
	end
end

return RarityBadge
