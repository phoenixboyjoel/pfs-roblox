--!strict
-- HUDController: builds UI.HUD and keeps it in sync with the 2 Hz `HUD_State` push. Also owns
-- the Codes modal (text box + redeem via the `Code_Redeem` function) and the pocket modal
-- (items bought while full; tap to place). Other controllers open their own modals through
-- the action bar callbacks registered here.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Format = require(Shared.Format)
local Codes = require(Shared.Codes)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)
local Responsive = require(ReplicatedStorage.PFS.UI.Responsive)
local UI = require(ReplicatedStorage.PFS.UI.Components)
local HUDComponent = require(ReplicatedStorage.PFS.UI.Components.HUD)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local FigureCatalog = require(ReplicatedStorage.Game.Shared.FigureCatalog)
local ToastController = require(script.Parent.ToastController)
local SettingsController = require(script.Parent.SettingsController)

local HUDController = {}

export type State = {
	cash: number,
	income: number,
	rebirths: number,
	rebirthCost: number,
	rebirthMult: number,
	slots: number,
	slotsUsed: number,
	pocket: { { key: string, mutation: string } },
	passes: { string },
	plotIndex: number,
	lockEndsAt: number,
	cooldownEndsAt: number,
	lockDuration: number?,
	restockEndsAt: number?,
	newbieUntil: number?,
	carrying: string?,
	now: number,
}

local trove = Trove.new()
local hud: HUDComponent.Handle? = nil
local latest: State? = nil
local listeners: { (state: State) -> () } = {}
local openShop: (() -> ())? = nil
local openLeaderboard: (() -> ())? = nil
local codesModal: Frame? = nil
local pocketModal: Frame? = nil
local pocketBody: ScrollingFrame? = nil
local restockCountdown: Frame? = nil
local lockButton: TextButton? = nil

function HUDController.state(): State?
	return latest
end

function HUDController.onState(fn: (state: State) -> ()): () -> ()
	table.insert(listeners, fn)
	return function()
		local i = table.find(listeners, fn)
		if i then
			table.remove(listeners, i)
		end
	end
end

function HUDController.setShopOpener(fn: () -> ())
	openShop = fn
end

function HUDController.setLeaderboardOpener(fn: () -> ())
	openLeaderboard = fn
end

-- Codes modal ---------------------------------------------------------------------------------

local function buildCodes(parent: ScreenGui)
	local root, modalTrove, body = UI.Modal.new({ title = "CODES", width = 420, height = 240 })
	trove:Add(modalTrove)

	local box = Instance.new("TextBox")
	box.Name = "CodeBox"
	box.Size = UDim2.new(1, 0, 0, 48)
	box.BackgroundColor3 = Theme.palette.bgSunken
	box.BorderSizePixel = 0
	box.PlaceholderText = "Enter a code"
	box.PlaceholderColor3 = Theme.palette.textMuted
	box.Text = ""
	box.TextSize = Responsive.textSize("md")
	box.TextScaled = false
	box.FontFace = Theme.fonts.bodyBold
	box.TextColor3 = Theme.palette.text
	box.ClearTextOnFocus = false
	box.ZIndex = Theme.layers.modal + 2
	Theme.corner(box, "md")
	Theme.strokeFor(box, Theme.palette.stroke)
	Theme.padding(box, "md", "xs")
	box.Parent = body

	local status =
		Theme.label("", Responsive.textSize("sm"), Theme.fonts.body, Theme.palette.textMuted)
	status.Size = UDim2.new(1, 0, 0, 24)
	status.AutomaticSize = Enum.AutomaticSize.None
	status.ZIndex = Theme.layers.modal + 2
	status.Parent = body

	local busy = false
	local function redeem()
		if busy then
			return
		end
		local raw = box.Text
		if Codes.canonical(raw) == nil then
			status.Text = "That doesn't look like a code."
			status.TextColor3 = Theme.palette.danger
			return
		end
		busy = true
		status.Text = "Checking..."
		status.TextColor3 = Theme.palette.textMuted
		task.spawn(function()
			local result = ClientNet.func("Code_Redeem"):InvokeServer(raw)
			busy = false
			if result == "ok" then
				status.Text = "Redeemed!"
				status.TextColor3 = Theme.palette.success
				box.Text = ""
			elseif result == "used" then
				status.Text = "You already used that code."
				status.TextColor3 = Theme.palette.warning
			elseif result == "expired" then
				status.Text = "That code has expired."
				status.TextColor3 = Theme.palette.warning
			elseif result == "exhausted" then
				status.Text = "That code is all used up."
				status.TextColor3 = Theme.palette.warning
			elseif result == "ratelimited" then
				status.Text = "Slow down and try again."
				status.TextColor3 = Theme.palette.warning
			else
				status.Text = "Invalid code."
				status.TextColor3 = Theme.palette.danger
			end
		end)
	end

	local button, buttonTrove = UI.Button.new({
		text = "REDEEM",
		variant = "accent",
		size = UDim2.new(1, 0, 0, 48),
		sound = "purchase",
		onClick = redeem,
	})
	trove:Add(buttonTrove)
	button.ZIndex = Theme.layers.modal + 2
	button.Parent = body
	trove:Connect(box.FocusLost, function(enterPressed: boolean)
		if enterPressed then
			redeem()
		end
	end)
	root.Parent = parent
	codesModal = root
end

-- Pocket modal --------------------------------------------------------------------------------

local function renderPocket(state: State)
	local body = pocketBody
	if body == nil then
		return
	end
	for _, child in body:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	if #state.pocket == 0 then
		local empty = Theme.label(
			"Nothing in your pocket.",
			Responsive.textSize("sm"),
			Theme.fonts.body,
			Theme.palette.textMuted
		)
		empty.Size = UDim2.new(1, 0, 0, 28)
		empty.AutomaticSize = Enum.AutomaticSize.None
		empty.ZIndex = Theme.layers.modal + 2
		empty.Parent = body
		return
	end
	for index, entry in state.pocket do
		-- Pocket entries are finished figures, whose names come from their three parts.
		local def = FigureCatalog.itemDef(entry.key)
		local name = if def then def.name else entry.key
		local row, rowTrove = UI.Button.new({
			text = `PLACE {if entry.mutation ~= "None" then entry.mutation .. " " else ""}{name}`,
			variant = if state.slotsUsed < state.slots then "success" else "neutral",
			size = UDim2.new(1, 0, 0, 48),
			enabled = state.slotsUsed < state.slots,
			sound = "place",
			onClick = function()
				if ClientNet.debounce("place", 0.3) then
					ClientNet.event("Place"):FireServer(index, 0)
				end
			end,
		})
		trove:Add(rowTrove)
		row.ZIndex = Theme.layers.modal + 2
		row.LayoutOrder = index
		row.Parent = body
	end
end

local function buildPocket(parent: ScreenGui)
	local root, modalTrove, body = UI.Modal.new({ title = "POCKET", width = 420, height = 360 })
	trove:Add(modalTrove)
	root.Parent = parent
	pocketModal = root
	pocketBody = body
end

-- HUD ------------------------------------------------------------------------------------------

local function apply(state: State)
	local h = hud
	if h == nil then
		return
	end
	UI.HUD.setCash(h, state.cash)
	UI.HUD.setIncome(h, state.income, GameConfig.theme.currencyName)
	UI.HUD.setLock(h, if state.lockEndsAt > 0 then state.lockEndsAt else nil)
	UI.HUD.setRebirth(h, { count = state.rebirths, cost = state.rebirthCost, cash = state.cash })
	if restockCountdown then
		UI.Countdown.setEndsAt(restockCountdown, state.restockEndsAt)
	end
	local pocketButton = h.buttons.pocket
	if pocketButton then
		UI.Button.setText(
			pocketButton,
			if #state.pocket > 0 then `POCKET ({#state.pocket})` else "POCKET"
		)
		UI.Button.setPulse(pocketButton, #state.pocket > 0 and state.slotsUsed < state.slots)
	end
	if lockButton then
		local now = state.now
		local canLock = state.lockEndsAt <= now and state.cooldownEndsAt <= now
		UI.Button.setEnabled(lockButton, canLock)
		if state.lockEndsAt > now then
			UI.Button.setText(lockButton, "LOCKED")
		elseif state.cooldownEndsAt > now then
			UI.Button.setText(lockButton, `LOCK {Format.clock(state.cooldownEndsAt - now)}`)
		else
			UI.Button.setText(
				lockButton,
				`LOCK {Format.clock(state.lockDuration or GameConfig.lock.baseSeconds)}`
			)
		end
		UI.Button.setPulse(lockButton, canLock and state.slotsUsed > 0)
	end
	if pocketModal and pocketModal.Visible then
		renderPocket(state)
	end
end

function HUDController.Init()
	local gui = Players.LocalPlayer:WaitForChild("PlayerGui")
	local handle, hudTrove = UI.HUD.new({
		currencyIcon = GameConfig.theme.currencyIcon,
		currencyName = GameConfig.theme.currencyName,
		lockLabel = "BASE LOCK",
		onRebirth = function()
			if ClientNet.debounce("rebirth", 0.5) then
				ClientNet.event("Rebirth"):FireServer()
			end
		end,
		actions = {
			{
				key = "shop",
				text = "SHOP",
				variant = "accent",
				onClick = function()
					if openShop then
						openShop()
					end
				end,
			},
			{
				key = "lock",
				text = "LOCK",
				variant = "success",
				onClick = function()
					if ClientNet.debounce("lock", 0.5) then
						ClientNet.event("Lock"):FireServer()
					end
				end,
			},
			{
				key = "pocket",
				text = "POCKET",
				variant = "neutral",
				onClick = function()
					local s = latest
					if s then
						renderPocket(s)
					end
					if pocketModal then
						UI.Modal.open(pocketModal)
					end
				end,
			},
			{
				key = "codes",
				text = "CODES",
				variant = "neutral",
				onClick = function()
					if codesModal then
						UI.Modal.open(codesModal)
					end
				end,
			},
			{
				key = "top",
				text = "TOP",
				variant = "neutral",
				onClick = function()
					if openLeaderboard then
						openLeaderboard()
					end
				end,
			},
			{
				key = "settings",
				text = "SETTINGS",
				variant = "ghost",
				onClick = function()
					SettingsController.open()
				end,
			},
		},
	})
	trove:Add(hudTrove)
	hud = handle
	lockButton = handle.buttons.lock

	-- Restock appointment timer under the lock countdown (top-right stack).
	local restock, restockTrove = UI.Countdown.new({
		label = `{string.upper(GameConfig.theme.spawnerName)} RESTOCK`,
		idleText = "--:--",
		layer = "hud",
		alarmSeconds = 10,
		color = Theme.palette.warning,
		size = UDim2.new(1, 0, 0, Responsive.textSize("lg") + Responsive.textSize("xs") + 14),
	})
	trove:Add(restockTrove)
	restock.LayoutOrder = 4
	restock.Parent = handle.lockCountdown.Parent
	restockCountdown = restock
	UI.Countdown.onExpired(restock, function()
		ToastController.push({
			text = "Restock! Check the " .. GameConfig.theme.spawnerName,
			kind = "warning",
			seconds = 3,
			sound = "restock",
		})
	end)

	UI.Countdown.onExpired(handle.lockCountdown, function()
		Theme.playSound("lock_alarm")
	end)

	handle.screen.Parent = gui
	local modalGui = Theme.screenGui("PFS_HUDModals", "modal")
	buildCodes(modalGui)
	buildPocket(modalGui)
	modalGui.Parent = gui
	trove:Add(modalGui)
end

function HUDController.Start()
	trove:Add(ClientNet.event("HUD_State"):OnClientEvent(function(payload: any)
		if typeof(payload) ~= "table" then
			return
		end
		latest = payload :: State
		apply(latest :: State)
		for _, fn in listeners do
			task.spawn(fn, latest :: State)
		end
	end))
end

return HUDController
