--!strict
-- LeaderstatsService: the Roblox player-list columns (table stakes: "leaderstats visible").
-- Display only. Values are copied from the profile on the same 2 Hz tick that feeds the HUD
-- (IncomeService state provider); nothing reads them back, so a client cannot gain by editing
-- its local copy. Coins is a StringValue so large balances show abbreviated.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Format = require(Shared.Format)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local IncomeService = require(script.Parent.IncomeService)
local Mark = require(script.Parent.Mark)

local LeaderstatsService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
}

local TAG = "Leaderstats"
local FOLDER = "leaderstats"

local deps: Deps? = nil
local started = false

local function ensure(player: Player): Folder
	local existing = player:FindFirstChild(FOLDER)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = FOLDER
	local coins = Instance.new("StringValue")
	coins.Name = GameConfig.theme.currencyName
	coins.Value = "0"
	coins.Parent = folder
	local critters = Instance.new("IntValue")
	critters.Name = GameConfig.theme.pluralNoun
	critters.Parent = folder
	local rebirths = Instance.new("IntValue")
	rebirths.Name = "Rebirths"
	rebirths.Parent = folder
	folder.Parent = player
	Mark.once("leaderstats", "leaderstats", player.Name)
	return folder
end

local function write(player: Player, state: { [string]: any })
	local folder = ensure(player)
	local coins = folder:FindFirstChild(GameConfig.theme.currencyName)
	if coins and coins:IsA("StringValue") and typeof(state.cash) == "number" then
		coins.Value = Format.abbrev(state.cash)
	end
	local critters = folder:FindFirstChild(GameConfig.theme.pluralNoun)
	if critters and critters:IsA("IntValue") and typeof(state.slotsUsed) == "number" then
		critters.Value = state.slotsUsed
	end
	local rebirths = folder:FindFirstChild("Rebirths")
	if rebirths and rebirths:IsA("IntValue") and typeof(state.rebirths) == "number" then
		rebirths.Value = state.rebirths
	end
end

function LeaderstatsService.Init(dependencies: Deps)
	deps = dependencies
	IncomeService.addStateProvider(function(player, state)
		write(player, state)
	end)
end

function LeaderstatsService.Start()
	if started then
		return
	end
	started = true
	Players.PlayerAdded:Connect(function(player: Player)
		ensure(player)
	end)
	for _, player in Players:GetPlayers() do
		ensure(player)
	end
	local d = deps
	if d then
		d.Log.info(TAG, "started", {})
	end
end

return LeaderstatsService
