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
--   * NOT re-entrant: acquire() from the thread that already owns the lock errors immediately
--     ("re-entrant acquire") instead of queueing behind itself forever (verification
--     2026-11-01). `heldByCurrent()` lets callers check first and raise a clearer error.
--
-- Pure apart from the injected `spawn` (defaults to Roblox `task.spawn`; Lune tests pass
-- `require("@lune/task").spawn`).

local Mutex = {}
Mutex.__index = Mutex

export type Spawn = (thread, ...any) -> any

export type Mutex = {
	held: boolean,
	closed: boolean,
	-- The thread that owns the lock (nil when free or when owned by a thread not yet resumed
	-- after a hand-off; see release).
	holder: thread?,
	queue: { thread },
	spawn: Spawn,
	acquire: (self: Mutex) -> boolean,
	release: (self: Mutex) -> (),
	close: (self: Mutex) -> (),
	waiting: (self: Mutex) -> number,
	heldByCurrent: (self: Mutex) -> boolean,
}

function Mutex.new(spawn: Spawn?): Mutex
	local resolved: Spawn = spawn or (task :: any).spawn
	local self = setmetatable({
		held = false,
		closed = false,
		holder = nil,
		queue = {},
		spawn = resolved,
	}, Mutex)
	return self :: any
end

function Mutex.acquire(self: Mutex): boolean
	if self.closed then
		return false
	end
	local current = coroutine.running()
	if self.held and self.holder == current then
		error("Mutex: re-entrant acquire (the calling thread already holds this lock)", 2)
	end
	if not self.held then
		self.held = true
		self.holder = current
		return true
	end
	table.insert(self.queue, current)
	-- Resumed by release (true: the lock was handed to us) or close (false).
	local granted = coroutine.yield()
	return granted == true and not self.closed
end

function Mutex.release(self: Mutex)
	if self.closed then
		self.held = false
		self.holder = nil
		return
	end
	local nextThread = table.remove(self.queue, 1)
	if nextThread then
		-- Hand-off: held stays true; ownership moves to the waiter.
		self.holder = nextThread
		self.spawn(nextThread, true)
	else
		self.held = false
		self.holder = nil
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

-- True when the calling thread owns the lock (a nested acquire would error).
function Mutex.heldByCurrent(self: Mutex): boolean
	return self.held and self.holder == coroutine.running()
end

return Mutex
