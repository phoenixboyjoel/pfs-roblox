--!strict
-- CurrencyPill: icon + abbreviated amount, pops on change (Fun Moment Beat 1 "Big Number
-- Popup": scale 0 -> 1.2 -> 1 over 0.18 s plus a drifting delta label). Display font, xl size
-- (>= 36 for currency counters, Forge QC axis B).
--
--   local root, trove = CurrencyPill.new({ icon = "$", name = "Coins" })
--   CurrencyPill.set(root, 12345)            -- pops when the value grows
--   CurrencyPill.setSub(root, "+1.2K/s")     -- secondary line (income/sec)

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Format = require(Shared.Format)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)

local CurrencyPill = {}

export type Props = {
	icon: string?, -- glyph or short text (default "$")
	name: string?, -- caption, e.g. "Coins"
	color: Color3?, -- default Theme.palette.currency
	textSize: Theme.SizeKey?, -- default "xl"
	layer: Theme.Layer?,
	width: number?,
}

type State = { value: number, color: Color3, amount: TextLabel, scale: UIScale, zBase: number }

local states: { [Instance]: State } = {}

local function popDelta(root: Frame, delta: number, color: Color3, zBase: number)
	if Theme.reducedMotion() or math.abs(delta) < 1 then
		return
	end
	local label = Theme.label(
		(if delta > 0 then "+" else "-") .. Format.abbrev(math.abs(delta)),
		Responsive.textSize("md"),
		Theme.fonts.display,
		color
	)
	label.Name = "Delta"
	label.AutomaticSize = Enum.AutomaticSize.None
	label.Size = UDim2.new(1, 0, 0, Responsive.textSize("md") + 4)
	label.AnchorPoint = Vector2.new(0.5, 0)
	label.Position = UDim2.new(0.5, 0, 1, 2)
	label.TextXAlignment = Enum.TextXAlignment.Center
	label.ZIndex = zBase + 2
	label.Parent = root
	local tween =
		Theme.tween(label, TweenInfo.new(0.7, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Position = UDim2.new(0.5, 0, 1, 28),
			TextTransparency = 1,
		})
	if tween then
		tween.Completed:Once(function()
			label:Destroy()
		end)
	else
		label:Destroy()
	end
end

function CurrencyPill.new(props: Props): (Frame, Trove.Trove)
	local trove = Trove.new()
	local layer: Theme.Layer = props.layer or "hud"
	local zBase = Theme.layers[layer]
	local color = props.color or Theme.palette.currency
	local amountSize = Responsive.textSize((props.textSize or "xl") :: Theme.SizeKey)
	local subSize = Responsive.textSize("xs")

	local root = Instance.new("Frame")
	root.Name = "CurrencyPill"
	root.Size = UDim2.fromOffset(props.width or Responsive.scale(220), amountSize + subSize + 16)
	root.ZIndex = zBase
	Theme.apply(root, { radius = "pill", raised = true, stroke = color })

	local scale = Instance.new("UIScale")
	scale.Scale = 1
	scale.Parent = root

	local iconSize = amountSize + 8
	local icon = Instance.new("Frame")
	icon.Name = "Icon"
	icon.Size = UDim2.fromOffset(iconSize, iconSize)
	icon.Position = UDim2.new(0, Theme.spacing.sm, 0.5, 0)
	icon.AnchorPoint = Vector2.new(0, 0.5)
	icon.BackgroundColor3 = color
	icon.BorderSizePixel = 0
	icon.ZIndex = zBase + 1
	Theme.corner(icon, "pill")
	Theme.gradient(icon, 0.25)
	local glyph = Theme.label(
		props.icon or "$",
		math.floor(iconSize * 0.6),
		Theme.fonts.display,
		Theme.contrastText(color)
	)
	glyph.AutomaticSize = Enum.AutomaticSize.None
	glyph.Size = UDim2.fromScale(1, 1)
	glyph.TextXAlignment = Enum.TextXAlignment.Center
	glyph.ZIndex = zBase + 2
	glyph.Parent = icon
	icon.Parent = root

	local textLeft = Theme.spacing.sm + iconSize + Theme.spacing.sm
	local amount = Theme.label("0", amountSize, Theme.fonts.display, Theme.palette.text)
	amount.Name = "Amount"
	amount.AutomaticSize = Enum.AutomaticSize.None
	amount.Size = UDim2.new(1, -(textLeft + Theme.spacing.md), 0, amountSize + 4)
	amount.Position = UDim2.fromOffset(textLeft, 6)
	amount.ZIndex = zBase + 1
	amount.Parent = root

	local sub =
		Theme.label(props.name or "", subSize, Theme.fonts.bodyBold, Theme.palette.textMuted)
	sub.Name = "Sub"
	sub.AutomaticSize = Enum.AutomaticSize.None
	sub.Size = UDim2.new(1, -(textLeft + Theme.spacing.md), 0, subSize + 2)
	sub.Position = UDim2.fromOffset(textLeft, amountSize + 8)
	sub.ZIndex = zBase + 1
	sub.Parent = root

	states[root] = { value = 0, color = color, amount = amount, scale = scale, zBase = zBase }
	trove:Add(function()
		states[root] = nil
	end)
	trove:Add(root)
	return root, trove
end

-- Sets the amount; pops when it grows, shows a drifting delta either way.
function CurrencyPill.set(root: Frame, value: number, silent: boolean?)
	local state = states[root]
	if state == nil then
		return
	end
	local previous = state.value
	state.value = value
	state.amount.Text = Format.abbrev(value)
	if silent or value == previous then
		return
	end
	local delta = value - previous
	if delta > 0 then
		if not Theme.reducedMotion() then
			state.scale.Scale = 1.12
			Theme.tween(state.scale, Theme.tweens.pop, { Scale = 1 })
		end
	end
	popDelta(root, delta, if delta > 0 then state.color else Theme.palette.danger, state.zBase)
end

function CurrencyPill.setSub(root: Frame, text: string)
	local sub = root:FindFirstChild("Sub")
	if sub and sub:IsA("TextLabel") then
		sub.Text = text
	end
end

function CurrencyPill.value(root: Frame): number
	local state = states[root]
	return if state then state.value else 0
end

return CurrencyPill
