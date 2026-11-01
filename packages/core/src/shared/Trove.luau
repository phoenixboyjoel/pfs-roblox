--!strict
-- Trove: a small cleanup bag. Collect connections, instances, signals, functions, threads and
-- nested troves, then `:Clean()` them all in reverse order. No Roblox dependency at load time:
-- the per-type cleanup is chosen by duck typing, so Lune tests can exercise it.

local Trove = {}
Trove.__index = Trove

export type Trove = {
	Add: <T>(self: Trove, object: T, cleanupMethod: string?) -> T,
	Connect: (self: Trove, signal: any, fn: (...any) -> ()) -> any,
	Extend: (self: Trove) -> Trove,
	Remove: (self: Trove, object: any) -> boolean,
	Clean: (self: Trove) -> (),
	Destroy: (self: Trove) -> (),
}

type Entry = { object: any, method: string }

type TroveImpl = {
	_entries: { Entry },
	_cleaning: boolean,
}

local FUNCTION_MARKER = "\0fn"
local THREAD_MARKER = "\0thread"

local function inferMethod(object: any): string
	local kind = typeof(object)
	if kind == "function" then
		return FUNCTION_MARKER
	elseif kind == "thread" then
		return THREAD_MARKER
	elseif kind == "RBXScriptConnection" then
		return "Disconnect"
	elseif kind == "Instance" then
		return "Destroy"
	elseif kind == "table" then
		if typeof(object.Destroy) == "function" then
			return "Destroy"
		elseif typeof(object.Disconnect) == "function" then
			return "Disconnect"
		elseif typeof(object.Clean) == "function" then
			return "Clean"
		end
	end
	error(`Trove: cannot infer cleanup method for {kind}; pass cleanupMethod explicitly`, 3)
end

local function cleanupEntry(entry: Entry)
	local object = entry.object
	local method = entry.method
	if method == FUNCTION_MARKER then
		object()
	elseif method == THREAD_MARKER then
		if typeof(task) == "table" then
			task.cancel(object)
		else
			coroutine.close(object)
		end
	else
		local fn = object[method]
		if typeof(fn) == "function" then
			fn(object)
		end
	end
end

function Trove.new(): Trove
	local self: TroveImpl = {
		_entries = {},
		_cleaning = false,
	}
	return (setmetatable(self, Trove) :: any) :: Trove
end

function Trove.Add<T>(self: TroveImpl, object: T, cleanupMethod: string?): T
	if self._cleaning then
		error("Trove: cannot Add while cleaning", 2)
	end
	local method = cleanupMethod or inferMethod(object)
	table.insert(self._entries, { object = object, method = method })
	return object
end

function Trove.Connect(self: TroveImpl, signal: any, fn: (...any) -> ()): any
	local connection = signal:Connect(fn)
	return Trove.Add(self, connection, "Disconnect")
end

function Trove.Extend(self: TroveImpl): Trove
	local child = Trove.new()
	Trove.Add(self, child, "Clean")
	return child
end

-- Removes and cleans up a single object. Returns true when it was tracked.
function Trove.Remove(self: TroveImpl, object: any): boolean
	local entries = self._entries
	for index = #entries, 1, -1 do
		local entry = entries[index]
		if entry.object == object then
			table.remove(entries, index)
			cleanupEntry(entry)
			return true
		end
	end
	return false
end

function Trove.Clean(self: TroveImpl)
	if self._cleaning then
		return
	end
	self._cleaning = true
	local entries = self._entries
	self._entries = {}
	for index = #entries, 1, -1 do
		local ok, err: any = pcall(cleanupEntry, entries[index])
		if not ok then
			print(`Trove: cleanup error: {tostring(err)}`)
		end
	end
	self._cleaning = false
end

Trove.Destroy = Trove.Clean

return Trove
