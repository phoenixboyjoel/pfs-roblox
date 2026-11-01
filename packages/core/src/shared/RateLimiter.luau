--!strict
-- RateLimiter: per-key sliding-window limiter. `count` hits are allowed in any `perSeconds`
-- window; the window slides per hit (not a fixed bucket), so a burst at the boundary of two
-- fixed buckets cannot double the effective rate.
--
-- Pure and Lune-testable: the clock defaults to os.clock and can be injected for tests.
-- Memory: one small array per key; call :reset(key) when a player leaves, or :prune() to drop
-- keys that have been idle for a full window.

local RateLimiter = {}
RateLimiter.__index = RateLimiter

export type Key = string | number | any

export type RateLimiter = {
	count: number,
	perSeconds: number,
	allow: (self: RateLimiter, key: Key) -> boolean,
	peek: (self: RateLimiter, key: Key) -> boolean,
	remaining: (self: RateLimiter, key: Key) -> number,
	retryAfter: (self: RateLimiter, key: Key) -> number,
	reset: (self: RateLimiter, key: Key) -> (),
	clear: (self: RateLimiter) -> (),
	prune: (self: RateLimiter) -> number,
}

type Window = { number } -- hit timestamps, oldest first

type Impl = {
	count: number,
	perSeconds: number,
	_clock: () -> number,
	_windows: { [Key]: Window },
}

function RateLimiter.new(count: number, perSeconds: number, clock: (() -> number)?): RateLimiter
	assert(count >= 1 and count % 1 == 0, "RateLimiter.new: count must be a positive integer")
	assert(perSeconds > 0, "RateLimiter.new: perSeconds must be > 0")
	local self: Impl = {
		count = count,
		perSeconds = perSeconds,
		_clock = clock or os.clock,
		_windows = {},
	}
	return (setmetatable(self, RateLimiter) :: any) :: RateLimiter
end

-- Drops timestamps older than the window. Returns the (possibly new) window for `key`.
local function trim(self: Impl, key: Key, now: number): Window
	local existing = self._windows[key]
	if not existing then
		local fresh: Window = {}
		self._windows[key] = fresh
		return fresh
	end
	local window: Window = existing
	local cutoff = now - self.perSeconds
	local drop = 0
	for index, stamp in window do
		if stamp <= cutoff then
			drop = index
		else
			break
		end
	end
	if drop > 0 then
		-- Shift in place; windows are tiny (<= count entries) so this is cheap.
		table.move(window, drop + 1, #window, 1)
		for index = #window, #window - drop + 1, -1 do
			window[index] = nil
		end
	end
	return window
end

-- Records a hit if allowed. Returns false (and records nothing) when the key is over its limit.
function RateLimiter.allow(self: Impl, key: Key): boolean
	local now = self._clock()
	local window = trim(self, key, now)
	if #window >= self.count then
		return false
	end
	table.insert(window, now)
	return true
end

-- Like allow() but does not consume a slot.
function RateLimiter.peek(self: Impl, key: Key): boolean
	local window = trim(self, key, self._clock())
	return #window < self.count
end

function RateLimiter.remaining(self: Impl, key: Key): number
	local window = trim(self, key, self._clock())
	return math.max(0, self.count - #window)
end

-- Seconds until the next allow() would succeed; 0 when it would succeed now.
function RateLimiter.retryAfter(self: Impl, key: Key): number
	local now = self._clock()
	local window = trim(self, key, now)
	if #window < self.count then
		return 0
	end
	local oldest = window[#window - self.count + 1]
	return math.max(0, oldest + self.perSeconds - now)
end

function RateLimiter.reset(self: Impl, key: Key)
	self._windows[key] = nil
end

function RateLimiter.clear(self: Impl)
	self._windows = {}
end

-- Removes keys whose every hit has aged out. Returns how many keys were dropped.
function RateLimiter.prune(self: Impl): number
	local now = self._clock()
	local cutoff = now - self.perSeconds
	local dropped = 0
	for key, window in self._windows do
		local newest = window[#window]
		if newest == nil or newest <= cutoff then
			self._windows[key] = nil
			dropped += 1
		end
	end
	return dropped
end

return RateLimiter
