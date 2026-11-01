--!strict
-- Admin: chat commands for the owner and Studio sessions, audited to Analytics + Log.
--
--   Admin.Init({ adminUserIds = { 123456 }, deps = deps, prefix = "!" })
--   Admin.register("spawn", function(player, args) ... end)
--
-- Two input paths, both server-authoritative:
--   1. `player.Chatted`: under TextChatService it fires server-side only for messages that
--      are actually delivered, so `!cash 100` works but anything that triggers a
--      TextChatCommand (a `/` prefix) is sunk and never reaches it (DevForum, Sep 2025).
--   2. The Net event `Admin_Command` (text) for the client-side TextChatCommand `/` hook the
--      game template wires; the server re-checks admin status on every call regardless of
--      the path, so a non-admin firing the remote is just flagged and ignored.
-- Note: `!` commands typed in chat are also delivered to other players as plain text; use
-- the `/` path for anything you do not want visible in the room.
-- Built-in commands: cash <n>, give <itemKey> [mutation], mult <x>, event <name> on|off,
-- lock <sec>, save, offline <sec>, health, kick <name> [reason], announce <text>, help.
-- Game-specific effects (cash, give, mult, lock, offline) call hooks the game installs via
-- `Admin.setHooks`, so core never touches a game's inventory shape directly.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Admin = {}

export type Args = { string }
export type Handler = (player: Player, args: Args, raw: string) -> string?

export type Hooks = {
	-- Add (or subtract) cash. Return the new balance.
	addCash: ((player: Player, amount: number) -> number)?,
	-- Grant an item by catalog key with an optional mutation; return false when unknown.
	giveItem: ((player: Player, itemKey: string, mutation: string?) -> boolean)?,
	-- Set a temporary personal income multiplier (0 clears).
	setMultiplier: ((player: Player, mult: number) -> ())?,
	-- Set the player's base lock to `seconds` from now.
	setLock: ((player: Player, seconds: number) -> ())?,
	-- Simulate `seconds` of offline accrual; return the cash awarded.
	simulateOffline: ((player: Player, seconds: number) -> number)?,
	-- Push a HUD announcement to one player or everyone (nil).
	announce: ((player: Player?, text: string) -> ())?,
	-- Health summary text (BuildHealth).
	health: (() -> string)?,
}

export type Deps = {
	DataService: {
		get: (player: Player) -> any?,
		update: (player: Player, fn: (data: any) -> ()) -> boolean?,
		save: ((player: Player) -> boolean)?,
	}?,
	Analytics: {
		custom: (player: Player, name: string, value: number?, fields: { [string]: any }?) -> (),
	},
	Log: {
		info: (tag: string, msg: string, data: any?) -> (),
		warn: (tag: string, msg: string, data: any?) -> (),
		error: (tag: string, msg: string, data: any?) -> (),
		recent: ((level: string?) -> { any })?,
	},
	Net: {
		defineEvent: (name: string, schema: { any }, opts: any?) -> any,
	}?,
	Schema: {
		string: (opts: { max: number?, pattern: string? }?) -> any,
	}?,
	LiveOps: {
		start: (name: string, duration: number?) -> boolean,
		stop: (name: string) -> boolean,
		names: () -> { string },
		active: () -> { any },
	}?,
	AntiExploit: {
		flag: (player: Player, reason: string, weight: number?) -> number,
	}?,
	Config: any?,
	RateLimiter: any?,
}

export type Options = {
	adminUserIds: { number },
	deps: Deps,
	-- Command prefix in chat (default "!"). The TextChat `/` path strips its own prefix.
	prefix: string?,
	-- Studio sessions are admins by default; set false to test the non-admin path.
	studioIsAdmin: boolean?,
}

local TAG = "Admin"
local EVENT_NAME = "Admin_Command"
local MAX_COMMAND_LENGTH = 200
local MAX_ANNOUNCE = 120

local adminIds: { [number]: boolean } = {}
local deps: Deps? = nil
local prefix = "!"
local studioIsAdmin = true
local commands: { [string]: Handler } = {}
local helpText: { [string]: string } = {}
local hooks: Hooks = {}
local netEvent: any = nil
local bound: { [Player]: RBXScriptConnection } = {}
local started = false

local function requireDeps(): Deps
	if deps == nil then
		error("Admin.Init must run before use", 3)
	end
	return deps :: Deps
end

local function reply(player: Player, text: string)
	local d = requireDeps()
	d.Log.info(TAG, text, { to = player.UserId })
	if hooks.announce ~= nil then
		pcall(hooks.announce, player, text)
	end
end

local function splitWords(text: string): Args
	local words: Args = {}
	for word in string.gmatch(text, "%S+") do
		table.insert(words, word)
	end
	return words
end

-- Strip anything that could carry a link (ARCHITECTURE §4) before it reaches chat/HUD.
local function sanitize(text: string): string
	local cleaned = string.gsub(text, "https?://%S+", "")
	cleaned = string.gsub(cleaned, "[%w%-]+%.[%w%-]+/%S*", "")
	cleaned = string.gsub(cleaned, "%s+", " ")
	return string.sub(cleaned, 1, MAX_ANNOUNCE)
end

local function findPlayer(nameOrPrefix: string?): Player?
	if nameOrPrefix == nil then
		return nil
	end
	local lowered = string.lower(nameOrPrefix)
	for _, p in Players:GetPlayers() do
		if string.lower(p.Name) == lowered or string.lower(p.DisplayName) == lowered then
			return p
		end
	end
	for _, p in Players:GetPlayers() do
		if string.sub(string.lower(p.Name), 1, #lowered) == lowered then
			return p
		end
	end
	return nil
end

--------------------------------------------------------------------------------
-- Admin check
--------------------------------------------------------------------------------

function Admin.isAdmin(player: Player): boolean
	if adminIds[player.UserId] then
		return true
	end
	if studioIsAdmin and RunService:IsStudio() then
		return true
	end
	return false
end

function Admin.addAdmin(userId: number)
	adminIds[userId] = true
end

--------------------------------------------------------------------------------
-- Registry
--------------------------------------------------------------------------------

-- Register (or override) a command. The handler may return a reply string.
function Admin.register(name: string, fn: Handler, help: string?)
	assert(
		type(name) == "string" and string.match(name, "^[%a][%w_]*$"),
		"Admin.register: bad command name"
	)
	commands[string.lower(name)] = fn
	if help ~= nil then
		helpText[string.lower(name)] = help
	end
end

function Admin.setHooks(newHooks: Hooks)
	for key, value in newHooks :: { [string]: any } do
		(hooks :: { [string]: any })[key] = value
	end
end

function Admin.commands(): { string }
	local list = {}
	for name in commands do
		table.insert(list, name)
	end
	table.sort(list)
	return list
end

--------------------------------------------------------------------------------
-- Dispatch
--------------------------------------------------------------------------------

-- Run a command line (without prefix). Returns true when a command was handled.
function Admin.execute(player: Player, line: string): boolean
	local d = requireDeps()
	if type(line) ~= "string" or #line == 0 or #line > MAX_COMMAND_LENGTH then
		return false
	end
	if not Admin.isAdmin(player) then
		if d.AntiExploit ~= nil then
			pcall(d.AntiExploit.flag, player, "admin_command_non_admin", 2)
		end
		d.Log.warn(TAG, "non-admin attempted command", { userId = player.UserId })
		return false
	end
	local args = splitWords(line)
	if #args == 0 then
		return false
	end
	local name = string.lower(table.remove(args, 1) :: string)
	local handler = commands[name]
	d.Analytics.custom(player, "AdminCommand", 1, { cmd = name })
	d.Log.info(TAG, "command", { userId = player.UserId, cmd = name, args = args })
	if handler == nil then
		reply(player, `Unknown command "{name}". Try help.`)
		return false
	end
	local okRun, result = pcall(handler, player, args, line)
	if not okRun then
		d.Log.error(TAG, "command errored", { cmd = name, err = tostring(result) })
		reply(player, `{name} failed: {tostring(result)}`)
		return true
	end
	if type(result) == "string" and #result > 0 then
		reply(player, result)
	end
	return true
end

local function onChatted(player: Player, message: string)
	if type(message) ~= "string" then
		return
	end
	if string.sub(message, 1, #prefix) ~= prefix then
		return
	end
	if not Admin.isAdmin(player) then
		return
	end
	Admin.execute(player, string.sub(message, #prefix + 1))
end

local function bindPlayer(player: Player)
	if bound[player] then
		return
	end
	bound[player] = player.Chatted:Connect(function(message: string)
		onChatted(player, message)
	end)
end

--------------------------------------------------------------------------------
-- Built-in commands
--------------------------------------------------------------------------------

local function requireNumber(args: Args, index: number, label: string): number
	local n = tonumber(args[index])
	if n == nil or n ~= n then
		error(`{label} must be a number`, 0)
	end
	return n
end

local function installBuiltins()
	Admin.register("help", function(_player, _args)
		local names = Admin.commands()
		local parts = {}
		for _, name in names do
			local h = helpText[name]
			table.insert(parts, if h then `{name} {h}` else name)
		end
		return "Commands: " .. table.concat(parts, " | ")
	end, "")

	Admin.register("cash", function(player, args)
		local amount = requireNumber(args, 1, "amount")
		if hooks.addCash == nil then
			return "cash: no addCash hook installed"
		end
		local balance = hooks.addCash(player, amount)
		return `cash {if amount >= 0 then "+" else ""}{amount} -> {balance}`
	end, "<n>")

	Admin.register("give", function(player, args)
		local key = args[1]
		if key == nil then
			return "give: itemKey required"
		end
		if hooks.giveItem == nil then
			return "give: no giveItem hook installed"
		end
		local okGive = hooks.giveItem(player, key, args[2])
		return if okGive
			then `gave {key}{if args[2] then " " .. args[2] else ""}`
			else `give: unknown item {key}`
	end, "<itemKey> [mutation]")

	Admin.register("mult", function(player, args)
		local mult = requireNumber(args, 1, "multiplier")
		if hooks.setMultiplier == nil then
			return "mult: no setMultiplier hook installed"
		end
		hooks.setMultiplier(player, math.max(0, mult))
		return `multiplier set to {mult}`
	end, "<x>")

	Admin.register("event", function(_player, args)
		local d = requireDeps()
		local name, mode = args[1], string.lower(args[2] or "on")
		if d.LiveOps == nil then
			return "event: LiveOps not wired"
		end
		if name == nil then
			return "events: " .. table.concat(d.LiveOps.names(), ", ")
		end
		if mode == "on" then
			local duration = tonumber(args[3])
			return if d.LiveOps.start(name, duration)
				then `event {name} ON`
				else `event: unknown {name}`
		elseif mode == "off" then
			return if d.LiveOps.stop(name) then `event {name} OFF` else `event: unknown {name}`
		end
		return "event <name> on|off [seconds]"
	end, "<name> on|off [sec]")

	Admin.register("lock", function(player, args)
		local seconds = requireNumber(args, 1, "seconds")
		if hooks.setLock == nil then
			return "lock: no setLock hook installed"
		end
		hooks.setLock(player, math.max(0, seconds))
		return `lock set to {seconds}s`
	end, "<sec>")

	Admin.register("save", function(player)
		local d = requireDeps()
		if d.DataService == nil or d.DataService.save == nil then
			return "save: DataService.save unavailable"
		end
		local okSave, saved = pcall(d.DataService.save, player)
		return if okSave and saved ~= false then "saved" else "save failed"
	end, "")

	Admin.register("offline", function(player, args)
		local seconds = requireNumber(args, 1, "seconds")
		if hooks.simulateOffline == nil then
			return "offline: no simulateOffline hook installed"
		end
		local award = hooks.simulateOffline(player, math.max(0, seconds))
		return `offline {seconds}s -> +{award}`
	end, "<sec>")

	Admin.register("health", function(_player)
		local d = requireDeps()
		local parts = {}
		if hooks.health ~= nil then
			local okHealth, text = pcall(hooks.health)
			table.insert(parts, if okHealth then tostring(text) else "health hook failed")
		end
		local attr = ServerScriptService:GetAttribute("BuildHealth")
		if attr ~= nil then
			table.insert(parts, `BuildHealth={tostring(attr)}`)
		end
		if d.LiveOps ~= nil then
			local active = {}
			for _, event in d.LiveOps.active() do
				table.insert(active, tostring((event :: any).name))
			end
			table.insert(parts, `events={table.concat(active, ",")}`)
		end
		if d.Log.recent ~= nil then
			local okRecent, errors = pcall(d.Log.recent, "error")
			if okRecent and type(errors) == "table" then
				table.insert(parts, `errors={#errors}`)
			end
		end
		table.insert(parts, `players={#Players:GetPlayers()}`)
		return if #parts > 0 then table.concat(parts, " ") else "ok"
	end, "")

	Admin.register("kick", function(player, args)
		local target = findPlayer(args[1])
		if target == nil then
			return `kick: player "{args[1] or ""}" not found`
		end
		if target == player then
			return "kick: cannot kick yourself"
		end
		local reason = sanitize(table.concat(args, " ", 2))
		pcall(function()
			target:Kick(if #reason > 0 then reason else "Kicked by admin")
		end)
		return `kicked {target.Name}`
	end, "<name> [reason]")

	Admin.register("announce", function(_player, args)
		local text = sanitize(table.concat(args, " "))
		if #text == 0 then
			return "announce: text required"
		end
		if hooks.announce == nil then
			return "announce: no announce hook installed"
		end
		hooks.announce(nil, text)
		return nil
	end, "<text>")
end

--------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------

function Admin.Init(options: Options)
	assert(
		type(options) == "table" and type(options.adminUserIds) == "table",
		"Admin.Init: adminUserIds required"
	)
	assert(
		type(options.deps) == "table" and options.deps.Log ~= nil and options.deps.Analytics ~= nil,
		"Admin.Init: deps.Log/Analytics required"
	)
	deps = options.deps
	table.clear(adminIds)
	for _, id in options.adminUserIds do
		if type(id) == "number" and id > 0 then
			adminIds[id] = true
		end
	end
	prefix = options.prefix or "!"
	studioIsAdmin = options.studioIsAdmin ~= false
	installBuiltins()
	local net, schema = options.deps.Net, options.deps.Schema
	if net ~= nil and schema ~= nil then
		local okEvent, event = pcall(
			net.defineEvent,
			EVENT_NAME,
			{ schema.string({ max = MAX_COMMAND_LENGTH }) },
			{
				rate = { count = 5, perSeconds = 5 },
			}
		)
		if okEvent then
			netEvent = event
		else
			options.deps.Log.warn(
				TAG,
				"Net.defineEvent failed; chat path only",
				{ err = tostring(event) }
			)
		end
	elseif net ~= nil then
		options.deps.Log.warn(
			TAG,
			"deps.Schema missing; Admin_Command remote not defined (chat path only)"
		)
	end
end

function Admin.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	Players.PlayerAdded:Connect(bindPlayer)
	for _, player in Players:GetPlayers() do
		bindPlayer(player)
	end
	Players.PlayerRemoving:Connect(function(player: Player)
		local conn = bound[player]
		if conn then
			conn:Disconnect()
			bound[player] = nil
		end
	end)
	if netEvent ~= nil then
		pcall(function()
			netEvent:OnServerEvent(function(player: Player, line: any)
				if type(line) == "string" then
					Admin.execute(player, line)
				end
			end)
		end)
	end
	local count = 0
	for _ in adminIds do
		count += 1
	end
	d.Log.info(
		TAG,
		"started",
		{ admins = count, studio = RunService:IsStudio() and studioIsAdmin, prefix = prefix }
	)
end

function Admin.reset()
	for _, conn in bound do
		conn:Disconnect()
	end
	table.clear(bound)
	table.clear(adminIds)
	table.clear(commands)
	table.clear(helpText)
	hooks = {}
	deps = nil
	netEvent = nil
	prefix = "!"
	studioIsAdmin = true
	started = false
end

return Admin
