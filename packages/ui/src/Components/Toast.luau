--!strict
-- Toast: a queue of short notifications stacked bottom-centre (above the action bar), max 3
-- visible, slide-in, auto-dismiss. One Toast host per ScreenGui; the game's ToastController
-- owns it and every service's "announce" lands here.
--
--   local host, trove = Toast.new({ parent = screenGui })
--   Toast.push(host, { text = "Restock in 10s", kind = "info", seconds = 3 })

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)

local Toast = {}

export type Kind = "info" | "success" | "danger" | "warning" | "rarity"

export type Message = {
	text: string,
	kind: Kind?,
	seconds: number?,
	color: Color3?, -- used for kind = "rarity"
	sound: string?,
}

export type Props = {
	parent: Instance?,
	maxVisible: number?,
	bottomOffset: number?, -- px above the safe-area bottom (default: clears the action bar)
	name: string?,
}

local DEFAULT_SECONDS = 3
local DEFAULT_MAX = 3
local MAX_QUEUE = 12
local DEFAULT_BOTTOM = 96

type State = {
	queue: { Message },
	visible: number,
	maxVisible: number,
	serial: number,
}

local states: { [Instance]: State } = {}

local function colorFor(message: Message): Color3
	local kind: Kind = message.kind or "info"
	if kind == "success" then
		return Theme.palette.success
	elseif kind == "danger" then
		return Theme.palette.danger
	elseif kind == "warning" then
		return Theme.palette.warning
	elseif kind == "rarity" then
		return message.color or Theme.palette.accent
	end
	return Theme.palette.accent
end

local function soundFor(message: Message): string
	if message.sound then
		return message.sound
	end
	local kind: Kind = message.kind or "info"
	if kind == "danger" then
		return "error"
	elseif kind == "success" then
		return "notify"
	end
	return "notify"
end

local function build(host: Frame, message: Message)
	local state = states[host]
	if state == nil then
		return
	end
	local color = colorFor(message)
	local width = math.min(Responsive.scale(420), math.floor(Responsive.viewport().X * 0.9))

	local card = Instance.new("Frame")
	card.Name = "Toast"
	card.Size = UDim2.fromOffset(width, Responsive.scale(52))
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.ClipsDescendants = true
	card.ZIndex = Theme.layers.toast
	state.serial += 1
	card.LayoutOrder = state.serial
	Theme.apply(card, { radius = "md", raised = true, stroke = color })
	Theme.padding(card, "lg", "sm")

	local label = Theme.label(message.text, Responsive.textSize("sm"), Theme.fonts.bodyBold)
	label.AutomaticSize = Enum.AutomaticSize.Y
	label.Size = UDim2.new(1, 0, 0, Responsive.textSize("sm") + 4)
	label.TextWrapped = true
	label.TextTruncate = Enum.TextTruncate.None
	label.TextXAlignment = Enum.TextXAlignment.Center
	label.ZIndex = Theme.layers.toast + 1
	label.Parent = card

	local accentBar = Instance.new("Frame")
	accentBar.Name = "Accent"
	accentBar.Size = UDim2.new(0, 4, 1, 0)
	accentBar.Position = UDim2.fromOffset(-Theme.spacing.lg, -Theme.spacing.sm)
	accentBar.BackgroundColor3 = color
	accentBar.BorderSizePixel = 0
	accentBar.ZIndex = Theme.layers.toast + 1
	accentBar.Parent = card

	state.visible += 1
	card.Parent = host
	Theme.playSound(soundFor(message))

	if not Theme.reducedMotion() then
		local scale = Instance.new("UIScale")
		scale.Scale = 0.85
		scale.Parent = card
		card.BackgroundTransparency = 1
		Theme.tween(scale, Theme.tweens.pop, { Scale = 1 })
		Theme.tween(card, Theme.tweens.fast, { BackgroundTransparency = 0 })
	end

	task.delay(message.seconds or DEFAULT_SECONDS, function()
		if card.Parent == nil then
			return
		end
		local function finish()
			card:Destroy()
			local s = states[host]
			if s then
				s.visible = math.max(0, s.visible - 1)
				local nextMessage = table.remove(s.queue, 1)
				if nextMessage then
					build(host, nextMessage)
				end
			end
		end
		if Theme.reducedMotion() then
			finish()
			return
		end
		local tween = Theme.tween(card, Theme.tweens.slide, { BackgroundTransparency = 1 })
		Theme.tween(label, Theme.tweens.slide, { TextTransparency = 1 })
		if tween then
			tween.Completed:Once(finish)
		else
			finish()
		end
	end)
end

function Toast.new(props: Props): (Frame, Trove.Trove)
	local trove = Trove.new()
	local host = Instance.new("Frame")
	host.Name = props.name or "Toasts"
	host.AnchorPoint = Vector2.new(0.5, 1)
	host.BackgroundTransparency = 1
	host.BorderSizePixel = 0
	host.ZIndex = Theme.layers.toast
	host.Size = UDim2.fromScale(1, 0)
	host.AutomaticSize = Enum.AutomaticSize.Y

	local layout =
		Theme.list(host, Enum.FillDirection.Vertical, "sm", Enum.HorizontalAlignment.Center)
	layout.VerticalAlignment = Enum.VerticalAlignment.Bottom

	local function place()
		local insets = Responsive.safeInsets()
		host.Position = UDim2.new(
			0.5,
			0,
			1,
			-(insets.bottom + (props.bottomOffset or Responsive.scale(DEFAULT_BOTTOM)))
		)
	end
	place()
	trove:Add(Responsive.onChanged(function()
		place()
	end))

	states[host] =
		{ queue = {}, visible = 0, maxVisible = props.maxVisible or DEFAULT_MAX, serial = 0 }
	trove:Add(function()
		states[host] = nil
	end)
	trove:Add(host)
	if props.parent then
		host.Parent = props.parent
	end
	return host, trove
end

-- Queue a message. Drops the oldest queued item past MAX_QUEUE so a spammy server never
-- builds an unbounded backlog on the client.
function Toast.push(host: Frame, message: Message)
	local state = states[host]
	if state == nil then
		return
	end
	if typeof(message.text) ~= "string" or #message.text == 0 then
		return
	end
	if state.visible < state.maxVisible then
		build(host, message)
		return
	end
	table.insert(state.queue, message)
	while #state.queue > MAX_QUEUE do
		table.remove(state.queue, 1)
	end
end

function Toast.clear(host: Frame)
	local state = states[host]
	if state then
		table.clear(state.queue)
	end
	for _, child in host:GetChildren() do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end
	if state then
		state.visible = 0
	end
end

return Toast
