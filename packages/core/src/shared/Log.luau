--!strict
-- Log: structured logging with a `[PFS][tag]` prefix, a 200-entry ring buffer that BuildHealth
-- and Admin read back, and a pluggable sink (e.g. forward to Analytics or a test collector).
-- No Roblox dependency: `print`/`warn` exist in both Roblox and Lune.

local Log = {}

export type Level = "info" | "warn" | "error"

export type Entry = {
	level: Level,
	tag: string,
	msg: string,
	data: { [string]: any }?,
	time: number,
	seq: number,
}

export type Sink = (entry: Entry) -> ()

local RING_SIZE = 200
local MAX_DATA_DEPTH = 3
local MAX_DATA_KEYS = 24
local MAX_STRING = 200

local ring: { Entry } = table.create(RING_SIZE)
local ringHead = 0 -- index of the slot that was written last (0 = nothing yet)
local ringCount = 0
local sequence = 0
local sink: Sink? = nil
local minLevel: Level = "info"

local LEVEL_RANK: { [Level]: number } = { info = 1, warn = 2, error = 3 }

local function serialize(value: any, depth: number): string
	local kind = typeof(value)
	if kind == "string" then
		if #value > MAX_STRING then
			return `"{string.sub(value, 1, MAX_STRING)}…"`
		end
		return `"{value}"`
	elseif kind == "number" or kind == "boolean" or kind == "nil" then
		return tostring(value)
	elseif kind == "table" then
		if depth >= MAX_DATA_DEPTH then
			return "{…}"
		end
		local parts = {}
		local count = 0
		for key, child in value do
			count += 1
			if count > MAX_DATA_KEYS then
				table.insert(parts, "…")
				break
			end
			table.insert(parts, `{tostring(key)}={serialize(child, depth + 1)}`)
		end
		table.sort(parts)
		return `\{{table.concat(parts, ", ")}}`
	elseif kind == "Instance" then
		local ok, name = pcall(function()
			return (value :: any):GetFullName()
		end)
		return if ok then tostring(name) else kind
	end
	return `<{kind}>`
end

function Log.formatEntry(entry: Entry): string
	local line = `[PFS][{entry.tag}] {entry.msg}`
	if entry.data ~= nil then
		line ..= " " .. serialize(entry.data, 0)
	end
	return line
end

local function push(entry: Entry)
	ringHead = (ringHead % RING_SIZE) + 1
	ring[ringHead] = entry
	if ringCount < RING_SIZE then
		ringCount += 1
	end
end

local function emit(level: Level, tag: string, msg: string, data: { [string]: any }?)
	sequence += 1
	local entry: Entry = {
		level = level,
		tag = tag,
		msg = msg,
		data = data,
		time = os.time(),
		seq = sequence,
	}
	push(entry)

	if LEVEL_RANK[level] >= LEVEL_RANK[minLevel] then
		local line = Log.formatEntry(entry)
		if level == "info" then
			print(line)
		else
			-- `warn` for both warn and error: `error()` would throw and unwind the caller.
			warn(line)
		end
	end

	local currentSink = sink
	if currentSink then
		local ok, err: any = pcall(currentSink, entry)
		if not ok then
			warn(`[PFS][Log] sink error: {tostring(err)}`)
		end
	end
end

function Log.info(tag: string, msg: string, data: { [string]: any }?)
	emit("info", tag, msg, data)
end

function Log.warn(tag: string, msg: string, data: { [string]: any }?)
	emit("warn", tag, msg, data)
end

function Log.error(tag: string, msg: string, data: { [string]: any }?)
	emit("error", tag, msg, data)
end

-- Returns the ring buffer oldest-first. `level` filters to that level and above.
function Log.recent(level: Level?): { Entry }
	local out = {}
	local threshold = if level then LEVEL_RANK[level] else 0
	for offset = ringCount - 1, 0, -1 do
		local index = ((ringHead - offset - 1) % RING_SIZE) + 1
		local entry = ring[index]
		if entry and LEVEL_RANK[entry.level] >= threshold then
			table.insert(out, entry)
		end
	end
	return out
end

function Log.count(level: Level?): number
	return #Log.recent(level)
end

-- Replaces the sink. Pass nil to remove it. The sink receives every entry regardless of the
-- console threshold, so Analytics forwarding and BuildHealth see everything.
function Log.setSink(fn: Sink?)
	sink = fn
end

-- Console threshold only; the ring buffer and sink always receive every entry.
function Log.setLevel(level: Level)
	minLevel = level
end

function Log.clear()
	ring = table.create(RING_SIZE)
	ringHead = 0
	ringCount = 0
end

-- Convenience for `Log.error` inside pcall handlers: logs and returns false so callers can
-- `return Log.fail(...)`.
function Log.fail(tag: string, msg: string, data: { [string]: any }?): boolean
	emit("error", tag, msg, data)
	return false
end

return Log
