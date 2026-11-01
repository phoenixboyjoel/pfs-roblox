--!strict
-- Countdown: mm:ss label bound to a replicated `endsAt` (server time) through
-- Appointment.fromEndsAt. Turns red and pulses under 10 s (Fun Moment Beat 4, "Lock Expiry
-- Alarm"); shows `idleText` when there is no active countdown.
--
--   local root, trove = Countdown.new({ label = "LOCK", idleText = "OPEN" })
--   Countdown.setEndsAt(root, endsAt)       -- 0 / nil clears
--   Countdown.onExpired(root, fn)           -- fires once per countdown

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Appointment = require(Shared.Appointment)
local Format = require(Shared.Format)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)

local Countdown = {}

export type Props = {
	label: string?, -- small caption above the digits
	idleText: string?, -- shown when no countdown (default "--:--")
	alarmSeconds: number?, -- default 10
	size: UDim2?,
	textSize: Theme.SizeKey?,
	layer: Theme.Layer?,
	name: string?,
	color: Color3?,
}

type State = {
	endsAt: number,
	expiredFired: boolean,
	expiredFns: { () -> () },
	alarmSeconds: number,
	idleText: string,
	baseColor: Color3,
	alarmTween: Tween?,
	digits: TextLabel,
}

local states: { [Instance]: State } = {}

local function render(state: State)
	if state.endsAt <= 0 then
		state.digits.Text = state.idleText
		state.digits.TextColor3 = state.baseColor
		return
	end
	local remaining = Appointment.remainingUntil(state.endsAt)
	state.digits.Text = Format.clock(remaining)
	if remaining <= state.alarmSeconds and remaining > 0 then
		state.digits.TextColor3 = Theme.palette.danger
		if state.alarmTween == nil and not Theme.reducedMotion() then
			state.alarmTween =
				Theme.tween(state.digits, Theme.tweens.pulse, { TextTransparency = 0.45 })
		end
	else
		state.digits.TextColor3 = state.baseColor
		if state.alarmTween then
			state.alarmTween:Cancel()
			state.alarmTween = nil
			state.digits.TextTransparency = 0
		end
	end
	if remaining <= 0 and not state.expiredFired then
		state.expiredFired = true
		state.digits.Text = state.idleText
		for _, fn in state.expiredFns do
			task.spawn(fn)
		end
	end
end

function Countdown.new(props: Props): (Frame, Trove.Trove)
	local trove = Trove.new()
	local layer: Theme.Layer = props.layer or "hud"
	local zBase = Theme.layers[layer]
	local digitSize = Responsive.textSize((props.textSize or "lg") :: Theme.SizeKey)
	local captionSize = Responsive.textSize("xs")

	local root = Instance.new("Frame")
	root.Name = props.name or "Countdown"
	root.Size = props.size or UDim2.fromOffset(Responsive.scale(132), digitSize + captionSize + 14)
	root.ZIndex = zBase
	root.ClipsDescendants = true
	Theme.apply(root, { radius = "md", raised = true })
	Theme.padding(root, "md", "xs")

	local caption =
		Theme.label(props.label or "", captionSize, Theme.fonts.bodyBold, Theme.palette.textMuted)
	caption.Name = "Caption"
	caption.AutomaticSize = Enum.AutomaticSize.None
	caption.Size = UDim2.new(1, 0, 0, captionSize + 2)
	caption.TextXAlignment = Enum.TextXAlignment.Center
	caption.ZIndex = zBase + 1
	caption.Visible = props.label ~= nil
	caption.Parent = root

	local digits = Theme.label(
		props.idleText or "--:--",
		digitSize,
		Theme.fonts.display,
		props.color or Theme.palette.text
	)
	digits.Name = "Digits"
	digits.AutomaticSize = Enum.AutomaticSize.None
	digits.Size = UDim2.new(1, 0, 0, digitSize + 4)
	digits.Position = UDim2.fromOffset(0, if props.label ~= nil then captionSize + 4 else 0)
	digits.TextXAlignment = Enum.TextXAlignment.Center
	digits.ZIndex = zBase + 1
	digits.Parent = root

	local state: State = {
		endsAt = 0,
		expiredFired = true,
		expiredFns = {},
		alarmSeconds = props.alarmSeconds or 10,
		idleText = props.idleText or "--:--",
		baseColor = props.color or Theme.palette.text,
		alarmTween = nil,
		digits = digits,
	}
	states[root] = state

	-- One 4 Hz tick per countdown; cheap and never drifts because it reads server time.
	local accumulator = 0
	trove:Connect(RunService.Heartbeat, function(dt: number)
		accumulator += dt
		if accumulator < 0.25 then
			return
		end
		accumulator = 0
		render(state)
	end)
	trove:Add(function()
		states[root] = nil
	end)
	trove:Add(root)
	render(state)
	return root, trove
end

-- Bind to an absolute server-time `endsAt`. nil/0 clears and shows idleText.
function Countdown.setEndsAt(root: Frame, endsAt: number?)
	local state = states[root]
	if state == nil then
		return
	end
	local value = endsAt or 0
	if value ~= state.endsAt then
		state.endsAt = value
		state.expiredFired = value <= 0 or Appointment.fromEndsAt(value).isDone()
	end
	render(state)
end

function Countdown.remaining(root: Frame): number
	local state = states[root]
	if state == nil or state.endsAt <= 0 then
		return 0
	end
	return Appointment.remainingUntil(state.endsAt)
end

function Countdown.onExpired(root: Frame, fn: () -> ()): () -> ()
	local state = states[root]
	if state == nil then
		return function() end
	end
	table.insert(state.expiredFns, fn)
	return function()
		local i = table.find(state.expiredFns, fn)
		if i then
			table.remove(state.expiredFns, i)
		end
	end
end

function Countdown.setLabel(root: Frame, text: string)
	local caption = root:FindFirstChild("Caption")
	if caption and caption:IsA("TextLabel") then
		caption.Text = text
	end
end

return Countdown
