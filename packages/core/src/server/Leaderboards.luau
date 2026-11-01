--!strict
-- Leaderboards: global (OrderedDataStore) and per-server top lists replicated to clients.
--
--   Leaderboards.define("Cash", { statKey = "Cash", topN = 100, refreshSeconds = 60 })
--   Leaderboards.submit("Cash", player, value)   -- per-player writes throttled to 1 per 60s
--   Leaderboards.top("Cash") -> { {userId, name, value} }
--
-- Global boards write with UpdateAsync and a max() merge (a stale server can never lower a
-- score), read with GetSortedAsync descending on a timer, and replicate through a Net event
-- named `Leaderboard_<name>` (schema-less server -> client push; clients never fire it).
-- Per-server boards are an in-memory table refreshed on the same timer. Every DataStore
-- call is pcall'd and logged. Writes go nowhere in Studio unless API access is enabled.

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Economy = require(ReplicatedStorage.PFS.Shared.Economy)

local Leaderboards = {}

export type Entry = { userId: number, name: string, value: number }

export type Options = {
	-- Profile stat read by `submitAll` (data[statKey]); submit() may be called directly instead.
	statKey: string,
	topN: number?,
	refreshSeconds: number?,
	global: boolean?,
	-- Per-player write throttle for global boards (seconds). Default 60.
	writeIntervalSeconds: number?,
	-- Scope suffix for a weekly/seasonal reset without a new name, e.g. "w44".
	scope: string?,
	-- Values are floored to integers for OrderedDataStore; scale first for fractional stats.
	scale: number?,
}

export type Board = {
	name: string,
	statKey: string,
	topN: number,
	refreshSeconds: number,
	global: boolean,
	writeInterval: number,
	scale: number,
	store: OrderedDataStore?,
	cache: { Entry },
	-- per-server values when not global
	local_: { [number]: number },
	lastWrite: { [number]: number },
	pending: { [number]: number },
	lastRefresh: number,
	event: any?,
	listeners: { (entries: { Entry }) -> () },
}

export type Deps = {
	DataService: {
		get: (player: Player) -> any?,
	}?,
	Analytics: {
		custom: (player: Player, name: string, value: number?, fields: { [string]: any }?) -> (),
	}?,
	Log: {
		info: (tag: string, msg: string, data: any?) -> (),
		warn: (tag: string, msg: string, data: any?) -> (),
		error: (tag: string, msg: string, data: any?) -> (),
	},
	Net: {
		defineEvent: (name: string, schema: { any }, opts: any?) -> any,
		onClientReady: ((fn: (player: Player) -> ()) -> any)?,
	}?,
	Config: any?,
	AntiExploit: any?,
	RateLimiter: any?,
}

local TAG = "Leaderboards"
local DEFAULT_TOP_N = 100
local DEFAULT_REFRESH = 60
local DEFAULT_WRITE_INTERVAL = 60
local MAX_PAGE = 100
local STORE_PREFIX = "PFS_LB_"

local boards: { [string]: Board } = {}
local deps: Deps? = nil
local loopThread: thread? = nil
local nameCache: { [number]: string } = {}
local started = false

local function requireDeps(): Deps
	if deps == nil then
		error("Leaderboards.Init must run before use", 3)
	end
	return deps :: Deps
end

local function log(): any
	return requireDeps().Log
end

local function displayName(userId: number): string
	local cached = nameCache[userId]
	if cached ~= nil then
		return cached
	end
	local player = Players:GetPlayerByUserId(userId)
	if player ~= nil then
		nameCache[userId] = player.DisplayName
		return player.DisplayName
	end
	local okName, name = pcall(function()
		return Players:GetNameFromUserIdAsync(userId)
	end)
	local resolved = if okName and type(name) == "string" then name else `User {userId}`
	nameCache[userId] = resolved
	return resolved
end

local function eventName(name: string): string
	return `Leaderboard_{name}`
end

local function broadcast(board: Board)
	for _, fn in board.listeners do
		task.spawn(fn, board.cache)
	end
	if board.event ~= nil then
		local okFire, err = pcall(function()
			board.event:FireAllClients(board.cache)
		end)
		if not okFire then
			log().warn(TAG, "FireAllClients failed", { board = board.name, err = tostring(err) })
		end
	end
end

local function sameEntries(a: { Entry }, b: { Entry }): boolean
	if #a ~= #b then
		return false
	end
	for i, entry in a do
		local other = b[i]
		if entry.userId ~= other.userId or entry.value ~= other.value then
			return false
		end
	end
	return true
end

--------------------------------------------------------------------------------
-- Refresh
--------------------------------------------------------------------------------

local function refreshLocal(board: Board)
	local list: { Entry } = {}
	for userId, value in board.local_ do
		table.insert(list, { userId = userId, name = displayName(userId), value = value })
	end
	table.sort(list, function(x, y)
		return x.value > y.value
	end)
	if #list > board.topN then
		for i = #list, board.topN + 1, -1 do
			list[i] = nil
		end
	end
	local changed = not sameEntries(list, board.cache)
	board.cache = list
	if changed then
		broadcast(board)
	end
end

local function refreshGlobal(board: Board)
	local store = board.store
	if store == nil then
		return
	end
	local okPages, pages = pcall(function()
		return store:GetSortedAsync(false, math.min(board.topN, MAX_PAGE))
	end)
	if not okPages then
		log().warn(TAG, "GetSortedAsync failed", { board = board.name, err = tostring(pages) })
		return
	end
	local okPage, page = pcall(function()
		return (pages :: DataStorePages):GetCurrentPage()
	end)
	if not okPage or type(page) ~= "table" then
		log().warn(TAG, "GetCurrentPage failed", { board = board.name })
		return
	end
	local list: { Entry } = {}
	for _, item in page :: { any } do
		local userId = tonumber(item.key)
		local value = tonumber(item.value)
		if userId ~= nil and value ~= nil then
			table.insert(
				list,
				{ userId = userId, name = displayName(userId), value = value / board.scale }
			)
		end
		if #list >= board.topN then
			break
		end
	end
	local changed = not sameEntries(list, board.cache)
	board.cache = list
	if changed then
		broadcast(board)
	end
end

local function flushPending(board: Board, now: number, force: boolean?)
	local store = board.store
	if store == nil then
		return
	end
	for userId, value in board.pending do
		local last = board.lastWrite[userId] or -math.huge
		if not force and now - last < board.writeInterval then
			continue
		end
		board.pending[userId] = nil
		board.lastWrite[userId] = now
		local stored = Leaderboards.storedValue(value, board.scale)
		task.spawn(function()
			local okWrite, err = pcall(function()
				store:UpdateAsync(tostring(userId), function(old: any): (any, { number }?)
					local previous = tonumber(old) or 0
					if stored <= previous then
						return nil, nil -- no change; UpdateAsync skips the write
					end
					return stored, { userId }
				end)
			end)
			if not okWrite then
				log().warn(
					TAG,
					"UpdateAsync failed",
					{ board = board.name, userId = userId, err = tostring(err) }
				)
				-- Retry on the next flush.
				if board.pending[userId] == nil or board.pending[userId] < value then
					board.pending[userId] = value
				end
			end
		end)
	end
end

local function refresh(board: Board)
	if board.global then
		refreshGlobal(board)
	else
		refreshLocal(board)
	end
	board.lastRefresh = os.clock()
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

function Leaderboards.define(name: string, options: Options): Board
	assert(
		type(name) == "string" and string.match(name, "^[%w_]+$"),
		"Leaderboards.define: name must be alphanumeric"
	)
	assert(
		type(options) == "table" and type(options.statKey) == "string",
		"Leaderboards.define: options.statKey required"
	)
	local existing = boards[name]
	if existing ~= nil then
		return existing
	end
	local d = requireDeps()
	local global = options.global ~= false
	local board: Board = {
		name = name,
		statKey = options.statKey,
		topN = math.clamp(options.topN or DEFAULT_TOP_N, 1, MAX_PAGE),
		refreshSeconds = math.max(10, options.refreshSeconds or DEFAULT_REFRESH),
		global = global,
		writeInterval = math.max(6, options.writeIntervalSeconds or DEFAULT_WRITE_INTERVAL),
		scale = options.scale or 1,
		store = nil,
		cache = {},
		local_ = {},
		lastWrite = {},
		pending = {},
		lastRefresh = -math.huge,
		event = nil,
		listeners = {},
	}
	if global then
		local scope = options.scope or "v1"
		local okStore, store = pcall(function()
			return DataStoreService:GetOrderedDataStore(STORE_PREFIX .. name, scope)
		end)
		if okStore then
			board.store = store
		else
			d.Log.warn(
				TAG,
				"GetOrderedDataStore failed; board is per-server only",
				{ board = name, err = tostring(store) }
			)
			board.global = false
		end
	end
	if d.Net ~= nil then
		local okEvent, event = pcall(
			d.Net.defineEvent,
			eventName(name),
			{},
			{ rate = { count = 1, perSeconds = 60 } }
		)
		if okEvent then
			board.event = event
		else
			d.Log.warn(TAG, "Net.defineEvent failed", { board = name, err = tostring(event) })
		end
	end
	boards[name] = board
	return board
end

-- OrderedDataStore values must be integers ≤ 2^53 - 1 (review P2-4): Economy.orderedValue.
function Leaderboards.storedValue(value: number, scale: number?): number
	return Economy.orderedValue(value, scale)
end

-- Current cached top list (never yields). Empty until the first refresh.
function Leaderboards.top(name: string): { Entry }
	local board = boards[name]
	if board == nil then
		return {}
	end
	return table.clone(board.cache)
end

-- Record a value for the player. Global boards queue a throttled max() write; per-server
-- boards update immediately.
function Leaderboards.submit(name: string, player: Player, value: number)
	local board = boards[name]
	if board == nil then
		log().warn(TAG, "submit to unknown board", { board = name })
		return
	end
	if type(value) ~= "number" or value ~= value or value == math.huge then
		return
	end
	local v = math.max(0, value)
	local userId = player.UserId
	nameCache[userId] = player.DisplayName
	if board.global then
		local current = board.pending[userId]
		if current == nil or v > current then
			board.pending[userId] = v
		end
	else
		local previous = board.local_[userId] or 0
		if v > previous then
			board.local_[userId] = v
		end
	end
end

-- Read every online player's `statKey` from their profile and submit it.
function Leaderboards.submitAll(name: string)
	local d = requireDeps()
	local board = boards[name]
	if board == nil or d.DataService == nil then
		return
	end
	for _, player in Players:GetPlayers() do
		local profile = d.DataService.get(player)
		if profile ~= nil and type(profile.Data) == "table" then
			local value = profile.Data[board.statKey]
			if type(value) == "number" then
				Leaderboards.submit(name, player, value)
			end
		end
	end
end

-- Rank (1-based) of a user in the cached top list, or nil when outside it.
function Leaderboards.rankOf(name: string, userId: number): number?
	local board = boards[name]
	if board == nil then
		return nil
	end
	for i, entry in board.cache do
		if entry.userId == userId then
			return i
		end
	end
	return nil
end

function Leaderboards.onChanged(name: string, fn: (entries: { Entry }) -> ()): () -> ()
	local board = boards[name]
	if board == nil then
		error(`Leaderboards.onChanged: unknown board {name}`, 2)
	end
	table.insert(board.listeners, fn)
	return function()
		local i = table.find(board.listeners, fn)
		if i then
			table.remove(board.listeners, i)
		end
	end
end

-- Force a refresh now (admin `health`, tests). Yields on global boards.
function Leaderboards.refreshNow(name: string)
	local board = boards[name]
	if board ~= nil then
		flushPending(board, os.clock(), true)
		refresh(board)
	end
end

-- Push the cached lists to one player (on join, before the next broadcast).
function Leaderboards.sendTo(player: Player)
	for _, board in boards do
		if board.event ~= nil and #board.cache > 0 then
			pcall(function()
				board.event:FireClient(player, board.cache)
			end)
		end
	end
end

function Leaderboards.names(): { string }
	local list = {}
	for name in boards do
		table.insert(list, name)
	end
	table.sort(list)
	return list
end

--------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------

function Leaderboards.Init(dependencies: Deps)
	assert(
		type(dependencies) == "table" and dependencies.Log ~= nil,
		"Leaderboards.Init: deps.Log required"
	)
	deps = dependencies
end

function Leaderboards.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	-- One-shot join push once the client's listeners exist (review P1-9); a delayed send is
	-- only the fallback when Net has no readiness signal.
	local net = d.Net
	if net ~= nil and net.onClientReady ~= nil then
		local onReady = net.onClientReady :: (fn: (player: Player) -> ()) -> any
		onReady(Leaderboards.sendTo)
	else
		Players.PlayerAdded:Connect(function(player: Player)
			task.delay(3, Leaderboards.sendTo, player)
		end)
	end
	Players.PlayerRemoving:Connect(function(player: Player)
		for _, board in boards do
			if not board.global then
				-- Per-server boards keep leavers until refresh so "beat this score" stays visible.
				board.lastWrite[player.UserId] = nil
			end
		end
	end)
	loopThread = task.spawn(function()
		while true do
			task.wait(5)
			local now = os.clock()
			for _, board in boards do
				if board.global then
					Leaderboards.submitAll(board.name)
					flushPending(board, now)
				end
				if now - board.lastRefresh >= board.refreshSeconds then
					local okRefresh, err = pcall(function()
						refresh(board)
					end)
					if not okRefresh then
						d.Log.error(
							TAG,
							"refresh failed",
							{ board = board.name, err = tostring(err) }
						)
						board.lastRefresh = now
					end
				end
			end
		end
	end)
	if RunService:IsStudio() then
		d.Log.info(TAG, "Studio: OrderedDataStore needs API access enabled for global boards")
	end
	d.Log.info(TAG, "started", { boards = Leaderboards.names() })
end

function Leaderboards.reset()
	if loopThread ~= nil then
		pcall(task.cancel, loopThread)
		loopThread = nil
	end
	table.clear(boards)
	table.clear(nameCache)
	deps = nil
	started = false
end

return Leaderboards
