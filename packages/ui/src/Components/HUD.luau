--!strict
-- HUD: the scaffold every prototype starts from (trend-prototype "HUD grammar"):
--   top-left   CurrencyPill (cash) with income/sec as its sub line
--   top-right  lock Countdown + a Rebirth button (progress bar under it)
--   bottom     action bar: Shop / Rebirth / Codes / Settings (+ any extra actions)
-- On phones the action bar collapses into a bottom sheet: one "MENU" toggle that reveals the
-- bar, so the thumb zone stays clear for the world. IgnoreGuiInset with safe-area padding.
--
--   local hud, trove = HUD.new({ currencyIcon = "$", currencyName = "Coins",
--       actions = { { key = "shop", text = "SHOP", onClick = fn }, ... } })
--   hud.screen.Parent = PlayerGui
--   HUD.setCash(hud, n) / HUD.setIncome(hud, perSec) / HUD.setLock(hud, endsAt)
--   HUD.setRebirth(hud, { count, cost, cash })

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Format = require(Shared.Format)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)
local Button = require(script.Parent.Button)
local CurrencyPill = require(script.Parent.CurrencyPill)
local Countdown = require(script.Parent.Countdown)
local ProgressBar = require(script.Parent.ProgressBar)

local HUD = {}

export type Action = {
	key: string,
	text: string,
	variant: Button.Variant?,
	onClick: () -> (),
}

export type Props = {
	currencyIcon: string?,
	currencyName: string?,
	lockLabel: string?,
	actions: { Action },
	onRebirth: (() -> ())?,
	rebirthText: string?,
}

export type Handle = {
	screen: ScreenGui,
	root: Frame,
	cashPill: Frame,
	lockCountdown: Frame,
	rebirthButton: TextButton,
	rebirthBar: Frame,
	actionBar: Frame,
	buttons: { [string]: TextButton },
	menuToggle: TextButton?,
	trove: Trove.Trove,
}

local BAR_HEIGHT = 56

function HUD.new(props: Props): (Handle, Trove.Trove)
	local trove = Trove.new()
	local zBase = Theme.layers.hud

	local screen = Theme.screenGui("PFS_HUD", "hud")
	trove:Add(screen)

	local root = Instance.new("Frame")
	root.Name = "Root"
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0
	root.ZIndex = zBase
	local reapplySafeArea = Responsive.applySafeArea(root, Theme.spacing.md)
	root.Parent = screen

	-- Top-left: cash + income/sec.
	local cashPill, cashTrove = CurrencyPill.new({
		icon = props.currencyIcon or "$",
		name = props.currencyName or "Cash",
		layer = "hud",
	})
	trove:Add(cashTrove)
	cashPill.Position = UDim2.fromScale(0, 0)
	cashPill.Parent = root

	-- Top-right: lock countdown + rebirth.
	local topRight = Instance.new("Frame")
	topRight.Name = "TopRight"
	topRight.AnchorPoint = Vector2.new(1, 0)
	topRight.Position = UDim2.fromScale(1, 0)
	topRight.Size = UDim2.fromOffset(Responsive.scale(180), 0)
	topRight.AutomaticSize = Enum.AutomaticSize.Y
	topRight.BackgroundTransparency = 1
	topRight.BorderSizePixel = 0
	topRight.ZIndex = zBase
	local topList =
		Theme.list(topRight, Enum.FillDirection.Vertical, "sm", Enum.HorizontalAlignment.Right)
	topList.VerticalAlignment = Enum.VerticalAlignment.Top
	topRight.Parent = root

	local lockCountdown, lockTrove = Countdown.new({
		label = props.lockLabel or "BASE LOCK",
		idleText = "OPEN",
		layer = "hud",
		size = UDim2.new(1, 0, 0, Responsive.textSize("lg") + Responsive.textSize("xs") + 14),
	})
	trove:Add(lockTrove)
	lockCountdown.LayoutOrder = 1
	lockCountdown.Parent = topRight

	local rebirthButton, rebirthTrove = Button.new({
		text = props.rebirthText or "REBIRTH",
		variant = "accent",
		textSize = "md",
		size = UDim2.new(1, 0, 0, Responsive.minHit() + 2),
		sound = "rebirth",
		name = "Rebirth",
		enabled = false,
		onClick = props.onRebirth or function() end,
	})
	trove:Add(rebirthTrove)
	rebirthButton.LayoutOrder = 2
	rebirthButton.Parent = topRight

	local rebirthBar, barTrove = ProgressBar.new({
		color = Theme.palette.accent,
		width = Responsive.scale(180),
		layer = "hud",
		name = "RebirthBar",
		label = "",
	})
	trove:Add(barTrove)
	rebirthBar.Size = UDim2.new(1, 0, 0, rebirthBar.Size.Y.Offset)
	rebirthBar.LayoutOrder = 3
	rebirthBar.Parent = topRight

	-- Bottom action bar.
	local actionBar = Instance.new("Frame")
	actionBar.Name = "ActionBar"
	actionBar.AnchorPoint = Vector2.new(0.5, 1)
	actionBar.Position = UDim2.fromScale(0.5, 1)
	actionBar.Size = UDim2.fromOffset(0, Responsive.scale(BAR_HEIGHT))
	actionBar.AutomaticSize = Enum.AutomaticSize.X
	actionBar.ZIndex = zBase
	Theme.apply(actionBar, { radius = "pill", raised = false })
	Theme.padding(actionBar, "sm", "xs")
	local barList =
		Theme.list(actionBar, Enum.FillDirection.Horizontal, "sm", Enum.HorizontalAlignment.Center)
	barList.VerticalAlignment = Enum.VerticalAlignment.Center
	actionBar.Parent = root

	local buttons: { [string]: TextButton } = {}
	local ordered: { GuiObject } = {}
	for index, action in props.actions do
		local button, buttonTrove = Button.new({
			text = action.text,
			variant = action.variant or "neutral",
			textSize = "sm",
			-- Never narrower than 104: on phones the text floor (14) equals "sm", so Button has
			-- nothing left to shrink and an 88 px button truncated "LOCK 01:00". The phone bar wraps.
			size = UDim2.fromOffset(math.max(104, Responsive.scale(104)), Responsive.minHit()),
			layoutOrder = index,
			name = action.key,
			onClick = action.onClick,
		})
		trove:Add(buttonTrove)
		button.ZIndex = zBase + 1
		button.Parent = actionBar
		buttons[action.key] = button
		table.insert(ordered, button)
	end
	Button.linkSelection(ordered, true)
	if #ordered > 0 then
		rebirthButton.NextSelectionDown = ordered[1]
		ordered[1].NextSelectionUp = rebirthButton
	end

	-- Phone: collapse the bar behind a MENU toggle (bottom sheet).
	local menuToggle: TextButton? = nil
	local function layoutForClass()
		local phone = Responsive.isPhone()
		if phone and menuToggle == nil then
			local toggle, toggleTrove = Button.new({
				text = "MENU",
				variant = "accent",
				textSize = "sm",
				size = UDim2.fromOffset(Responsive.scale(96), Responsive.minHit()),
				name = "MenuToggle",
				sound = "open",
				onClick = function()
					actionBar.Visible = not actionBar.Visible
				end,
			})
			trove:Add(toggleTrove)
			toggle.AnchorPoint = Vector2.new(1, 1)
			toggle.Position = UDim2.fromScale(1, 1)
			toggle.ZIndex = zBase + 2
			toggle.Parent = root
			menuToggle = toggle
			actionBar.Visible = false
			-- Sheet: wrap the bar so it stacks when narrower than the row.
			actionBar.AnchorPoint = Vector2.new(0.5, 1)
			actionBar.Position = UDim2.new(0.5, 0, 1, -(Responsive.minHit() + Theme.spacing.sm))
			barList.Wraps = true
			actionBar.AutomaticSize = Enum.AutomaticSize.XY
			actionBar.Size = UDim2.fromScale(1, 0)
		elseif not phone then
			if menuToggle then
				menuToggle:Destroy()
				menuToggle = nil
			end
			actionBar.Visible = true
			actionBar.Position = UDim2.fromScale(0.5, 1)
			barList.Wraps = false
			actionBar.AutomaticSize = Enum.AutomaticSize.X
			actionBar.Size = UDim2.fromOffset(0, Responsive.scale(BAR_HEIGHT))
		end
		-- Phones also shrink the pill so it never collides with the top-right stack.
		cashPill.Size = UDim2.fromOffset(
			if phone then Responsive.scale(180) else Responsive.scale(220),
			cashPill.Size.Y.Offset
		)
		reapplySafeArea()
	end
	trove:Add(Responsive.onChanged(function()
		layoutForClass()
	end))

	local handle: Handle = {
		screen = screen,
		root = root,
		cashPill = cashPill,
		lockCountdown = lockCountdown,
		rebirthButton = rebirthButton,
		rebirthBar = rebirthBar,
		actionBar = actionBar,
		buttons = buttons,
		menuToggle = menuToggle,
		trove = trove,
	}
	return handle, trove
end

function HUD.setCash(hud: Handle, value: number, silent: boolean?)
	CurrencyPill.set(hud.cashPill, value, silent)
end

function HUD.setIncome(hud: Handle, perSecond: number, currencyName: string?)
	CurrencyPill.setSub(hud.cashPill, `+{Format.abbrev(perSecond)}/s {currencyName or ""}`)
end

function HUD.setLock(hud: Handle, endsAt: number?)
	Countdown.setEndsAt(hud.lockCountdown, endsAt)
end

export type RebirthState = { count: number, cost: number, cash: number }

function HUD.setRebirth(hud: Handle, state: RebirthState)
	local fraction = if state.cost > 0 then state.cash / state.cost else 1
	local affordable = state.cash >= state.cost
	ProgressBar.set(
		hud.rebirthBar,
		fraction,
		`{Format.abbrev(state.cash)} / {Format.abbrev(state.cost)}`
	)
	Button.setEnabled(hud.rebirthButton, affordable)
	Button.setPulse(hud.rebirthButton, affordable)
	Button.setText(
		hud.rebirthButton,
		if state.count > 0 then `REBIRTH {state.count + 1}` else "REBIRTH"
	)
end

function HUD.setActionPulse(hud: Handle, key: string, on: boolean)
	local button = hud.buttons[key]
	if button then
		Button.setPulse(button, on)
	end
end

return HUD
