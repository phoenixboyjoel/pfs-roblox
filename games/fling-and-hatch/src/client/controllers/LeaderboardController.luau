--!strict
-- LeaderboardController: listens to the core `Leaderboard_Cash` push (top-N {userId, name,
-- value}) and renders a simple ranked list in a modal toggled from the action bar.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Format = require(Shared.Format)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)
local Responsive = require(ReplicatedStorage.PFS.UI.Responsive)
local UI = require(ReplicatedStorage.PFS.UI.Components)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local HUDController = require(script.Parent.HUDController)

local LeaderboardController = {}

export type Entry = { userId: number, name: string, value: number }

local trove = Trove.new()
local modal: Frame? = nil
local body: ScrollingFrame? = nil
local rowsTrove: Trove.Trove? = nil
local entries: { Entry } = {}

local function render()
	local container = body
	if container == nil then
		return
	end
	if rowsTrove then
		rowsTrove:Clean()
	end
	local t = Trove.new()
	rowsTrove = t
	if #entries == 0 then
		local empty = Theme.label(
			"No scores yet. Be the first!",
			Responsive.textSize("sm"),
			Theme.fonts.body,
			Theme.palette.textMuted
		)
		empty.Size = UDim2.new(1, 0, 0, 28)
		empty.AutomaticSize = Enum.AutomaticSize.None
		empty.ZIndex = Theme.layers.modal + 2
		empty.Parent = container
		t:Add(empty)
		return
	end
	local me = Players.LocalPlayer.UserId
	for rank, entry in entries do
		local isMe = entry.userId == me
		local color = if rank == 1
			then Theme.palette.currency
			elseif rank == 2 then Theme.palette.textMuted
			elseif rank == 3 then Theme.palette.accent
			else Theme.palette.bgRaised
		local row, rowTrove = UI.IconLabel.new({
			icon = tostring(rank),
			text = `{entry.name}  —  {Format.abbrev(entry.value)} {GameConfig.theme.currencyName}`,
			color = color,
			textColor = if isMe then Theme.palette.success else Theme.palette.text,
			textSize = "sm",
			layer = "modal",
			layoutOrder = rank,
		})
		t:Add(rowTrove)
		row.Parent = container
	end
end

function LeaderboardController.open()
	render()
	if modal then
		UI.Modal.open(modal)
	end
end

function LeaderboardController.Init()
	local gui = Theme.screenGui("PFS_Leaderboard", "modal")
	local root, modalTrove, scroller =
		UI.Modal.new({ title = `TOP ${GameConfig.theme.currencyName}`, width = 460, height = 480 })
	trove:Add(modalTrove)
	modal = root
	body = scroller
	root.Parent = gui
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	trove:Add(gui)
	HUDController.setLeaderboardOpener(LeaderboardController.open)
end

function LeaderboardController.Start()
	trove:Add(ClientNet.event("Leaderboard_Cash"):OnClientEvent(function(list: any)
		if typeof(list) ~= "table" then
			return
		end
		local next: { Entry } = {}
		for _, item in list :: { any } do
			if
				typeof(item) == "table"
				and typeof(item.userId) == "number"
				and typeof(item.value) == "number"
			then
				table.insert(next, {
					userId = item.userId,
					name = if typeof(item.name) == "string"
						then item.name
						else `User {item.userId}`,
					value = item.value,
				})
			end
		end
		entries = next
		if modal and modal.Visible then
			render()
		end
	end))
end

return LeaderboardController
