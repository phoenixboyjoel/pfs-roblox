--!strict
-- Components index: `local UI = require(ReplicatedStorage.PFS.UI.Components)` then
-- `UI.Button.new{...}`. Every component takes a props table and returns
-- `(root: GuiObject, trove: Trove)` (Panel and Modal also return their body ScrollingFrame).

local Components = {
	Button = require(script.Button),
	Panel = require(script.Panel),
	Toast = require(script.Toast),
	Countdown = require(script.Countdown),
	CurrencyPill = require(script.CurrencyPill),
	RarityBadge = require(script.RarityBadge),
	Modal = require(script.Modal),
	ShopGrid = require(script.ShopGrid),
	HUD = require(script.HUD),
	ProgressBar = require(script.ProgressBar),
	IconLabel = require(script.IconLabel),
}

return Components
