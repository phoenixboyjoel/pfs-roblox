--!strict
-- Net: every remote in the game goes through here. A definition is created once (same name
-- returns the same object) and gives each side only the methods it should have:
--
--   local Event = Net.defineEvent("BuyItem", { Schema.string({ max = 32 }) }, { rate = { count = 5, perSeconds = 1 } })
--   -- server
--   Event:OnServerEvent(function(player, itemKey) ... end)
--   Event:FireClient(player, ...) / Event:FireAllClients(...)
--   -- client
--   Event:FireServer("sword") / Event:OnClientEvent(function(...) ... end)
--
--   local Fn = Net.defineFunction("GetShop", {}, Schema.table({ ... }))
--   Fn:OnServerInvoke(function(player) return shop end)   -- server
--   local shop = Fn:InvokeServer()                        -- client (nil on timeout/error)
--
-- Server side, every incoming call is rate-limited per player (opts.rate, default 20 per 5s),
-- then each argument is checked against the schema list (one validator per argument, extra
-- arguments rejected). A violation is reported to AntiExploit as "net:<name>:<kind>" and the
-- call is dropped; handler errors are logged, never propagated to the client. The server never
-- calls InvokeClient (a client can hang that forever), so it is not exposed.
--
-- Remotes live under ReplicatedStorage.Remotes. The server creates them at define time (so
-- define everything in Init, before players can join); the client waits up to 30s and warns.
-- Replay protection: pass `opts.nonce = true`; the client appends `ClientNet.getNonce()` as the
-- last argument and the server burns it via AntiExploit.consumeNonce before the handler runs.
-- The nonce must be the LAST argument and is counted by Schema.checkArgs like any other: a
-- nonce-protected call must carry exactly #schema arguments (optional args included).
--
-- Client readiness (review P1-9): the client fires the core `PFS_Ready` event once its
-- controllers have connected their listeners (`ClientNet.ready()`); the server runs every
-- `Net.onClientReady(fn)` listener once per Player instance (deduped; rate 1 per 10 s). Send
-- one-shot join snapshots from onClientReady, never from a fixed delay after PlayerAdded.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Schema = require(script.Parent.Schema)
local RateLimiter = require(script.Parent.RateLimiter)
local Log = require(script.Parent.Log)
local Config = require(script.Parent.Config)
local Types = require(script.Parent.Types)

local Net = {}

local TAG = "Net"
local FOLDER_NAME = "Remotes"
local NONCE_FUNCTION_NAME = "PFSNonce"
local READY_EVENT_NAME = "PFS_Ready"
local IS_SERVER = RunService:IsServer()
local IS_STUDIO = RunService:IsStudio()
local DEFAULT_FUNCTION_TIMEOUT = 10
local SCHEMA_WEIGHT = 10
local RATE_WEIGHT = 4

export type Validator = Schema.Validator
export type Rate = Types.Rate

export type EventOpts = {
	rate: Rate?, -- per-player budget for client -> server calls
	weight: number?, -- AntiExploit weight on schema violation (default 10)
	nonce: boolean?, -- append a nonce validator; server consumes it before the handler runs
	unreliable: boolean?, -- UnreliableRemoteEvent (cosmetic, high-frequency only)
}

export type FunctionOpts = {
	rate: Rate?,
	weight: number?,
	nonce: boolean?,
	timeout: number?, -- client InvokeServer timeout in seconds (default 10)
}

export type Connection = { Connected: boolean, Disconnect: (self: Connection) -> () }

export type Event = {
	Name: string,
	-- server
	FireClient: (self: Event, player: Player, ...any) -> (),
	FireAllClients: (self: Event, ...any) -> (),
	FireExcept: (self: Event, except: Player, ...any) -> (),
	OnServerEvent: (self: Event, fn: (player: Player, ...any) -> ()) -> Connection,
	-- client
	FireServer: (self: Event, ...any) -> (),
	OnClientEvent: (self: Event, fn: (...any) -> ()) -> Connection,
}

export type Function = {
	Name: string,
	-- server
	OnServerInvoke: (self: Function, fn: (player: Player, ...any) -> ...any) -> (),
	-- client
	InvokeServer: (self: Function, ...any) -> ...any,
}

type Kind = "event" | "function"

type Definition = {
	name: string,
	kind: Kind,
	schema: { Validator },
	response: Validator?,
	rate: Rate,
	weight: number,
	nonce: boolean,
	unreliable: boolean,
	timeout: number,
	limiter: RateLimiter.RateLimiter,
	remote: Instance?,
	object: any,
}

local registry: { [string]: Definition } = {}
local folder: Folder? = nil
local antiExploit: any = nil
local antiExploitTried = false

-- AntiExploit is a server module; resolve it lazily so this shared module loads on the client
-- and so a game that mounts core/server elsewhere degrades to "drop silently + log".
local function getAntiExploit(): any
	if not IS_SERVER then
		return nil
	end
	if not antiExploitTried then
		antiExploitTried = true
		local ok, result: any = pcall(function()
			local ServerScriptService = game:GetService("ServerScriptService")
			return (require :: any)(ServerScriptService.PFS.Server.AntiExploit)
		end)
		if ok and typeof(result) == "table" then
			antiExploit = result
		else
			Log.warn(TAG, "AntiExploit unavailable; violations will only be logged", {
				err = tostring(result),
			})
		end
	end
	return antiExploit
end

local function violation(
	player: Player,
	name: string,
	kind: string,
	weight: number,
	detail: string?
)
	local reason = `net:{name}:{kind}`
	local ae = getAntiExploit()
	if ae then
		ae.flag(player, reason, weight)
	else
		Log.warn(TAG, "violation", { userId = player.UserId, reason = reason, detail = detail })
	end
end

local function getFolder(): Folder
	if folder then
		return folder
	end
	local existing = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
	if existing and existing:IsA("Folder") then
		folder = existing
		return existing
	end
	if IS_SERVER then
		local created = Instance.new("Folder")
		created.Name = FOLDER_NAME
		created.Parent = ReplicatedStorage
		folder = created
		return created
	end
	local waitSeconds = Config.getNumber("net.waitForRemoteSeconds", 30)
	local waited = ReplicatedStorage:WaitForChild(FOLDER_NAME, waitSeconds)
	if not waited or not waited:IsA("Folder") then
		error(`Net: ReplicatedStorage.{FOLDER_NAME} did not appear within {waitSeconds}s`)
	end
	folder = waited
	return waited
end

local function expectedClass(def: Definition): string
	if def.kind == "function" then
		return "RemoteFunction"
	end
	return if def.unreliable then "UnreliableRemoteEvent" else "RemoteEvent"
end

-- Server: create the instance now. Client: resolve (yielding up to 30s) and memoize.
local function resolveRemote(def: Definition): Instance?
	if def.remote then
		return def.remote
	end
	local parent = getFolder()
	local className = expectedClass(def)
	local existing = parent:FindFirstChild(def.name)
	if existing then
		if not existing:IsA(className) then
			error(`Net: remote "{def.name}" exists as {existing.ClassName}, expected {className}`)
		end
		def.remote = existing
		return existing
	end
	if IS_SERVER then
		local created = Instance.new(className)
		created.Name = def.name
		created.Parent = parent
		def.remote = created
		return created
	end
	local waitSeconds = Config.getNumber("net.waitForRemoteSeconds", 30)
	local waited = parent:WaitForChild(def.name, waitSeconds)
	if not waited then
		Log.warn(TAG, "remote did not appear", { name = def.name, waited = waitSeconds })
		return nil
	end
	if not waited:IsA(className) then
		error(`Net: remote "{def.name}" exists as {waited.ClassName}, expected {className}`)
	end
	def.remote = waited
	return waited
end

local function makeRate(rate: Rate?): Rate
	if rate then
		return { count = rate.count, perSeconds = rate.perSeconds }
	end
	local default = Config.get("net.defaultRate")
	if typeof(default) == "table" and typeof(default.count) == "number" then
		return { count = default.count, perSeconds = default.perSeconds }
	end
	return { count = 20, perSeconds = 5 }
end

-- Validator for the one-time token issued by AntiExploit.nonce (a GUID without braces).
function Net.nonceSchema(): Validator
	return Schema.string({ min = 36, max = 36, pattern = "^[%x%-]+$" })
end

-- Runs the server-side gate (rate limit + schema + nonce) for one incoming call. Returns true
-- when the handler may run. `argCount` is select("#", ...) so trailing nils are counted.
local function gate(def: Definition, player: Player, args: { any }, argCount: number): boolean
	if typeof(player) ~= "Instance" or not player:IsA("Player") then
		return false
	end
	if not def.limiter:allow(player.UserId) then
		violation(player, def.name, "rate", RATE_WEIGHT)
		return false
	end
	local ok, err = Schema.checkArgs(def.schema, args, argCount)
	if not ok then
		violation(player, def.name, "schema", def.weight, err)
		return false
	end
	if def.nonce then
		local ae = getAntiExploit()
		if not ae then
			Log.error(TAG, "nonce-protected remote without AntiExploit", { name = def.name })
			return false
		end
		-- Exactly #schema args with the nonce last (review P2-8): an omitted optional arg
		-- would otherwise shift the nonce out of the slot we read.
		if argCount ~= #def.schema then
			violation(player, def.name, "nonce", def.weight, "nonce must be the last argument")
			return false
		end
		if not ae.consumeNonce(player, args[argCount]) then
			return false
		end
	end
	return true
end

local function logHandlerError(def: Definition, player: Player?, err: any)
	Log.error(TAG, "handler error", {
		name = def.name,
		userId = if player then player.UserId else nil,
		err = tostring(err),
	})
end

-- A connection that may be fulfilled later (client waiting for the server to create a remote).
local function deferredConnection(): (Connection, (RBXScriptConnection) -> ())
	local real: RBXScriptConnection? = nil
	local connection = { Connected = true }
	function connection.Disconnect(self: any)
		self.Connected = false
		if real then
			real:Disconnect()
		end
	end
	local function fulfill(rbx: RBXScriptConnection)
		if connection.Connected then
			real = rbx
		else
			rbx:Disconnect()
		end
	end
	return connection :: any, fulfill
end

local function serverOnly(def: Definition, method: string)
	if not IS_SERVER then
		error(`Net: {def.name}:{method} is server-only`, 3)
	end
end

local function clientOnly(def: Definition, method: string)
	if IS_SERVER then
		error(`Net: {def.name}:{method} is client-only`, 3)
	end
end

-- Studio-only outgoing check so a client bug shows up in the dev's output, not as a silent
-- server drop.
local function checkOutgoing(def: Definition, args: { any }, argCount: number)
	if not IS_STUDIO then
		return
	end
	local ok, err = Schema.checkArgs(def.schema, args, argCount)
	if not ok then
		Log.warn(
			TAG,
			"outgoing args fail schema (server will drop)",
			{ name = def.name, err = err }
		)
	end
end

local Event = {}
Event.__index = Event

function Event.FireClient(self: any, player: Player, ...: any)
	local def: Definition = self._def
	serverOnly(def, "FireClient")
	local remote = resolveRemote(def) :: any
	if player.Parent ~= nil then
		remote:FireClient(player, ...)
	end
end

function Event.FireAllClients(self: any, ...: any)
	local def: Definition = self._def
	serverOnly(def, "FireAllClients")
	local remote = resolveRemote(def) :: any
	remote:FireAllClients(...)
end

function Event.FireExcept(self: any, except: Player, ...: any)
	local def: Definition = self._def
	serverOnly(def, "FireExcept")
	local remote = resolveRemote(def) :: any
	for _, player in game:GetService("Players"):GetPlayers() do
		if player ~= except then
			remote:FireClient(player, ...)
		end
	end
end

function Event.OnServerEvent(self: any, fn: (player: Player, ...any) -> ()): Connection
	local def: Definition = self._def
	serverOnly(def, "OnServerEvent")
	local remote = resolveRemote(def) :: any
	local rbx: RBXScriptConnection = remote.OnServerEvent:Connect(function(player: Player, ...: any)
		local argCount = select("#", ...)
		local args = { ... }
		if not gate(def, player, args, argCount) then
			return
		end
		local ok, err: any = xpcall(fn, debug.traceback, player, ...)
		if not ok then
			logHandlerError(def, player, err)
		end
	end)
	return rbx :: any
end

function Event.FireServer(self: any, ...: any)
	local def: Definition = self._def
	clientOnly(def, "FireServer")
	checkOutgoing(def, { ... }, select("#", ...))
	local remote = resolveRemote(def) :: any
	if remote then
		remote:FireServer(...)
	end
end

function Event.OnClientEvent(self: any, fn: (...any) -> ()): Connection
	local def: Definition = self._def
	clientOnly(def, "OnClientEvent")
	local connection, fulfill = deferredConnection()
	local function wrapped(...: any)
		local ok, err: any = xpcall(fn, debug.traceback, ...)
		if not ok then
			logHandlerError(def, nil, err)
		end
	end
	if def.remote then
		fulfill((def.remote :: any).OnClientEvent:Connect(wrapped))
	else
		task.spawn(function()
			local remote = resolveRemote(def) :: any
			if remote then
				fulfill(remote.OnClientEvent:Connect(wrapped))
			end
		end)
	end
	return connection
end

local Function = {}
Function.__index = Function

function Function.OnServerInvoke(self: any, fn: (player: Player, ...any) -> ...any)
	local def: Definition = self._def
	serverOnly(def, "OnServerInvoke")
	local remote = resolveRemote(def) :: any
	remote.OnServerInvoke = function(player: Player, ...: any): ...any
		local argCount = select("#", ...)
		local args = { ... }
		if not gate(def, player, args, argCount) then
			return nil
		end
		local results: any = table.pack(xpcall(fn, debug.traceback, player, ...))
		if not results[1] then
			logHandlerError(def, player, results[2])
			return nil
		end
		if IS_STUDIO and def.response then
			local ok, err = Schema.check(def.response, results[2], "response")
			if not ok then
				Log.warn(TAG, "response fails its own schema", { name = def.name, err = err })
			end
		end
		return table.unpack(results, 2, results.n)
	end
end

-- Yields. Returns nil on timeout, server error or remote not found; never throws, because a
-- RemoteFunction error carries the server's message to the client.
function Function.InvokeServer(self: any, ...: any): ...any
	local def: Definition = self._def
	clientOnly(def, "InvokeServer")
	checkOutgoing(def, { ... }, select("#", ...))
	local remote = resolveRemote(def) :: any
	if not remote then
		return nil
	end
	local thread = coroutine.running()
	local settled = false
	task.spawn(function(...: any)
		local results: any = table.pack(pcall(remote.InvokeServer, remote, ...))
		if settled then
			return
		end
		settled = true
		task.spawn(thread, results)
	end, ...)
	task.delay(def.timeout, function()
		if settled then
			return
		end
		settled = true
		Log.warn(TAG, "InvokeServer timed out", { name = def.name, timeout = def.timeout })
		task.spawn(thread, nil)
	end)
	local results: any = coroutine.yield()
	if results == nil then
		return nil
	end
	if not results[1] then
		Log.warn(TAG, "InvokeServer failed", { name = def.name, err = tostring(results[2]) })
		return nil
	end
	return table.unpack(results, 2, results.n)
end

local function register(
	name: string,
	kind: Kind,
	schema: { Validator },
	response: Validator?,
	opts: any
): Definition
	assert(typeof(name) == "string" and #name > 0 and #name <= 64, "Net: name must be 1..64 chars")
	assert(string.find(name, "^[%w_]+$") ~= nil, `Net: name "{name}" must be alphanumeric`)
	assert(typeof(schema) == "table", `Net: {name}: schema must be an array of validators`)
	local existing = registry[name]
	if existing then
		if existing.kind ~= kind then
			error(`Net: "{name}" already defined as {existing.kind}`, 3)
		end
		return existing
	end
	local o = opts or {}
	local fullSchema = table.clone(schema)
	if o.nonce then
		table.insert(fullSchema, Net.nonceSchema())
	end
	local rate = makeRate(o.rate)
	local def: Definition = {
		name = name,
		kind = kind,
		schema = fullSchema,
		response = response,
		rate = rate,
		weight = o.weight or SCHEMA_WEIGHT,
		nonce = o.nonce == true,
		unreliable = o.unreliable == true,
		timeout = o.timeout or DEFAULT_FUNCTION_TIMEOUT,
		limiter = RateLimiter.new(rate.count, rate.perSeconds),
		remote = nil,
		object = nil,
	}
	local object =
		setmetatable({ Name = name, _def = def }, if kind == "event" then Event else Function)
	def.object = object
	registry[name] = def
	if IS_SERVER then
		resolveRemote(def)
		if def.nonce then
			Net.nonceFunction()
		end
	end
	return def
end

function Net.defineEvent(name: string, schema: { Validator }, opts: EventOpts?): Event
	return register(name, "event", schema, nil, opts).object :: Event
end

function Net.defineFunction(
	name: string,
	requestSchema: { Validator },
	responseSchema: Validator?,
	opts: FunctionOpts?
): Function
	return register(name, "function", requestSchema, responseSchema, opts).object :: Function
end

-- The built-in RemoteFunction that hands out replay nonces. Defined on the server the first
-- time any nonce-protected remote is registered; ClientNet.getNonce invokes it.
function Net.nonceFunction(): Function
	local existing = registry[NONCE_FUNCTION_NAME]
	if existing then
		return existing.object :: Function
	end
	local fn = Net.defineFunction(NONCE_FUNCTION_NAME, {}, Net.nonceSchema(), {
		rate = { count = 10, perSeconds = 5 },
		timeout = 5,
	})
	if IS_SERVER then
		fn:OnServerInvoke(function(player: Player): string?
			local ae = getAntiExploit()
			if not ae then
				return nil
			end
			return ae.nonce(player)
		end)
	end
	return fn
end

-- Client readiness ----------------------------------------------------------------------------

local readyListeners: { (player: Player) -> () } = {}
local readyPlayers: { [Player]: boolean } = {}
local readyBound = false

-- The core `PFS_Ready` event (both sides). Rate 1 per 10 s; deduped per Player instance.
function Net.readyEvent(): Event
	local existing = registry[READY_EVENT_NAME]
	if existing then
		return existing.object :: Event
	end
	return Net.defineEvent(READY_EVENT_NAME, {}, { rate = { count = 1, perSeconds = 10 } })
end

local function bindReady()
	if readyBound or not IS_SERVER then
		return
	end
	readyBound = true
	Net.readyEvent():OnServerEvent(function(player: Player)
		if readyPlayers[player] then
			return -- deduped: each Player instance is "ready" once per session
		end
		readyPlayers[player] = true
		for _, fn in readyListeners do
			task.spawn(function()
				local ok, err: any = xpcall(fn, debug.traceback, player)
				if not ok then
					Log.error(TAG, "onClientReady listener failed", {
						userId = player.UserId,
						err = tostring(err),
					})
				end
			end)
		end
	end)
end

-- Server: `fn(player)` runs once per Player instance after that client's listeners are
-- connected. Also runs for players that were already ready when the listener subscribed.
-- Returns an unsubscribe function.
function Net.onClientReady(fn: (player: Player) -> ()): () -> ()
	if not IS_SERVER then
		error("Net.onClientReady is server-only", 2)
	end
	bindReady()
	table.insert(readyListeners, fn)
	for player in readyPlayers do
		if player.Parent ~= nil then
			task.spawn(fn, player)
		end
	end
	return function()
		local index = table.find(readyListeners, fn)
		if index then
			table.remove(readyListeners, index)
		end
	end
end

function Net.isClientReady(player: Player): boolean
	return readyPlayers[player] == true
end

-- Client: resolves (waits for) every remote defined so far, so the OnClientEvent connections
-- that follow attach synchronously instead of from a background WaitForChild. Returns the
-- names that never appeared.
function Net.resolveAll(): { string }
	local missing = {}
	for name, def in registry do
		if resolveRemote(def) == nil then
			table.insert(missing, name)
		end
	end
	table.sort(missing)
	return missing
end

-- Client: tells the server this client's listeners are connected (fire once, after Start).
function Net.signalReady()
	if IS_SERVER then
		error("Net.signalReady is client-only", 2)
	end
	Net.readyEvent():FireServer()
end

-- Returns an existing definition by name (nil if not defined on this side yet).
function Net.get(name: string): (Event | Function)?
	local def = registry[name]
	return if def then def.object else nil
end

function Net.names(): { string }
	local out = {}
	for name in registry do
		table.insert(out, name)
	end
	table.sort(out)
	return out
end

-- Server boot hook: creates the Remotes folder (and every registered remote) before any
-- client can join. Idempotent. Also used by BuildHealth to verify every definition has its
-- instance; returns the list of missing names.
function Net.ready(): { string }
	local missing = {}
	if IS_SERVER then
		getFolder()
		bindReady()
		for name, def in registry do
			local remote = resolveRemote(def)
			if not remote or remote.Parent == nil then
				table.insert(missing, name)
			end
		end
	end
	table.sort(missing)
	return missing
end

-- Clears per-player rate-limit state; DataService calls this on PlayerRemoving.
function Net.forgetPlayer(player: Player)
	for _, def in registry do
		def.limiter:reset(player.UserId)
	end
	readyPlayers[player] = nil
end

return Net
