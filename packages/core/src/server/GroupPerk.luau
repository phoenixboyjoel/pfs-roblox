--!strict
-- GroupPerk: the evergreen "join the group" perk (luck +10% / shop discount).
--
--   GroupPerk.Init({ groupId = 123, perk = { luckMult = 1.1, shopDiscount = 0.05 }, deps = deps })
--   GroupPerk.isMember(player)  -- cached 5 min; `player:IsInGroupAsync` under pcall
--   GroupPerk.luck(player) -> 1.1 or 1       GroupPerk.discount(player) -> 0.05 or 0
--   GroupPerk.onChanged(fn(player, isMember))
--
-- With groupId 0 (group not created yet) every check is false and nothing is granted, so
-- the template ships safely before the group exists. The first time a member is seen the
-- optional one-shot `welcome` bonus runs once per profile (`Data.Flags.groupWelcome`).

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local GroupPerk = {}

export type Perk = {
	-- Multiplier on luck rolls (>= 1). Research default: +10%.
	luckMult: number?,
	-- Fractional discount on cash-priced shop items (0..1).
	shopDiscount: number?,
	-- Extra income multiplier (>= 1), optional.
	incomeMult: number?,
	-- One-shot welcome bonus the first time membership is seen (cash, applied by the game).
	welcome: ((player: Player) -> ())?,
}

export type Deps = {
	DataService: {
		get: (player: Player) -> any?,
		update: (player: Player, fn: (data: any) -> ()) -> boolean?,
	}?,
	Analytics: {
		custom: (player: Player, name: string, value: number?, fields: { [string]: any }?) -> (),
	}?,
	Log: {
		info: (tag: string, msg: string, data: any?) -> (),
		warn: (tag: string, msg: string, data: any?) -> (),
		error: (tag: string, msg: string, data: any?) -> (),
	},
	Net: any?,
	Config: any?,
	AntiExploit: any?,
	RateLimiter: any?,
}

export type Options = {
	groupId: number,
	perk: Perk?,
	deps: Deps,
	-- Cache lifetime in seconds (default 300).
	cacheSeconds: number?,
}

local TAG = "GroupPerk"
local DEFAULT_CACHE = 300
local RECHECK_TICK = 30

local groupId = 0
local perk: Perk = {}
local deps: Deps? = nil
local cacheSeconds = DEFAULT_CACHE
local cache: { [Player]: { member: boolean, at: number } } = {}
local inflight: { [Player]: boolean } = {}
local listeners: { (player: Player, isMember: boolean) -> () } = {}
local loopThread: thread? = nil
local started = false

local function requireDeps(): Deps
	if deps == nil then
		error("GroupPerk.Init must run before use", 3)
	end
	return deps :: Deps
end

local function fire(player: Player, isMember: boolean)
	for _, fn in listeners do
		task.spawn(fn, player, isMember)
	end
end

local function query(player: Player): boolean?
	local okCall, result = pcall(function()
		return player:IsInGroupAsync(groupId)
	end)
	if not okCall then
		requireDeps().Log.warn(
			TAG,
			"IsInGroupAsync failed",
			{ userId = player.UserId, err = tostring(result) }
		)
		return nil
	end
	return result == true
end

local function welcomeIfNew(player: Player)
	local d = requireDeps()
	if perk.welcome == nil or d.DataService == nil then
		return
	end
	local profile = d.DataService.get(player)
	if profile == nil or type(profile.Data) ~= "table" then
		return
	end
	local flags = profile.Data.Flags
	if type(flags) == "table" and flags.groupWelcome then
		return
	end
	-- Pre-mark before granting so a double check can never double-grant.
	pcall(d.DataService.update, player, function(data: any)
		if type(data.Flags) ~= "table" then
			data.Flags = {}
		end
		data.Flags.groupWelcome = os.time()
	end)
	local hook = perk.welcome :: (Player) -> ()
	local okWelcome, err = pcall(function()
		hook(player)
	end)
	if not okWelcome then
		d.Log.error(TAG, "welcome hook failed", { userId = player.UserId, err = tostring(err) })
	end
	if d.Analytics ~= nil then
		d.Analytics.custom(player, "GroupPerkGranted", 1, { groupId = groupId })
	end
	d.Log.info(TAG, "welcome bonus granted", { userId = player.UserId })
end

-- Refresh membership now (yields). Returns the fresh value, or the cached/false value on error.
function GroupPerk.refresh(player: Player): boolean
	if groupId <= 0 or deps == nil then
		return false
	end
	if inflight[player] then
		local c = cache[player]
		return if c then c.member else false
	end
	inflight[player] = true
	local fresh = query(player)
	inflight[player] = nil
	if fresh == nil then
		local c = cache[player]
		return if c then c.member else false
	end
	local previous = cache[player]
	cache[player] = { member = fresh, at = os.clock() }
	if previous == nil or previous.member ~= fresh then
		fire(player, fresh)
		if fresh then
			welcomeIfNew(player)
		end
	end
	return fresh
end

-- Cached membership (5 min). Never yields: a stale/absent entry returns the last value (or
-- false) and schedules a background refresh.
function GroupPerk.isMember(player: Player): boolean
	if groupId <= 0 or deps == nil then
		return false
	end
	local c = cache[player]
	if c ~= nil and os.clock() - c.at < cacheSeconds then
		return c.member
	end
	if not inflight[player] and player.Parent ~= nil then
		task.spawn(GroupPerk.refresh, player)
	end
	return if c then c.member else false
end

function GroupPerk.luck(player: Player): number
	if perk.luckMult == nil or not GroupPerk.isMember(player) then
		return 1
	end
	return math.max(1, perk.luckMult :: number)
end

function GroupPerk.discount(player: Player): number
	if perk.shopDiscount == nil or not GroupPerk.isMember(player) then
		return 0
	end
	return math.clamp(perk.shopDiscount :: number, 0, 1)
end

function GroupPerk.income(player: Player): number
	if perk.incomeMult == nil or not GroupPerk.isMember(player) then
		return 1
	end
	return math.max(1, perk.incomeMult :: number)
end

function GroupPerk.onChanged(fn: (player: Player, isMember: boolean) -> ()): () -> ()
	table.insert(listeners, fn)
	return function()
		local i = table.find(listeners, fn)
		if i then
			table.remove(listeners, i)
		end
	end
end

function GroupPerk.groupId(): number
	return groupId
end

function GroupPerk.perk(): Perk
	return perk
end

-- Admin/test: force the cached value (e.g. simulate membership in Studio).
function GroupPerk.override(player: Player, isMember: boolean)
	local previous = cache[player]
	cache[player] = { member = isMember, at = os.clock() + 1e9 }
	if previous == nil or previous.member ~= isMember then
		fire(player, isMember)
	end
end

--------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------

function GroupPerk.Init(options: Options)
	assert(
		type(options) == "table" and type(options.groupId) == "number",
		"GroupPerk.Init: groupId required"
	)
	assert(
		type(options.deps) == "table" and options.deps.Log ~= nil,
		"GroupPerk.Init: deps.Log required"
	)
	groupId = math.max(0, math.floor(options.groupId))
	perk = options.perk or {}
	deps = options.deps
	cacheSeconds = math.max(30, options.cacheSeconds or DEFAULT_CACHE)
	if groupId == 0 then
		options.deps.Log.warn(TAG, "groupId is 0: perk disabled until the group exists")
	end
end

local function bindPlayer(player: Player)
	task.spawn(function()
		-- Let the profile load so the welcome flag is readable.
		local d = requireDeps()
		if d.DataService ~= nil then
			for _ = 1, 50 do
				if player.Parent == nil then
					return
				end
				if d.DataService.get(player) ~= nil then
					break
				end
				task.wait(0.2)
			end
		end
		if player.Parent ~= nil then
			GroupPerk.refresh(player)
		end
	end)
end

function GroupPerk.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	if groupId > 0 then
		Players.PlayerAdded:Connect(bindPlayer)
		for _, player in Players:GetPlayers() do
			bindPlayer(player)
		end
		loopThread = task.spawn(function()
			while true do
				task.wait(RECHECK_TICK)
				for _, player in Players:GetPlayers() do
					local c = cache[player]
					if c == nil or os.clock() - c.at >= cacheSeconds then
						task.spawn(GroupPerk.refresh, player)
					end
				end
			end
		end)
	end
	Players.PlayerRemoving:Connect(function(player: Player)
		cache[player] = nil
		inflight[player] = nil
	end)
	if RunService:IsStudio() then
		d.Log.info(TAG, "Studio: IsInGroupAsync uses the signed-in test account")
	end
	d.Log.info(TAG, "started", { groupId = groupId })
end

function GroupPerk.reset()
	if loopThread ~= nil then
		pcall(task.cancel, loopThread)
		loopThread = nil
	end
	groupId = 0
	perk = {}
	deps = nil
	cacheSeconds = DEFAULT_CACHE
	table.clear(cache)
	table.clear(inflight)
	table.clear(listeners)
	started = false
end

return GroupPerk
