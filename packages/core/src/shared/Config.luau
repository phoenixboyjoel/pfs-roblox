--!strict
-- Config: one dotted-path accessor over `Config.defaults` deep-merged with the game's
-- `src/shared/GameConfig.luau`. The game table wins; arrays replace rather than merge (a game
-- that lists 5 rarity tiers should not inherit a 6th from core).
--
-- Usage (server Bootstrap, before any service Init):
--   Config.load(ReplicatedStorage.Game.Shared.GameConfig)
--   local base = Config.require("economy.rebirthBase")
--
-- `Config.loadTable` takes a plain table so Lune tests and tools can use the same merge.
-- Pure: nothing here touches Roblox globals at load time.

local Config = {}

export type Table = { [string]: any }

-- Core defaults. Every key a core module reads must exist here so `Config.get` never returns
-- nil for core paths; games override what they need in GameConfig.
Config.defaults = {
	game = {
		name = "Untitled Prototype",
		slug = "untitled",
		universeId = 0,
		placeId = 0,
		groupId = 0,
	},
	server = {
		size = 6,
	},
	data = {
		storeName = "PlayerData_v1",
		autosaveSeconds = 300,
		loadTimeoutSeconds = 30,
	},
	economy = {
		cap = 1e30,
		startingCash = 0,
		rebirthBase = 10_000,
		rebirthGrowth = 2.5,
		rebirthMultStep = 0.5,
		offlineCapHours = 8,
		offlineRate = 0.5,
	},
	spawn = {
		periodSeconds = 10,
		startingSlots = 4,
		maxSlots = 12,
	},
	lock = {
		baseSeconds = 60,
		perRebirthSeconds = 10,
		vipBonusSeconds = 30,
	},
	theft = {
		newbieAuraHours = 24,
		capPerVictimPerDay = 3,
		carrySpeedMultiplier = 0.7,
	},
	net = {
		defaultRate = { count = 20, perSeconds = 5 },
		waitForRemoteSeconds = 30,
	},
	antiExploit = {
		kickThreshold = 100,
		halfLifeSeconds = 60,
		nonceTtlSeconds = 30,
		currencyJumpMultiplier = 25,
		kickMessage = "Disconnected for suspicious activity.",
	},
	monetization = {
		-- Product ids deliberately removed from the catalog; only these unknown-id receipts are
		-- acknowledged (Monetization.processReceipt). Everything else unknown is retried.
		retiredProductIds = {},
	},
	codes = {
		attemptsPerMinute = 5,
		storeName = "CodeRedeemCounts_v1",
	},
	analytics = {
		enabledInStudio = false,
	},
	admin = {
		userIds = {},
	},
	audio = {
		masterVolume = 0.8,
		sfxVolume = 1,
		musicVolume = 0.5,
	},
}

local merged: Table? = nil
local loadedFrom = "none"

local function isArray(t: { [any]: any }): boolean
	local n = #t
	if n == 0 then
		return next(t) == nil
	end
	return next(t, n) == nil
end

local function deepCopy(value: any): any
	if typeof(value) ~= "table" then
		return value
	end
	local out = {}
	for key, child in value do
		out[key] = deepCopy(child)
	end
	return out
end

-- Returns a new table: `over` merged onto `base`. Arrays and non-table values replace.
function Config.merge(base: Table, over: Table): Table
	local out: Table = deepCopy(base)
	for key, value in over do
		local existing = out[key]
		if
			typeof(value) == "table"
			and typeof(existing) == "table"
			and not isArray(value)
			and not isArray(existing)
		then
			out[key] = Config.merge(existing, value)
		else
			out[key] = deepCopy(value)
		end
	end
	return out
end

local function resolve(root: any, path: string): any
	local node = root
	for segment in string.gmatch(path, "[^%.]+") do
		if typeof(node) ~= "table" then
			return nil
		end
		node = node[segment]
	end
	return node
end

-- Loads from a plain table. Calling it again replaces the previous config (tests, hot reload).
function Config.loadTable(gameConfig: Table, source: string?)
	assert(typeof(gameConfig) == "table", "Config.loadTable: gameConfig must be a table")
	merged = Config.merge(Config.defaults, gameConfig)
	loadedFrom = source or "table"
end

-- Loads from the game's GameConfig ModuleScript. Errors loudly if the module fails: a broken
-- config should stop the server at boot, not produce a silently-default game.
function Config.load(gameConfigModule: ModuleScript)
	local ok, result = pcall(function()
		return (require :: any)(gameConfigModule)
	end)
	if not ok then
		error(`Config.load: GameConfig failed to load: {tostring(result)}`, 2)
	end
	if typeof(result) ~= "table" then
		error(`Config.load: GameConfig must return a table, got {typeof(result)}`, 2)
	end
	Config.loadTable(result, gameConfigModule:GetFullName())
end

function Config.isLoaded(): boolean
	return merged ~= nil
end

function Config.source(): string
	return loadedFrom
end

-- Dotted-path read. Before `load`, reads fall through to defaults so shared modules can be
-- required in any order; after `load`, reads the merged table.
function Config.get(path: string): any
	return resolve(merged or Config.defaults, path)
end

-- Like get but errors when the value is nil.
function Config.require(path: string): any
	local value = Config.get(path)
	if value == nil then
		error(`Config.require: missing "{path}" (loaded from {loadedFrom})`, 2)
	end
	return value
end

function Config.getNumber(path: string, default: number?): number
	local value = Config.get(path)
	if typeof(value) == "number" then
		return value
	end
	if default ~= nil then
		return default
	end
	error(`Config.getNumber: "{path}" is {typeof(value)}, expected number`, 2)
end

function Config.getString(path: string, default: string?): string
	local value = Config.get(path)
	if typeof(value) == "string" then
		return value
	end
	if default ~= nil then
		return default
	end
	error(`Config.getString: "{path}" is {typeof(value)}, expected string`, 2)
end

function Config.getBool(path: string, default: boolean?): boolean
	local value = Config.get(path)
	if typeof(value) == "boolean" then
		return value
	end
	if default ~= nil then
		return default
	end
	error(`Config.getBool: "{path}" is {typeof(value)}, expected boolean`, 2)
end

function Config.getTable(path: string): Table
	local value = Config.get(path)
	if typeof(value) == "table" then
		return value
	end
	error(`Config.getTable: "{path}" is {typeof(value)}, expected table`, 2)
end

-- Runtime override (Admin `!mult`, LiveOps boosts). Creates intermediate tables. Not persisted.
function Config.override(path: string, value: any)
	if merged == nil then
		merged = deepCopy(Config.defaults)
	end
	local node: any = merged
	local segments = {}
	for segment in string.gmatch(path, "[^%.]+") do
		table.insert(segments, segment)
	end
	assert(#segments > 0, "Config.override: empty path")
	for index = 1, #segments - 1 do
		local key = segments[index]
		if typeof(node[key]) ~= "table" then
			node[key] = {}
		end
		node = node[key]
	end
	node[segments[#segments]] = value
end

-- Snapshot of the whole merged config (deep copy; safe to hand to the client or to log).
function Config.snapshot(): Table
	return deepCopy(merged or Config.defaults)
end

return Config
