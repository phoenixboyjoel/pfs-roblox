--!strict
-- ShopGrid: cards for passes and dev products from `Products.toClient`, with price hints and
-- owned state. Responsive columns (1 phone / 2 tablet / 3 desktop+console); gamepad
-- NextSelection wiring across the grid; paid-random products are hidden when the caller says
-- the policy forbids them.
--
--   local root, trove = ShopGrid.new({
--       catalog = Products.toClient(catalog), owned = { vip = true },
--       currencyName = "Coins", onBuy = function(key) ... end,
--   })
--   ShopGrid.setOwned(root, "vip", true)

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Format = require(Shared.Format)
local Theme = require(script.Parent.Parent.Theme)
local Responsive = require(script.Parent.Parent.Responsive)
local Button = require(script.Parent.Button)

local ShopGrid = {}

export type ClientEntry = {
	key: string,
	id: number,
	name: string,
	priceHint: number,
	kind: "pass" | "product",
	grant: { [string]: any }?,
	effect: { [string]: any }?,
	paidRandom: boolean?,
	adReward: boolean?,
}

export type Props = {
	catalog: { passes: { any }, products: { any } },
	owned: { [string]: boolean }?,
	hidePaidRandom: boolean?,
	currencyName: string?,
	onBuy: (key: string) -> (),
	layer: Theme.Layer?,
	name: string?,
}

type State = { buttons: { [string]: TextButton }, cards: { GuiObject } }
local states: { [Instance]: State } = {}

local CARD_HEIGHT = 150

local function describe(entry: ClientEntry, currencyName: string): string
	local parts = {}
	if entry.kind == "pass" and entry.grant then
		local g = entry.grant
		if g.cashMult then
			table.insert(parts, `x{g.cashMult} {currencyName}`)
		end
		if g.luckMult then
			table.insert(parts, `x{g.luckMult} luck`)
		end
		if g.lockBonusSeconds then
			table.insert(parts, `+{g.lockBonusSeconds}s lock`)
		end
		if g.extraSlots then
			table.insert(parts, `+{g.extraSlots} slots`)
		end
		if g.chatTag then
			table.insert(parts, `[{g.chatTag}] tag`)
		end
		if g.vip then
			table.insert(parts, "VIP perks")
		end
	elseif entry.effect then
		local e = entry.effect
		if e.cash then
			table.insert(parts, `+{Format.abbrev(e.cash)} {currencyName}`)
		end
		if e.luckRolls then
			table.insert(parts, `{e.luckRolls} lucky roll{if e.luckRolls == 1 then "" else "s"}`)
		end
		if e.rebirthSkip then
			table.insert(parts, `skip {e.rebirthSkip} rebirth`)
		end
		if e.luckBoost then
			table.insert(parts, `x{e.luckBoost.mult} luck {Format.duration(e.luckBoost.seconds)}`)
		end
		if e.serverLuck then
			table.insert(parts, `server x{e.serverLuck.mult} luck`)
		end
		if e.luckyBlock then
			table.insert(parts, `{e.luckyBlock.minRarity}+ guaranteed`)
		end
	end
	if #parts == 0 then
		return if entry.kind == "pass" then "Permanent upgrade" else "One-time boost"
	end
	return table.concat(parts, " • ")
end

local function buildCard(
	entry: ClientEntry,
	owned: boolean,
	currencyName: string,
	zBase: number,
	onBuy: (key: string) -> ()
): (Frame, TextButton, Trove.Trove)
	local trove = Trove.new()
	local card = Instance.new("Frame")
	card.Name = entry.key
	card.Size = UDim2.new(1, 0, 0, Responsive.scale(CARD_HEIGHT))
	card.ClipsDescendants = true
	card.ZIndex = zBase + 1
	Theme.apply(card, {
		radius = "md",
		raised = true,
		stroke = if entry.kind == "pass" then Theme.palette.warning else Theme.palette.stroke,
	})
	Theme.padding(card, "md", "sm")

	local nameSize = Responsive.textSize("md")
	local name = Theme.label(entry.name, nameSize, Theme.fonts.display, Theme.palette.text)
	name.Name = "Name"
	name.AutomaticSize = Enum.AutomaticSize.None
	name.Size = UDim2.new(1, 0, 0, nameSize + 4)
	name.ZIndex = zBase + 2
	name.Parent = card

	local kindSize = Responsive.textSize("xs")
	local kind = Theme.label(
		if entry.kind == "pass" then "GAMEPASS" elseif entry.adReward then "FREE REWARD" else "BOOST",
		kindSize,
		Theme.fonts.bodyBlack,
		if entry.kind == "pass" then Theme.palette.warning else Theme.palette.textMuted
	)
	kind.Name = "Kind"
	kind.AutomaticSize = Enum.AutomaticSize.None
	kind.Size = UDim2.new(1, 0, 0, kindSize + 2)
	kind.Position = UDim2.fromOffset(0, nameSize + 6)
	kind.ZIndex = zBase + 2
	kind.Parent = card

	local descSize = Responsive.textSize("xs")
	local desc = Theme.label(
		describe(entry, currencyName),
		descSize,
		Theme.fonts.body,
		Theme.palette.textMuted
	)
	desc.Name = "Desc"
	desc.AutomaticSize = Enum.AutomaticSize.None
	desc.TextWrapped = true
	desc.TextYAlignment = Enum.TextYAlignment.Top
	desc.Size = UDim2.new(1, 0, 0, descSize * 2 + 6)
	desc.Position = UDim2.fromOffset(0, nameSize + kindSize + 12)
	desc.ZIndex = zBase + 2
	desc.Parent = card

	local priceText = if owned
		then "OWNED"
		elseif entry.adReward then "WATCH"
		elseif entry.id == 0 then `R$ {entry.priceHint} (soon)`
		else `R$ {entry.priceHint}`
	local buy, buyTrove = Button.new({
		text = priceText,
		variant = if owned
			then "neutral"
			else (if entry.kind == "pass" then "accent" else "success"),
		textSize = "md",
		size = UDim2.new(1, 0, 0, Responsive.minHit() + 2),
		enabled = not owned and entry.id ~= 0,
		sound = "purchase",
		name = "Buy",
		onClick = function()
			onBuy(entry.key)
		end,
	})
	trove:Add(buyTrove)
	buy.AnchorPoint = Vector2.new(0, 1)
	buy.Position = UDim2.fromScale(0, 1)
	buy.ZIndex = zBase + 2
	buy.Parent = card
	trove:Add(card)
	return card, buy, trove
end

function ShopGrid.new(props: Props): (Frame, Trove.Trove)
	local trove = Trove.new()
	local layer: Theme.Layer = props.layer or "modal"
	local zBase = Theme.layers[layer]
	local currencyName = props.currencyName or "Cash"
	local owned = props.owned or {}

	local root = Instance.new("Frame")
	root.Name = props.name or "ShopGrid"
	root.Size = UDim2.fromScale(1, 0)
	root.AutomaticSize = Enum.AutomaticSize.Y
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0
	root.ZIndex = zBase

	local grid = Instance.new("UIGridLayout")
	grid.SortOrder = Enum.SortOrder.LayoutOrder
	grid.CellPadding = UDim2.fromOffset(Theme.spacing.sm, Theme.spacing.sm)
	grid.HorizontalAlignment = Enum.HorizontalAlignment.Center
	grid.Parent = root

	local state: State = { buttons = {}, cards = {} }
	states[root] = state

	local entries: { ClientEntry } = {}
	for _, pass in props.catalog.passes do
		table.insert(entries, pass)
	end
	for _, product in props.catalog.products do
		local p = product :: ClientEntry
		if p.paidRandom and props.hidePaidRandom then
			continue
		end
		table.insert(entries, p)
	end

	for index, entry in entries do
		local card, buy, cardTrove =
			buildCard(entry, owned[entry.key] == true, currencyName, zBase, props.onBuy)
		trove:Add(cardTrove)
		card.LayoutOrder = index
		card.Parent = root
		state.buttons[entry.key] = buy
		table.insert(state.cards, buy)
	end

	local function relayout()
		local columns = Responsive.columns()
		local cellWidth = 1 / columns
		grid.CellSize = UDim2.new(cellWidth, -Theme.spacing.sm, 0, Responsive.scale(CARD_HEIGHT))
		grid.FillDirectionMaxCells = columns
		-- Gamepad: left/right within a row, up/down across rows.
		for i, button in state.cards do
			local col = (i - 1) % columns
			local b: any = button
			b.NextSelectionLeft = if col > 0 then state.cards[i - 1] else nil
			b.NextSelectionRight = if col < columns - 1 then state.cards[i + 1] else nil
			b.NextSelectionUp = state.cards[i - columns]
			b.NextSelectionDown = state.cards[i + columns]
		end
	end
	relayout()
	trove:Add(Responsive.onChanged(function()
		relayout()
	end))
	trove:Add(function()
		states[root] = nil
	end)
	trove:Add(root)
	return root, trove
end

function ShopGrid.setOwned(root: Frame, key: string, isOwned: boolean)
	local state = states[root]
	if state == nil then
		return
	end
	local button: TextButton? = state.buttons[key]
	if not button then
		return
	end
	if isOwned then
		Button.setText(button, "OWNED")
		Button.setEnabled(button, false)
	end
end

function ShopGrid.firstSelectable(root: Frame): GuiObject?
	local state = states[root]
	return if state then state.cards[1] else nil
end

return ShopGrid
