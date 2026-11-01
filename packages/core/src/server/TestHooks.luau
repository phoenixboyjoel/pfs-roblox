--!strict
-- TestHooks: Studio-only bridge from the Studio MCP regression into the game's own VM.
--
-- `execute_luau` gets its own require cache, so requiring a service there returns a fresh copy
-- with no live state (pfs-roblox-studio SKILL, Learned rules 2026-11). A BindableFunction
-- invoked from there runs the handler the game registered here, inside the game, against the
-- live services:
--
--   local reply = game:GetService("ServerStorage").PFS_TestHook:Invoke("state", player.UserId)
--   -- { ok = true, result = ... } or { ok = false, err = "..." }
--
-- `install()` creates the BindableFunction only when RunService:IsStudio(): it never exists in a
-- live server, and ServerStorage is invisible to clients either way. Handlers are regression
-- setup and reads, never gameplay. Results cross a Bindable, so return plain data: arrays or
-- string-keyed tables, no functions, no mixed keys.
--
-- Nothing touches `game` at require time, so the registry and gating are Lune-testable.

local TestHooks = {}

TestHooks.NAME = "PFS_TestHook"

export type Handler = (...any) -> any
export type Reply = { ok: boolean, result: any, err: string? }

local handlers: { [string]: Handler } = {}
local installed: BindableFunction? = nil

function TestHooks.names(): { string }
	local list = {}
	for name in handlers do
		table.insert(list, name)
	end
	table.sort(list)
	return list
end

-- Register (or override) a hook. The handler receives the Invoke arguments after the name.
function TestHooks.register(name: string, fn: Handler)
	assert(type(name) == "string" and #name > 0, "TestHooks.register: name required")
	assert(type(fn) == "function", "TestHooks.register: handler must be a function")
	handlers[name] = fn
end

local function installBuiltins()
	TestHooks.register("hooks", function(): { string }
		return TestHooks.names()
	end)
end

-- Run a hook by name. Never throws: an unknown name or a handler error comes back as ok=false.
function TestHooks.dispatch(name: any, ...: any): Reply
	if type(name) ~= "string" then
		return { ok = false, result = nil, err = "hook name must be a string" }
	end
	local fn = handlers[name]
	if fn == nil then
		return {
			ok = false,
			result = nil,
			err = `unknown hook "{name}"; have: {table.concat(TestHooks.names(), ", ")}`,
		}
	end
	local okRun, result = pcall(fn, ...)
	if not okRun then
		return { ok = false, result = nil, err = tostring(result) }
	end
	return { ok = true, result = result, err = nil }
end

-- Create `<parent>.PFS_TestHook` (default ServerStorage) in Studio. Returns the
-- BindableFunction, or nil outside Studio. `isStudio = false` forces it off (Lune tests); `true`
-- cannot bypass the RunService:IsStudio() check. Idempotent across require caches: an existing
-- PFS_TestHook is returned, never duplicated (a fresh require from execute_luau must not shadow
-- the game's hook with an empty registry).
function TestHooks.install(isStudio: boolean?, parent: Instance?): BindableFunction?
	if isStudio == false or not game:GetService("RunService"):IsStudio() then
		return nil
	end
	if installed ~= nil and installed.Parent ~= nil then
		return installed
	end
	local target = parent or game:GetService("ServerStorage")
	local existing = target:FindFirstChild(TestHooks.NAME)
	if existing ~= nil and existing:IsA("BindableFunction") then
		return existing
	end
	local fn = Instance.new("BindableFunction")
	fn.Name = TestHooks.NAME
	fn.OnInvoke = function(name: any, ...: any): Reply
		return TestHooks.dispatch(name, ...)
	end
	fn.Parent = target
	installed = fn
	return fn
end

-- Test helper: drop every handler (built-ins are re-registered) and the installed instance.
function TestHooks.reset()
	handlers = {}
	if installed ~= nil then
		installed:Destroy()
		installed = nil
	end
	installBuiltins()
end

installBuiltins()

return TestHooks
