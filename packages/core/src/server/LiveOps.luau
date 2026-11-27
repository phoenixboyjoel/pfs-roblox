--!strict
-- LiveOps: scheduled and admin-triggered events (admin abuse, weekend boosts) with
-- cross-server sync and Roblox Events attribution.
--
--   LiveOps.schedule({ name = "LavaHour", startsAt = t0, endsAt = t0 + 3600,
--       mutationBoost = { Lava = 0.25 }, luckBoost = 2, incomeBoost = 1.5, banner = "LAVA HOUR!" })
--   LiveOps.start("LavaHour") / LiveOps.stop("LavaHour")  -- admin toggles, all servers
--   LiveOps.active() -> { Event }   LiveOps.luck() / LiveOps.income() -> combined multipliers
--
-- Time is `workspace:GetServerTimeNow()` so every server flips at the same second. Manual
-- start/stop goes over MessagingService topic `PFS_LiveOps` under pcall; when messaging is
-- unavailable the toggle still applies to this server (per-server fallback). mutationBoost
-- values are roll chances (0..1) that LiveOps pushes into `Mutations.setEventOdds` while the
-- event runs, and clears when it ends.

local MessagingService = game:GetService("MessagingService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local LiveOps = {}

export type Event = {
	name: string,
	-- Unix seconds (server time). Manual events use startsAt = 0 and endsAt = math.huge until
	-- stopped, or a `durationSeconds` when started by admin.
	startsAt: number,
	endsAt: number,
	-- mutation name -> roll chance while active (0..1). Event-only tiers must be registered
	-- with Mutations.registerEvent first.
	mutationBoost: { [string]: number }?,
	-- Multiplies luck on every roll (>= 1).
	luckBoost: number?,
	-- Multiplies income (>= 1).
	incomeBoost: number?,
	-- HUD banner text (no URLs / social handles, ARCHITECTURE §4).
	banner: string?,
	-- Default length when started manually without a duration.
	durationSeconds: number?,
}

export type Deps = {
	Analytics: {
		custom: (player: Player, name: string, value: number?, fields: { [string]: any }?) -> (),
	},
	Log: {
		info: (tag: string, msg: string, data: any?) -> (),
		warn: (tag: string, msg: string, data: any?) -> (),
		error: (tag: string, msg: string, data: any?) -> (),
	},
	Mutations: {
		setEventOdds: (name: string, chance: number) -> (),
		clearEventOdds: (name: string?) -> (),
		isKnown: (name: string) -> boolean,
	}?,
	Net: {
		defineEvent: (name: string, schema: { any }, opts: any?) -> any,
		onClientReady: ((fn: (player: Player) -> ()) -> any)?,
	}?,
	DataService: any?,
	Config: any?,
	AntiExploit: any?,
	RateLimiter: any?,
}

type Message = {
	v: number,
	op: "start" | "stop",
	name: string,
	endsAt: number?,
	startsAt: number?,
	from: string,
}

local TAG = "LiveOps"
local TOPIC = "PFS_LiveOps"
local EVENT_NAME = "LiveOps_State"
local DEFAULT_MANUAL_DURATION = 3600
local TICK = 1

local events: { [string]: Event } = {}
local order: { string } = {}
local activeSet: { [string]: boolean } = {}
local deps: Deps? = nil
local listeners: { (active: { Event }) -> () } = {}
local netEvent: any = nil
local subscription: RBXScriptConnection? = nil
local loopThread: thread? = nil
local messagingOk = false
local started = false

local function requireDeps(): Deps
	if deps == nil then
		error("LiveOps.Init must run before use", 3)
	end
	return deps :: Deps
end

local function now(): number
	return workspace:GetServerTimeNow()
end

local function isWindowActive(event: Event, t: number): boolean
	return t >= event.startsAt and t < event.endsAt
end

local function toClient(event: Event): { [string]: any }
	return {
		name = event.name,
		startsAt = event.startsAt,
		endsAt = event.endsAt,
		banner = event.banner,
		luckBoost = event.luckBoost or 1,
		incomeBoost = event.incomeBoost or 1,
		mutationBoost = event.mutationBoost,
	}
end

local function activeList(): { Event }
	local list = {}
	for _, name in order do
		if activeSet[name] then
			table.insert(list, events[name])
		end
	end
	return list
end

local function applyMutationOdds()
	local d = requireDeps()
	if d.Mutations == nil then
		return
	end
	-- Recompute from scratch: highest chance wins when two events boost the same tier.
	d.Mutations.clearEventOdds(nil)
	local merged: { [string]: number } = {}
	for _, event in activeList() do
		if event.mutationBoost ~= nil then
			for name, chance in event.mutationBoost do
				if d.Mutations.isKnown(name) then
					merged[name] = math.max(merged[name] or 0, chance)
				else
					d.Log.warn(
						TAG,
						"mutationBoost for unknown mutation (register it first)",
						{ name = name }
					)
				end
			end
		end
	end
	for name, chance in merged do
		d.Mutations.setEventOdds(name, chance)
	end
end

local function broadcastState()
	local list = activeList()
	for _, fn in listeners do
		task.spawn(fn, list)
	end
	if netEvent ~= nil then
		local payload = {}
		for _, event in list do
			table.insert(payload, toClient(event))
		end
		pcall(function()
			netEvent:FireAllClients(payload)
		end)
	end
end

local function logAll(eventName: string, value: any)
	local d = requireDeps()
	for _, player in Players:GetPlayers() do
		d.Analytics.custom(player, eventName, 1, { name = value })
	end
end

local function setActive(name: string, active: boolean)
	local d = requireDeps()
	local event = events[name]
	if event == nil then
		return
	end
	if (activeSet[name] == true) == active then
		return
	end
	if active then
		activeSet[name] = true
	else
		activeSet[name] = nil
	end
	applyMutationOdds()
	d.Log.info(
		TAG,
		if active then "event started" else "event ended",
		{ name = name, endsAt = event.endsAt }
	)
	logAll(if active then "LiveOpsStarted" else "LiveOpsEnded", name)
	broadcastState()
end

-- Evaluate every event's window against server time (the Heartbeat-free 1s loop).
local function evaluate()
	local t = now()
	for _, name in order do
		local event = events[name]
		setActive(name, isWindowActive(event, t))
	end
end

--------------------------------------------------------------------------------
-- Cross-server
--------------------------------------------------------------------------------

local function publish(message: Message)
	if not messagingOk then
		return
	end
	local okPublish, err = pcall(function()
		MessagingService:PublishAsync(TOPIC, message)
	end)
	if not okPublish then
		requireDeps().Log.warn(
			TAG,
			"PublishAsync failed (per-server fallback)",
			{ err = tostring(err) }
		)
	end
end

local function onMessage(packet: { Data: any, Sent: number })
	local d = requireDeps()
	local data = packet.Data
	if type(data) ~= "table" or data.v ~= 1 or type(data.name) ~= "string" then
		return
	end
	if data.from == game.JobId then
		return
	end
	local event = events[data.name]
	if event == nil then
		d.Log.warn(TAG, "message for unknown event", { name = data.name })
		return
	end
	if data.op == "start" then
		event.startsAt = if type(data.startsAt) == "number" then data.startsAt else now()
		event.endsAt = if type(data.endsAt) == "number" then data.endsAt else math.huge
	elseif data.op == "stop" then
		event.endsAt = now()
	end
	evaluate()
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

-- Register an event. Windows in the past simply never activate; windows that are live now
-- activate on the next tick (or immediately after Start).
function LiveOps.schedule(event: Event): Event
	assert(
		type(event) == "table" and type(event.name) == "string" and #event.name > 0,
		"LiveOps.schedule: name required"
	)
	assert(
		type(event.startsAt) == "number" and type(event.endsAt) == "number",
		"LiveOps.schedule: startsAt/endsAt required"
	)
	if event.luckBoost ~= nil then
		assert(event.luckBoost >= 1, "LiveOps.schedule: luckBoost must be >= 1")
	end
	if event.incomeBoost ~= nil then
		assert(event.incomeBoost >= 1, "LiveOps.schedule: incomeBoost must be >= 1")
	end
	if event.mutationBoost ~= nil then
		for name, chance in event.mutationBoost do
			assert(
				type(name) == "string" and type(chance) == "number" and chance >= 0 and chance <= 1,
				"mutationBoost chance 0..1"
			)
		end
	end
	if events[event.name] == nil then
		table.insert(order, event.name)
	end
	events[event.name] = event
	if started then
		evaluate()
	end
	return event
end

function LiveOps.get(name: string): Event?
	return events[name]
end

function LiveOps.names(): { string }
	return table.clone(order)
end

function LiveOps.active(): { Event }
	return activeList()
end

function LiveOps.isActive(name: string): boolean
	return activeSet[name] == true
end

-- Admin toggle: start now for `durationSeconds` (default event.durationSeconds or 1h), on
-- every server when MessagingService is reachable.
function LiveOps.start(name: string, durationSeconds: number?): boolean
	local d = requireDeps()
	local event = events[name]
	if event == nil then
		d.Log.warn(TAG, "start for unknown event", { name = name })
		return false
	end
	local t = now()
	local duration = durationSeconds or event.durationSeconds or DEFAULT_MANUAL_DURATION
	event.startsAt = t
	event.endsAt = t + math.max(1, duration)
	evaluate()
	publish({
		v = 1,
		op = "start",
		name = name,
		startsAt = event.startsAt,
		endsAt = event.endsAt,
		from = game.JobId,
	})
	return true
end

function LiveOps.stop(name: string): boolean
	local d = requireDeps()
	local event = events[name]
	if event == nil then
		d.Log.warn(TAG, "stop for unknown event", { name = name })
		return false
	end
	event.endsAt = now()
	evaluate()
	publish({ v = 1, op = "stop", name = name, from = game.JobId })
	return true
end

-- Combined luck multiplier of all active events (product; 1 when none).
function LiveOps.luck(): number
	local mult = 1
	for _, event in activeList() do
		mult *= event.luckBoost or 1
	end
	return mult
end

-- Combined income multiplier of all active events (product; 1 when none).
function LiveOps.income(): number
	local mult = 1
	for _, event in activeList() do
		mult *= event.incomeBoost or 1
	end
	return mult
end

-- Seconds until the earliest active event ends (0 when none), for the HUD.
function LiveOps.remaining(): number
	local t = now()
	local best = 0
	for _, event in activeList() do
		local left = event.endsAt - t
		if best == 0 or left < best then
			best = left
		end
	end
	return math.max(0, best)
end

function LiveOps.onChanged(fn: (active: { Event }) -> ()): () -> ()
	table.insert(listeners, fn)
	return function()
		local i = table.find(listeners, fn)
		if i then
			table.remove(listeners, i)
		end
	end
end

-- Plain-data state for one client (join catch-up).
function LiveOps.snapshot(): { { [string]: any } }
	local payload = {}
	for _, event in activeList() do
		table.insert(payload, toClient(event))
	end
	return payload
end

-- Roblox Events attribution: the EventId a player joined through, if any.
function LiveOps.joinEventId(player: Player): string?
	local okJoin, joinData = pcall(function()
		return player:GetJoinData()
	end)
	if not okJoin or type(joinData) ~= "table" then
		return nil
	end
	local data: any = joinData
	local context = data.GameJoinContext
	if type(context) == "table" and type(context.EventId) == "string" and #context.EventId > 0 then
		return context.EventId
	end
	-- Older payload shape, kept for safety.
	if type(data.EventId) == "string" and #data.EventId > 0 then
		return data.EventId
	end
	return nil
end

--------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------

function LiveOps.Init(dependencies: Deps, scheduled: { Event }?)
	assert(
		type(dependencies) == "table" and dependencies.Log ~= nil and dependencies.Analytics ~= nil,
		"LiveOps.Init: deps.Log/Analytics required"
	)
	deps = dependencies
	if dependencies.Net ~= nil then
		local okEvent, event = pcall(
			dependencies.Net.defineEvent,
			EVENT_NAME,
			{},
			{ rate = { count = 1, perSeconds = 60 } }
		)
		if okEvent then
			netEvent = event
		else
			dependencies.Log.warn(TAG, "Net.defineEvent failed", { err = tostring(event) })
		end
	end
	if scheduled ~= nil then
		for _, event in scheduled do
			LiveOps.schedule(event)
		end
	end
end

local function bindPlayer(player: Player)
	local d = requireDeps()
	local eventId = LiveOps.joinEventId(player)
	if eventId ~= nil then
		d.Analytics.custom(player, "JoinedFromEvent", 1, { eventId = eventId })
		d.Log.info(TAG, "joined from Roblox event", { userId = player.UserId, eventId = eventId })
	end
	local net = d.Net
	if netEvent ~= nil and (net == nil or net.onClientReady == nil) then
		-- No readiness signal available: best-effort delayed snapshot (legacy behaviour).
		task.delay(2, function()
			LiveOps.sendTo(player)
		end)
	end
end

-- Pushes the current snapshot to one player (on client ready, or on demand).
function LiveOps.sendTo(player: Player)
	if netEvent == nil or player.Parent == nil then
		return
	end
	pcall(function()
		netEvent:FireClient(player, LiveOps.snapshot())
	end)
end

function LiveOps.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()

	-- Subscribe in the background. SubscribeAsync yields, and in an unpublished Studio place it
	-- never returns: Bootstrap runs every Start in sequence, so waiting here left PlotService and
	-- every game service unstarted (no plot, empty belt, no boot marker). Until the subscription
	-- lands `messagingOk` is false and events stay per-server, exactly as on a failed subscribe.
	task.spawn(function()
		local okSub, result = pcall(function()
			return MessagingService:SubscribeAsync(TOPIC, onMessage)
		end)
		if not okSub then
			d.Log.warn(
				TAG,
				"SubscribeAsync failed; events are per-server only",
				{ err = tostring(result) }
			)
			return
		end
		if deps == nil then
			-- LiveOps.reset() ran while the subscribe was in flight.
			(result :: RBXScriptConnection):Disconnect()
			return
		end
		subscription = result
		messagingOk = true
		d.Log.info(TAG, "messaging subscribed")
	end)

	Players.PlayerAdded:Connect(bindPlayer)
	for _, player in Players:GetPlayers() do
		bindPlayer(player)
	end
	-- One-shot join snapshot once the client's listeners exist (review P1-9).
	if d.Net ~= nil and (d.Net :: any).onClientReady ~= nil then
		(d.Net :: any).onClientReady(function(player: Player)
			LiveOps.sendTo(player)
		end)
	end

	evaluate()
	loopThread = task.spawn(function()
		while true do
			task.wait(TICK)
			local okEval, err = pcall(function()
				evaluate()
			end)
			if not okEval then
				d.Log.error(TAG, "evaluate failed", { err = tostring(err) })
			end
		end
	end)
	if RunService:IsStudio() then
		d.Log.info(TAG, "Studio: MessagingService only reaches this session")
	end
	d.Log.info(TAG, "started", { events = order, messaging = messagingOk })
end

function LiveOps.reset()
	if loopThread ~= nil then
		pcall(task.cancel, loopThread)
		loopThread = nil
	end
	if subscription ~= nil then
		pcall(function()
			(subscription :: RBXScriptConnection):Disconnect()
		end)
		subscription = nil
	end
	if deps ~= nil and (deps :: Deps).Mutations ~= nil then
		((deps :: Deps).Mutations :: any).clearEventOdds(nil)
	end
	table.clear(events)
	table.clear(order)
	table.clear(activeSet)
	table.clear(listeners)
	netEvent = nil
	deps = nil
	messagingOk = false
	started = false
end

return LiveOps
