--!strict
-- Button: the one tappable control. Explicit text size that steps down to fit one line (never
-- above the requested size, never below the class floor; Theme rule: no TextScaled), min 44 px
-- on the short axis, press scale tween, affordable pulse, disabled state, gamepad selectable,
-- sound hook. No hover-only behavior (touch has no hover); hover only brightens.
--
--   local root, trove = Button.new({
--       text = "BUY", variant = "accent", size = UDim2.fromOffset(160, 48),
--       onClick = function() ... end,
--   })
--   root.Parent = bar
--   Button.setEnabled(root, false)     Button.setText(root, "OWNED")     Button.setPulse(root, true)

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)

local Button = {}

export type Variant = "accent" | "success" | "danger" | "neutral" | "ghost"

export type Props = {
	text: string?,
	variant: Variant?,
	size: UDim2?,
	textSize: Theme.SizeKey?,
	font: Font?,
	icon: string?, -- optional glyph/text prefix, e.g. "$"
	layoutOrder: number?,
	enabled: boolean?,
	sound: string?, -- Theme.playSound key on click (default "click")
	onClick: (() -> ())?,
	name: string?,
}

type Colors = { base: Color3, hover: Color3, pressed: Color3, text: Color3 }

local function colorsFor(variant: Variant): Colors
	local p = Theme.palette
	if variant == "accent" then
		return {
			base = p.accent,
			hover = p.accentHover,
			pressed = p.accentPressed,
			text = p.textOnAccent,
		}
	elseif variant == "success" then
		return {
			base = p.success,
			hover = p.success:Lerp(Color3.new(1, 1, 1), 0.15),
			pressed = p.successPressed,
			text = p.textOnAccent,
		}
	elseif variant == "danger" then
		return {
			base = p.danger,
			hover = p.danger:Lerp(Color3.new(1, 1, 1), 0.15),
			pressed = p.dangerPressed,
			text = p.textOnAccent,
		}
	elseif variant == "ghost" then
		return { base = p.bgSunken, hover = p.bgRaised, pressed = p.bg, text = p.text }
	end
	return {
		base = p.bgRaised,
		hover = p.bgRaised:Lerp(Color3.new(1, 1, 1), 0.12),
		pressed = p.bg,
		text = p.text,
	}
end

local function setDisabledLook(
	button: TextButton,
	stroke: UIStroke,
	disabled: boolean,
	colors: Colors
)
	if disabled then
		button.BackgroundColor3 = Theme.palette.disabled
		button.TextColor3 = Theme.palette.disabledText
		stroke.Transparency = 0.6
	else
		button.BackgroundColor3 = colors.base
		button.TextColor3 = colors.text
		stroke.Transparency = 0
	end
end

function Button.new(props: Props): (TextButton, Trove.Trove)
	local trove = Trove.new()
	local variant: Variant = props.variant or "accent"
	local colors = colorsFor(variant)
	local minHit = Responsive.minHit()

	local button = Instance.new("TextButton")
	button.Name = props.name or "Button"
	button.AutoButtonColor = false
	button.BackgroundColor3 = colors.base
	button.BorderSizePixel = 0
	button.Text = if props.icon then `{props.icon} {props.text or ""}` else (props.text or "")
	local maxTextSize = Responsive.textSize((props.textSize or "md") :: Theme.SizeKey)
	local minTextSize = math.min(Responsive.textSize("xs"), maxTextSize)
	button.TextSize = maxTextSize
	button.TextScaled = false
	button.TextWrapped = false
	button.TextTruncate = Enum.TextTruncate.AtEnd
	button.FontFace = props.font or Theme.fonts.bodyBlack
	button.TextColor3 = colors.text
	button.Size = props.size or UDim2.fromOffset(Responsive.scale(140), minHit + 4)
	button.LayoutOrder = props.layoutOrder or 0
	button.Selectable = true
	button.ClipsDescendants = true
	button.ZIndex = 1

	-- Hard floor on the short axis so a phone thumb can hit it.
	local sizeConstraint = Instance.new("UISizeConstraint")
	sizeConstraint.MinSize = Vector2.new(minHit, minHit)
	sizeConstraint.Parent = button

	Theme.corner(button, "md")
	local stroke = Theme.strokeFor(button, Theme.palette.strokeStrong, Theme.stroke.normal)
	stroke.Transparency = 0.35
	Theme.gradient(button, 0.18)
	Theme.padding(button, "md", "xs")

	local scale = Instance.new("UIScale")
	scale.Scale = 1
	scale.Parent = button

	-- Shrink to fit instead of truncating ("LOCK 01:00" did not fit the 104 px action-bar button
	-- at 16, 2026-11-01 playtest T5). TextFits/TextBounds update synchronously and include
	-- UIPadding, but before the first layout TextFits can read true and flip to false later, so a
	-- TextFits change also shrinks. shrinkToFit only steps down, so the handlers cannot oscillate.
	-- Size changes re-fit once they settle (0.2 s after the last one), so UIScale tweens (press,
	-- Panel pop) that move AbsoluteSize every frame cost one fit, not one per frame; meanwhile a
	-- narrower size still shrinks at once through the TextFits handler.
	local pendingFit: thread? = nil
	local function shrinkToFit()
		local size = button.TextSize
		while not button.TextFits and size > minTextSize do
			size -= 1
			button.TextSize = size
		end
	end
	local function fitText()
		button.TextSize = maxTextSize
		shrinkToFit()
	end
	trove:Connect(button:GetPropertyChangedSignal("Text"), fitText)
	trove:Connect(button:GetPropertyChangedSignal("AbsoluteSize"), function()
		if pendingFit then
			task.cancel(pendingFit)
		end
		pendingFit = task.delay(0.2, function()
			pendingFit = nil
			fitText()
		end)
	end)
	trove:Add(function()
		if pendingFit then
			task.cancel(pendingFit)
			pendingFit = nil
		end
	end)
	trove:Connect(button:GetPropertyChangedSignal("TextFits"), function()
		if not button.TextFits then
			shrinkToFit()
		end
	end)
	fitText()

	-- Every background tween goes through tweenColor so a state change can cancel it: a release
	-- tween back to the variant color that is still running when the button is disabled would
	-- otherwise land after the disabled look (green "LOCKED" / orange "REBIRTH 2" with grey text).
	local colorTween: Tween? = nil
	local function tweenColor(info: TweenInfo, color: Color3)
		if colorTween then
			colorTween:Cancel()
		end
		colorTween = Theme.tween(button, info, { BackgroundColor3 = color })
	end
	local function applyLook(disabled: boolean)
		if colorTween then
			colorTween:Cancel()
			colorTween = nil
		end
		setDisabledLook(button, stroke, disabled, colors)
		if disabled and scale.Scale ~= 1 then
			-- Disabled between press and release: MouseButton1Up is gated on enabled, so restore
			-- the press scale here (a new tween on Scale replaces the running press tween).
			Theme.tween(scale, Theme.tweens.release, { Scale = 1 })
		end
	end

	local enabled = props.enabled ~= false
	button:SetAttribute("Enabled", enabled)
	button:SetAttribute("Variant", variant)
	applyLook(not enabled)

	local pulseTween: Tween? = nil

	local function isEnabled(): boolean
		return button:GetAttribute("Enabled") == true
	end

	trove:Connect(button.MouseEnter, function()
		if isEnabled() then
			tweenColor(Theme.tweens.fast, colors.hover)
		end
	end)
	trove:Connect(button.MouseLeave, function()
		if isEnabled() then
			tweenColor(Theme.tweens.fast, colors.base)
		end
	end)
	trove:Connect(button.SelectionGained, function()
		stroke.Thickness = Theme.stroke.bold
		stroke.Color = Theme.palette.warning
	end)
	trove:Connect(button.SelectionLost, function()
		stroke.Thickness = Theme.stroke.normal
		stroke.Color = Theme.palette.strokeStrong
	end)
	trove:Connect(button.MouseButton1Down, function()
		if isEnabled() then
			Theme.tween(scale, Theme.tweens.press, { Scale = 0.94 })
			tweenColor(Theme.tweens.press, colors.pressed)
		end
	end)
	trove:Connect(button.MouseButton1Up, function()
		if isEnabled() then
			Theme.tween(scale, Theme.tweens.release, { Scale = 1 })
			tweenColor(Theme.tweens.fast, colors.base)
		end
	end)
	trove:Connect(button.Activated, function()
		if not isEnabled() then
			Theme.playSound("error")
			return
		end
		Theme.playSound(props.sound or "click")
		local onClick = props.onClick
		if onClick then
			local ok, err = pcall(function()
				onClick()
			end)
			if not ok then
				warn(`[PFS][Button] onClick failed: {tostring(err)}`)
			end
		end
	end)

	-- Attribute-driven state so callers can flip it without holding the closure.
	trove:Connect(button:GetAttributeChangedSignal("Enabled"), function()
		applyLook(not isEnabled())
		if not isEnabled() and pulseTween then
			pulseTween:Cancel()
			pulseTween = nil
			stroke.Transparency = 0.6
		end
	end)
	trove:Connect(button:GetAttributeChangedSignal("Pulse"), function()
		local on = button:GetAttribute("Pulse") == true
		if pulseTween then
			pulseTween:Cancel()
			pulseTween = nil
		end
		if on and isEnabled() then
			stroke.Color = Theme.palette.warning
			stroke.Transparency = 0
			if not Theme.reducedMotion() then
				pulseTween = Theme.tween(stroke, Theme.tweens.pulse, { Transparency = 0.7 })
			end
		else
			stroke.Color = Theme.palette.strokeStrong
			stroke.Transparency = if isEnabled() then 0.35 else 0.6
		end
	end)

	trove:Add(button)
	return button, trove
end

function Button.setEnabled(button: TextButton, enabled: boolean)
	button:SetAttribute("Enabled", enabled)
end

function Button.setText(button: TextButton, text: string)
	button.Text = text
end

-- Affordability pulse (Fun Moment Beat 2): on when the player can afford this action.
function Button.setPulse(button: TextButton, on: boolean)
	button:SetAttribute("Pulse", on)
end

-- Wire NextSelection* across a horizontal or vertical list of buttons for gamepad navigation.
function Button.linkSelection(buttons: { GuiObject }, horizontal: boolean)
	for index, button in buttons do
		local prev = buttons[index - 1]
		local next = buttons[index + 1]
		local b: any = button
		if horizontal then
			b.NextSelectionLeft = prev
			b.NextSelectionRight = next
		else
			b.NextSelectionUp = prev
			b.NextSelectionDown = next
		end
	end
end

return Button
