--!strict
-- Appointment: globally synchronized timers (the 5-minute restock) and lock countdowns.
--
-- Every server derives the same schedule from `workspace:GetServerTimeNow()` (Unix seconds,
-- synchronized across Roblox servers) and a shared epoch, so all servers restock in the
-- same second. The pure math (`phaseAt`, `remainingAt`, `indexAt`) has no Roblox
-- dependency and is what the Lune tests cover; Roblox services are only touched inside
-- methods, never at load time.
--
-- Server: `Appointment.new("Restock", 300):onTick(fn)` fires `fn` once per boundary from one
-- Heartbeat loop shared by every instance. Client: replicate `endsAt` numbers and read
-- them with `Appointment.remainingUntil(endsAt)` or `Appointment.fromEndsAt(endsAt)`.

local Appointment = {}
Appointment.__index = Appointment

export type TickFn = (index: number, skipped: number, boundaryAt: number) -> ()

export type Appointment = typeof(setmetatable(
	{} :: {
		name: string,
		period: number,
		epoch: number,
		_tickFns: { TickFn },
		_lastIndex: number,
		_destroyed: boolean,
	},
	Appointment
))

export type Countdown = {
	endsAt: number,
	-- Seconds left, never negative.
	remaining: (now: number?) -> number,
	-- Push endsAt later (negative shortens). Returns the new endsAt.
	extend: (seconds: number) -> number,
	isDone: (now: number?) -> boolean,
	-- Restart from now for `seconds`.
	reset: (seconds: number, now: number?) -> number,
}

-- Default epoch: Unix 0. Any server computing (now - 0) % period lands on the same boundary.
Appointment.DEFAULT_EPOCH = 0

local instances: { Appointment } = {}
local byName: { [string]: Appointment } = {}
local heartbeat: RBXScriptConnection? = nil
local clockOverride: (() -> number)? = nil

--------------------------------------------------------------------------------
-- Pure math
--------------------------------------------------------------------------------

local function checkPeriod(period: number)
	if type(period) ~= "number" or period ~= period or period <= 0 then
		error("Appointment: period must be a positive number", 3)
	end
end

-- Seconds elapsed into the current period at `now`.
function Appointment.phaseAt(now: number, period: number, epoch: number?): number
	checkPeriod(period)
	local e = epoch or Appointment.DEFAULT_EPOCH
	local phase = (now - e) % period
	if phase < 0 then
		phase += period
	end
	return phase
end

-- Seconds until the next boundary at `now` (period when exactly on a boundary).
function Appointment.remainingAt(now: number, period: number, epoch: number?): number
	return period - Appointment.phaseAt(now, period, epoch)
end

-- Integer period index at `now` (number of boundaries passed since epoch).
function Appointment.indexAt(now: number, period: number, epoch: number?): number
	checkPeriod(period)
	local e = epoch or Appointment.DEFAULT_EPOCH
	return math.floor((now - e) / period)
end

-- Absolute time of the next boundary after `now`.
function Appointment.nextBoundaryAt(now: number, period: number, epoch: number?): number
	return now + Appointment.remainingAt(now, period, epoch)
end

-- Progress through the current period in [0, 1).
function Appointment.progressAt(now: number, period: number, epoch: number?): number
	return Appointment.phaseAt(now, period, epoch) / period
end

-- Seconds left until an absolute `endsAt`, never negative (client HUD from a replicated number).
function Appointment.remainingUntil(endsAt: number, now: number?): number
	local t = now or Appointment.syncedNow()
	return math.max(0, endsAt - t)
end

--------------------------------------------------------------------------------
-- Clock
--------------------------------------------------------------------------------

-- Server-synchronized Unix time. Tests and previews can inject a clock with `setClock`.
-- Unix time of the next weekly window start strictly after `now`: weekday `weekdayUtc`
-- (0 = Sunday … 6 = Saturday) at `hourUtc`:`minuteUtc` UTC. Pure; no time-zone or DST logic
-- (callers state their window in UTC and document the DST shift).
function Appointment.nextWeeklyUtc(
	now: number,
	weekdayUtc: number,
	hourUtc: number,
	minuteUtc: number?
): number
	local DAY = 86400
	-- 1970-01-01 was a Thursday (weekday 4).
	local daysSinceEpoch = now // DAY
	local todayWeekday = (daysSinceEpoch + 4) % 7
	local deltaDays = (weekdayUtc - todayWeekday) % 7
	local offset = hourUtc * 3600 + (minuteUtc or 0) * 60
	local candidate = (daysSinceEpoch + deltaDays) * DAY + offset
	if candidate <= now then
		candidate += 7 * DAY
	end
	return candidate
end

function Appointment.syncedNow(): number
	if clockOverride ~= nil then
		return clockOverride()
	end
	return workspace:GetServerTimeNow()
end

-- Inject a clock (`nil` restores `workspace:GetServerTimeNow()`). Lune tests only.
function Appointment.setClock(fn: (() -> number)?)
	clockOverride = fn
end

--------------------------------------------------------------------------------
-- Shared Heartbeat loop (server)
--------------------------------------------------------------------------------

-- Roblox: each callback runs in its own thread so one slow handler cannot delay others.
-- Lune (no `task` global): run inline under pcall so the test harness still observes it.
local function dispatch(fn: TickFn, index: number, skipped: number, boundaryAt: number)
	local taskLib: any = task
	if taskLib ~= nil and type(taskLib.spawn) == "function" then
		taskLib.spawn(fn, index, skipped, boundaryAt)
		return
	end
	local okRun, err = pcall(function()
		fn(index, skipped, boundaryAt)
	end)
	if not okRun then
		warn(`[PFS] Appointment tick failed: {tostring(err)}`)
	end
end

local function step()
	local now = Appointment.syncedNow()
	for _, inst in instances do
		if inst._destroyed or #inst._tickFns == 0 then
			continue
		end
		local index = Appointment.indexAt(now, inst.period, inst.epoch)
		if index <= inst._lastIndex then
			continue
		end
		-- Advance before firing so a yielding or erroring callback can never double-fire.
		local skipped = index - inst._lastIndex - 1
		inst._lastIndex = index
		local boundaryAt = inst.epoch + index * inst.period
		for _, fn in table.clone(inst._tickFns) do
			dispatch(fn, index, skipped, boundaryAt)
		end
	end
end

local function ensureLoop()
	if heartbeat ~= nil then
		return
	end
	-- Outside Roblox (Lune tests) there is no Heartbeat; tests drive `Appointment.step()`.
	if typeof(game) ~= "Instance" then
		return
	end
	local RunService = (game :: any):GetService("RunService")
	heartbeat = RunService.Heartbeat:Connect(step)
end

local function stopLoopIfIdle()
	if heartbeat == nil then
		return
	end
	for _, inst in instances do
		if not inst._destroyed and #inst._tickFns > 0 then
			return
		end
	end
	heartbeat:Disconnect()
	heartbeat = nil
end

-- Manual tick for tests (no Heartbeat in Lune): evaluates every instance once.
function Appointment.step()
	step()
end

--------------------------------------------------------------------------------
-- Instances
--------------------------------------------------------------------------------

-- Create (or fetch by name) a synced timer. `periodSeconds` > 0; `epoch` defaults to 0.
function Appointment.new(name: string, periodSeconds: number, epoch: number?): Appointment
	checkPeriod(periodSeconds)
	local existing = byName[name]
	if existing and not existing._destroyed then
		return existing
	end
	local self = setmetatable({
		name = name,
		period = periodSeconds,
		epoch = epoch or Appointment.DEFAULT_EPOCH,
		_tickFns = {},
		_lastIndex = -math.huge,
		_destroyed = false,
	}, Appointment) :: Appointment
	table.insert(instances, self)
	byName[name] = self
	return self
end

function Appointment.get(name: string): Appointment?
	local inst = byName[name]
	if inst and not inst._destroyed then
		return inst
	end
	return nil
end

function Appointment.remaining(self: Appointment, now: number?): number
	return Appointment.remainingAt(now or Appointment.syncedNow(), self.period, self.epoch)
end

function Appointment.phase(self: Appointment, now: number?): number
	return Appointment.phaseAt(now or Appointment.syncedNow(), self.period, self.epoch)
end

function Appointment.progress(self: Appointment, now: number?): number
	return Appointment.progressAt(now or Appointment.syncedNow(), self.period, self.epoch)
end

function Appointment.index(self: Appointment, now: number?): number
	return Appointment.indexAt(now or Appointment.syncedNow(), self.period, self.epoch)
end

-- Absolute time of the next boundary; replicate this number to clients.
function Appointment.endsAt(self: Appointment, now: number?): number
	return Appointment.nextBoundaryAt(now or Appointment.syncedNow(), self.period, self.epoch)
end

-- Fire `fn(index, skipped, boundaryAt)` once per period boundary. The first boundary fires
-- on the next one after registration (never retroactively). Returns a disconnect function.
function Appointment.onTick(self: Appointment, fn: TickFn): () -> ()
	if self._destroyed then
		error(`Appointment "{self.name}" is destroyed`, 2)
	end
	if self._lastIndex == -math.huge then
		self._lastIndex = Appointment.indexAt(Appointment.syncedNow(), self.period, self.epoch)
	end
	table.insert(self._tickFns, fn)
	ensureLoop()
	return function()
		local i = table.find(self._tickFns, fn)
		if i then
			table.remove(self._tickFns, i)
		end
		stopLoopIfIdle()
	end
end

function Appointment.destroy(self: Appointment)
	if self._destroyed then
		return
	end
	self._destroyed = true
	table.clear(self._tickFns)
	local i = table.find(instances, self)
	if i then
		table.remove(instances, i)
	end
	if byName[self.name] == self then
		byName[self.name] = nil
	end
	stopLoopIfIdle()
end

--------------------------------------------------------------------------------
-- Countdowns (base lock, theft carry, boosts)
--------------------------------------------------------------------------------

-- Countdown of `seconds` from `now` (defaults to syncedNow). Replicate `.endsAt` to clients.
function Appointment.countdown(seconds: number, now: number?): Countdown
	local start = now or Appointment.syncedNow()
	local cd = {} :: Countdown
	cd.endsAt = start + math.max(0, seconds)
	cd.remaining = function(at: number?): number
		return Appointment.remainingUntil(cd.endsAt, at)
	end
	cd.extend = function(extra: number): number
		cd.endsAt += extra
		return cd.endsAt
	end
	cd.isDone = function(at: number?): boolean
		return cd.remaining(at) <= 0
	end
	cd.reset = function(newSeconds: number, at: number?): number
		cd.endsAt = (at or Appointment.syncedNow()) + math.max(0, newSeconds)
		return cd.endsAt
	end
	return cd
end

-- Countdown view over a replicated absolute `endsAt` (client side).
function Appointment.fromEndsAt(endsAt: number): Countdown
	local cd = Appointment.countdown(0, endsAt)
	cd.endsAt = endsAt
	return cd
end

-- Tear down every instance (tests / hot reload).
function Appointment.reset()
	for _, inst in table.clone(instances) do
		inst:destroy()
	end
	table.clear(instances)
	table.clear(byName)
	clockOverride = nil
end

return Appointment
