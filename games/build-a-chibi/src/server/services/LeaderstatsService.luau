--!strict
-- LeaderstatsService: the classic `leaderstats` folder, so progress is visibly competitive in
-- the player list (trend-prototype table stakes; "no leaderstats" is a FAIL in its section 8).
-- Display only: values are copied from the profile once a second and nothing reads them back.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local GameState = require(script.Parent.GameState)

local LeaderstatsService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
}

local TAG = "Leaderstats"
local REFRESH_SECONDS = 1

-- TODO(joel): the three column names are placeholder copy.
local COLUMN_FIGURES = GameConfig.theme.pluralNoun
local COLUMN_REBIRTHS = "Rebirths"
local COLUMN_CASH = GameConfig.theme.currencyName

local deps: Deps? = nil
local started = false

local function requireDeps(): Deps
	assert(deps, "LeaderstatsService.Init must run before use")
	return deps :: Deps
end

-- NumberValue for every column: one type keeps the update path trivial, and Coins can pass the
-- IntValue range anyway.
local function column(folder: Folder, name: string)
	local stat = Instance.new("NumberValue")
	stat.Name = name
	stat.Parent = folder
end

local function ensure(player: Player): Folder
	local existing = player:FindFirstChild("leaderstats")
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = "leaderstats"
	-- Created first, so it is the leading column. It is the lifetime count of figures built
	-- (profile Stats.figures), not the number currently on display.
	column(folder, COLUMN_FIGURES)
	column(folder, COLUMN_REBIRTHS)
	column(folder, COLUMN_CASH)
	folder.Parent = player
	return folder
end

local function setValue(folder: Folder, name: string, value: number)
	local stat = folder:FindFirstChild(name)
	if stat and stat:IsA("NumberValue") and stat.Value ~= value then
		stat.Value = value
	end
end

-- Copies one player's numbers from their profile (no-op until the profile has loaded).
function LeaderstatsService.refresh(player: Player)
	local profile = requireDeps().DataService.get(player)
	if profile == nil then
		return
	end
	local data = profile.Data :: GameState.Profile
	local folder = ensure(player)
	setValue(folder, COLUMN_FIGURES, data.Stats.figures or 0)
	setValue(folder, COLUMN_REBIRTHS, data.Rebirths or 0)
	setValue(folder, COLUMN_CASH, math.floor(data.Cash or 0))
end

function LeaderstatsService.Init(dependencies: Deps)
	deps = dependencies
end

function LeaderstatsService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	d.DataService.onLoaded(function(player: Player)
		LeaderstatsService.refresh(player)
	end)
	task.spawn(function()
		while true do
			task.wait(REFRESH_SECONDS)
			for _, player in Players:GetPlayers() do
				local okRefresh, err = pcall(function()
					LeaderstatsService.refresh(player)
				end)
				if not okRefresh then
					d.Log.warn(TAG, "refresh failed", { err = tostring(err) })
				end
			end
		end
	end)
	d.Log.info(TAG, "started")
end

return LeaderstatsService
