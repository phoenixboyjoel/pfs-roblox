--!strict
-- ClientNet: the client's view of Net. Same definitions by name (so a controller can
-- `ClientNet.event("BuyItem")` without re-declaring the schema), plus the client-only helpers:
-- `getNonce()` for replay-protected calls and `debounce()` for input-driven requests so a
-- mashed button never trips the server's rate limit.
--
-- Definitions still have to be made on the client side too (the schema is what the client
-- uses to self-check in Studio). The convention is one shared `Remotes.luau` module in the
-- game's `src/shared/` that calls `Net.defineEvent/defineFunction` and is required by both the
-- server Bootstrap and the client Bootstrap; `ClientNet.load(module)` requires it for you.

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Net = require(Shared.Net)
local Log = require(Shared.Log)

local ClientNet = {}

local TAG = "ClientNet"

export type Event = Net.Event
export type Function = Net.Function

assert(not RunService:IsServer() or RunService:IsStudio(), "ClientNet required on the server")

local debounces: { [string]: number } = {}

-- Requires the game's remote-definitions module (idempotent; `require` caches), then resolves
-- every remote (yields until each instance exists, up to net.waitForRemoteSeconds) so every
-- controller's OnClientEvent connects synchronously in its Init/Start (review P1-9).
function ClientNet.load(definitions: ModuleScript)
	local ok, err: any = pcall(function()
		(require :: any)(definitions)
	end)
	if not ok then
		Log.error(TAG, "remote definitions failed to load", { err = tostring(err) })
	end
	Net.readyEvent()
	local missing = Net.resolveAll()
	if #missing > 0 then
		Log.warn(TAG, "remotes never appeared", { names = missing })
	end
end

-- Fire once, after every controller has started (listeners connected): the server sends its
-- one-shot join snapshots (LiveOps, leaderboards, HUD) from Net.onClientReady.
function ClientNet.ready()
	Net.signalReady()
end

-- Same objects Net returns; errors if the name was never defined on this side.
function ClientNet.event(name: string): Event
	local object = Net.get(name)
	if not object then
		error(`ClientNet.event: "{name}" is not defined; require the Remotes module first`, 2)
	end
	return object :: any
end

function ClientNet.func(name: string): Function
	local object = Net.get(name)
	if not object then
		error(`ClientNet.func: "{name}" is not defined; require the Remotes module first`, 2)
	end
	return object :: any
end

ClientNet.defineEvent = Net.defineEvent
ClientNet.defineFunction = Net.defineFunction
ClientNet.nonceSchema = Net.nonceSchema

-- Yields. Fetches a one-time token for a `opts.nonce = true` remote; append it as the last
-- argument of the FireServer/InvokeServer call. Returns nil when the server is unreachable.
function ClientNet.getNonce(): string?
	local fn = Net.nonceFunction()
	local token = fn:InvokeServer()
	if typeof(token) ~= "string" then
		Log.warn(TAG, "nonce request failed")
		return nil
	end
	return token
end

-- Fire a nonce-protected event in one call: fetches the token, then FireServer(..., token).
function ClientNet.fireWithNonce(event: Event, ...: any)
	local token = ClientNet.getNonce()
	if not token then
		return
	end
	local args = table.pack(...)
	args[args.n + 1] = token
	event:FireServer(table.unpack(args, 1, args.n + 1))
end

-- Invoke a nonce-protected function in one call. Returns nil when the nonce could not be fetched.
function ClientNet.invokeWithNonce(fn: Function, ...: any): ...any
	local token = ClientNet.getNonce()
	if not token then
		return nil
	end
	local args = table.pack(...)
	args[args.n + 1] = token
	return fn:InvokeServer(table.unpack(args, 1, args.n + 1))
end

-- True at most once per `seconds` for the given key. Use in input handlers before FireServer:
--   if ClientNet.debounce("buy", 0.25) then BuyItem:FireServer(key) end
function ClientNet.debounce(key: string, seconds: number): boolean
	local now = os.clock()
	local last = debounces[key]
	if last and now - last < seconds then
		return false
	end
	debounces[key] = now
	return true
end

-- Wraps `fn` so it runs at most once per `seconds` (trailing calls dropped, not queued).
function ClientNet.throttle<T...>(seconds: number, fn: (T...) -> ()): (T...) -> ()
	local last = -math.huge
	return function(...: T...)
		local now = os.clock()
		if now - last < seconds then
			return
		end
		last = now
		fn(...)
	end
end

-- Returns a FireServer wrapper for `event` that is throttled per-event, for HUD buttons.
function ClientNet.throttledFire(event: Event, seconds: number): (...any) -> ()
	return ClientNet.throttle(seconds, function(...: any)
		event:FireServer(...)
	end)
end

return ClientNet
