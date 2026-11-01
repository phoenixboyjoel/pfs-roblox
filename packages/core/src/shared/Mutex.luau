--!strict
-- Mutex: a FIFO coroutine lock with hand-off and drain (DataService's per-profile update lock).
--
--   * acquire() yields while held; returns true once the caller owns the lock, false when the
--     mutex was closed (profile released) before or while waiting.
--   * release() HANDS the lock to the next waiter: `held` stays true and the waiter is resumed
--     directly, so a fresh acquire() arriving between release and the waiter's resume cannot
--     slip in and interleave (review P1-1).
--   * close() wakes every queued waiter with false and refuses future acquires, so no thread
--     is left suspended forever holding its closure when the player leaves.
--
-- Pure apart from the injected `spawn` (defaults to Roblox `task.spawn`; Lune tests pass
-- `require("@lune/task").spawn`).

local Mutex = {}
Mutex.__index = Mutex

export type Spawn = (thread, ...any) -> any

export type Mutex = {
	held: boolean,
	closed: boolean,
	queue: { thread },
	spawn: Spawn,
	acquire: (self: Mutex) -> boolean,
	release: (self: Mutex) -> (),
	close: (self: Mutex) -> (),
	waiting: (self: Mutex) -> number,
}

function Mutex.new(spawn: Spawn?): Mutex
	local resolved: Spawn = spawn or (task :: any).spawn
	local self = setmetatable({
		held = false,
		closed = false,
		queue = {},
		spawn = resolved,
	}, Mutex)
	return self :: any
end

function Mutex.acquire(self: Mutex): boolean
	if self.closed then
		return false
	end
	if not self.held then
		self.held = true
		return true
	end
	table.insert(self.queue, coroutine.running())
	-- Resumed by release (true: the lock was handed to us) or close (false).
	local granted = coroutine.yield()
	return granted == true and not self.closed
end

function Mutex.release(self: Mutex)
	if self.closed then
		self.held = false
		return
	end
	local nextThread = table.remove(self.queue, 1)
	if nextThread then
		-- Hand-off: held stays true; ownership moves to the waiter.
		self.spawn(nextThread, true)
	else
		self.held = false
	end
end

function Mutex.close(self: Mutex)
	if self.closed then
		return
	end
	self.closed = true
	local waiters = self.queue
	self.queue = {}
	for _, waiter in waiters do
		self.spawn(waiter, false)
	end
end

function Mutex.waiting(self: Mutex): number
	return #self.queue
end

return Mutex
