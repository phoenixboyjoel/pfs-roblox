--!strict
-- Signal: a minimal typed event. No Roblox dependency, so it runs under Lune.
--
-- Handlers run in Connect order. On Roblox each handler runs in its own thread via `task.spawn`
-- (so a yielding or erroring handler never blocks or breaks the others, and errors keep their
-- traceback). Under Lune there is no `task` global, so handlers run under pcall instead.

local Signal = {}
Signal.__index = Signal

export type Connection = {
	Connected: boolean,
	Disconnect: (self: Connection) -> (),
}

export type Signal<T...> = {
	Connect: (self: Signal<T...>, fn: (T...) -> ()) -> Connection,
	Once: (self: Signal<T...>, fn: (T...) -> ()) -> Connection,
	Fire: (self: Signal<T...>, T...) -> (),
	Wait: (self: Signal<T...>) -> T...,
	DisconnectAll: (self: Signal<T...>) -> (),
	Destroy: (self: Signal<T...>) -> (),
}

type Handler = {
	fn: (...any) -> (),
	once: boolean,
	connection: ConnectionImpl,
}

type ConnectionImpl = {
	Connected: boolean,
	_signal: SignalImpl?,
	_handler: Handler?,
	Disconnect: (self: ConnectionImpl) -> (),
}

type SignalImpl = {
	_handlers: { Handler },
	_destroyed: boolean,
}

local Connection = {}
Connection.__index = Connection

function Connection.Disconnect(self: ConnectionImpl)
	if not self.Connected then
		return
	end
	self.Connected = false
	local signal = self._signal
	local handler = self._handler
	if signal and handler then
		local handlers = signal._handlers
		local index = table.find(handlers, handler)
		if index then
			-- Copy-on-write: Fire iterates a snapshot, so removing here is safe mid-dispatch.
			signal._handlers = table.clone(handlers)
			table.remove(signal._handlers, index)
		end
	end
	self._signal = nil
	self._handler = nil
end

local function dispatch(fn: (...any) -> (), ...: any)
	if typeof(task) == "table" then
		task.spawn(fn, ...)
	else
		local ok, err: any = pcall(fn, ...)
		if not ok then
			print(`Signal handler error: {tostring(err)}`)
		end
	end
end

local function resumeThread(thread: thread, ...: any)
	if typeof(task) == "table" then
		task.spawn(thread, ...)
	else
		local ok, err = coroutine.resume(thread, ...)
		if not ok then
			print(`Signal wait error: {tostring(err)}`)
		end
	end
end

function Signal.new<T...>(): Signal<T...>
	local self: SignalImpl = {
		_handlers = {},
		_destroyed = false,
	}
	return (setmetatable(self, Signal) :: any) :: Signal<T...>
end

local function connect(self: SignalImpl, fn: (...any) -> (), once: boolean): Connection
	if self._destroyed then
		error("Signal: cannot connect to a destroyed signal", 2)
	end
	local connection: ConnectionImpl = setmetatable({
		Connected = true,
		_signal = self,
		_handler = nil,
	}, Connection) :: any
	local handler: Handler = { fn = fn, once = once, connection = connection }
	connection._handler = handler
	-- Copy-on-write so an in-progress Fire keeps iterating its own snapshot.
	local handlers = table.clone(self._handlers)
	table.insert(handlers, handler)
	self._handlers = handlers
	return connection :: any
end

function Signal.Connect(self: SignalImpl, fn: (...any) -> ()): Connection
	return connect(self, fn, false)
end

function Signal.Once(self: SignalImpl, fn: (...any) -> ()): Connection
	return connect(self, fn, true)
end

function Signal.Fire(self: SignalImpl, ...: any)
	local snapshot = self._handlers
	for _, handler in snapshot do
		if handler.connection.Connected then
			if handler.once then
				handler.connection:Disconnect()
			end
			dispatch(handler.fn, ...)
		end
	end
end

function Signal.Wait(self: SignalImpl): ...any
	local thread = coroutine.running()
	connect(self, function(...)
		resumeThread(thread, ...)
	end, true)
	return coroutine.yield()
end

function Signal.DisconnectAll(self: SignalImpl)
	for _, handler in self._handlers do
		handler.connection.Connected = false
		handler.connection._signal = nil
		handler.connection._handler = nil
	end
	self._handlers = {}
end

function Signal.Destroy(self: SignalImpl)
	Signal.DisconnectAll(self)
	self._destroyed = true
end

return Signal
