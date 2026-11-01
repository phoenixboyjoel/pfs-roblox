--!strict
-- DataService: the only module that talks to the player DataStore. Wraps the vendored
-- ProfileStore (loleris) which provides session locking, autosave (300s) and a BindToClose
-- flush. This module adds: a stable template with `Meta`/`Receipts`/`RedeemedCodes`, ordered
-- migrations, a per-player mutex for `update`, loaded/released signals, receipt dedup, and the
-- Studio fallback (ProfileStore's own mock store kicks in when the place has no API access).
--
-- Lifecycle:
--   DataService.Init({ storeName = "PlayerData_v1", template = GameTemplate, migrations = {...} })
--   DataService.Start()
--   DataService.onLoaded(function(player, profile) ... end)
--
-- Every write to profile data should go through `DataService.update(player, fn)`; reads can
-- use `DataService.get(player).Data` directly. Never store Instances, mixed tables or arrays
-- with holes in profile data (ProfileStore errors on save).
--
-- Sessions are keyed by UserId (review P2-5): a leave + rejoin to the same server waits for the
-- old session to end instead of starting a second one, and every lookup compares the Player
-- instance, so the old instance's release can never kick the new one.
-- `DataService.beforeRelease(fn)` hooks run inside release, before EndSession (errors isolated),
-- so services can flush runtime state (carried items, LastSeen) into the profile that saves.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Log = require(Shared.Log)
local Signal = require(Shared.Signal)
local Types = require(Shared.Types)
local Net = require(Shared.Net)
local Mutex = require(Shared.Mutex)
local Receipts = require(Shared.Receipts)

-- ProfileStore is nonstrict and its `Profile<T>` uses a `T & JSONAcceptable` intersection that
-- does not unify with our indexer-typed ProfileData, so the boundary is cast once here and the
-- surface we use is re-declared below with the shapes from ProfileStore's header comment.
local ProfileStore: ProfileStoreModule = require(script.Parent.vendor.ProfileStore) :: any

local DataService = {}

local TAG = "Data"
local MAX_RECEIPTS = Receipts.MAX
local KICK_MESSAGE = "Data failed to load — please rejoin"
local DEFAULT_LOAD_TIMEOUT = 30
-- Same-server rejoin: how long a new Player instance waits for the old session to end, and how
-- often StartSessionAsync is retried while ProfileStore still reports the key as active here.
local REJOIN_WAIT_SECONDS = 30
local SESSION_RETRY_TICKS = 20
local SESSION_RETRY_STEP = 0.5

export type ProfileData = Types.PlayerProfileData
export type Migration = Types.Migration
export type ReceiptStatus = Receipts.Status

type StoreSignal<T...> = {
	Connect: (self: any, listener: (T...) -> ()) -> { Disconnect: (self: any) -> () },
}

export type Profile = {
	Data: ProfileData,
	LastSavedData: ProfileData,
	FirstSessionTime: number,
	SessionLoadCount: number,
	Session: { PlaceId: number, JobId: string }?,
	UserIds: { number },
	Key: string,
	OnSave: StoreSignal<>,
	OnLastSave: StoreSignal<string>,
	OnSessionEnd: StoreSignal<>,
	OnAfterSave: StoreSignal<ProfileData>,
	IsActive: (self: Profile) -> boolean,
	Reconcile: (self: Profile) -> (),
	EndSession: (self: Profile) -> (),
	AddUserId: (self: Profile, userId: number) -> (),
	RemoveUserId: (self: Profile, userId: number) -> (),
	MessageHandler: (self: Profile, fn: (message: any, processed: () -> ()) -> ()) -> (),
	Save: (self: Profile) -> (),
}

type Store = {
	Name: string,
	StartSessionAsync: (
		self: Store,
		key: string,
		params: { Steal: boolean?, Cancel: (() -> boolean)? }?
	) -> Profile?,
	MessageAsync: (self: Store, key: string, message: any) -> boolean,
	GetAsync: (self: Store, key: string, version: string?) -> Profile?,
	RemoveAsync: (self: Store, key: string) -> boolean,
}

type ProfileStoreModule = {
	IsClosing: boolean,
	IsCriticalState: boolean,
	DataStoreState: "NotReady" | "NoInternet" | "NoAccess" | "Access",
	OnError: StoreSignal<string, string, string>,
	OnOverwrite: StoreSignal<string, string>,
	OnCriticalToggle: StoreSignal<boolean>,
	New: (storeName: string, template: any) -> Store,
	SetConstant: (name: string, value: number) -> (),
}

export type InitOptions = {
	storeName: string,
	template: { [string]: any },
	migrations: { Migration }?,
	autosaveSeconds: number?, -- default 300 (ProfileStore AUTO_SAVE_PERIOD)
	kickOnFail: boolean?, -- default true outside Studio
}

-- One live session: the Player instance it belongs to, its profile and its update lock.
type Entry = {
	player: Player,
	profile: Profile,
	lock: Mutex.Mutex,
	releasing: boolean,
}

type State = {
	store: Store?,
	template: ProfileData?,
	migrations: { Migration },
	latestVersion: number,
	sessions: { [number]: Entry }, -- UserId -> live session
	loading: { [number]: Player }, -- UserId -> Player instance whose load is in flight
	kickOnFail: boolean,
	started: boolean,
}

local state: State = {
	store = nil,
	template = nil,
	migrations = {},
	latestVersion = 0,
	sessions = {},
	loading = {},
	kickOnFail = not RunService:IsStudio(),
	started = false,
}

local loadedSignal = Signal.new() :: Signal.Signal<Player, Profile>
local releasedSignal = Signal.new() :: Signal.Signal<Player, Profile>
local beforeReleaseHooks: { (player: Player, profile: Profile) -> () } = {}

local function deepCopy(value: any): any
	if typeof(value) ~= "table" then
		return value
	end
	local out = {}
	for key, child in value do
		out[key] = deepCopy(child)
	end
	return out
end

-- Not inlined: a `player.Parent == nil` early return would refine `Parent` for the rest of the
-- function (including closures), which the type checker then rejects.
local function hasLeft(player: Player): boolean
	return player.Parent == nil
end

local function profileKey(player: Player): string
	return `p_{player.UserId}`
end

-- The live session for exactly this Player instance (nil for a stale instance of a rejoiner).
local function entryFor(player: Player): Entry?
	local entry = state.sessions[player.UserId]
	if entry ~= nil and entry.player == player then
		return entry
	end
	return nil
end

-- Builds the canonical template: the game's template plus the reserved core keys. Reserved
-- keys the game also defines are overwritten with a warning so Meta/Receipts stay consistent.
local function buildTemplate(gameTemplate: { [string]: any }, latestVersion: number): ProfileData
	local template: { [string]: any } = deepCopy(gameTemplate)
	for _, reserved in { "Meta", "Receipts", "RedeemedCodes" } do
		if template[reserved] ~= nil then
			Log.warn(TAG, "template defines a reserved key; core owns it", { key = reserved })
		end
	end
	template.Meta = { version = latestVersion, createdAt = 0, lastSeen = 0, loads = 0 }
	template.Receipts = {}
	template.RedeemedCodes = {}
	return template :: any
end

local function runMigrations(player: Player, data: ProfileData)
	local meta = data.Meta
	local from = meta.version
	for _, migration in state.migrations do
		if migration.version > meta.version then
			local ok, err: any = pcall(migration.up, data)
			if not ok then
				Log.error(TAG, "migration failed", {
					userId = player.UserId,
					version = migration.version,
					err = tostring(err),
				})
				-- Stop here: later migrations assume this one ran. Version stays below the
				-- failed step so the next load retries after a fix ships.
				return
			end
			meta.version = migration.version
		end
	end
	if meta.version ~= from then
		Log.info(TAG, "migrated", { userId = player.UserId, from = from, to = meta.version })
	end
end

local function kickForLoadFailure(player: Player, why: string)
	Log.error(TAG, "load failed", { userId = player.UserId, why = why, kick = state.kickOnFail })
	if state.kickOnFail then
		pcall(function()
			player:Kick(KICK_MESSAGE)
		end)
	end
end

local function onProfileReleased(player: Player, profile: Profile)
	local entry = state.sessions[player.UserId]
	if entry == nil or entry.player ~= player or entry.profile ~= profile then
		return
	end
	state.sessions[player.UserId] = nil
	-- Wake every queued update so none stays suspended forever (they return false).
	entry.lock:close()
	local intentional = entry.releasing
	releasedSignal:Fire(player, profile)
	-- ProfileStore also fires OnSessionEnd when another server steals the session or a save
	-- discovers the lock is gone; the player must not keep playing on stale data. Only THIS
	-- Player instance is ever kicked (a same-server rejoiner is a different instance).
	if not intentional and player.Parent ~= nil then
		Log.warn(TAG, "session ended externally; kicking", { userId = player.UserId })
		pcall(function()
			player:Kick("Your data was loaded on another server — please rejoin")
		end)
	end
end

local releasePlayer: (player: Player) -> ()

-- StartSessionAsync with retries while ProfileStore still holds the key in this server (the
-- previous instance's EndSession is in flight). Returns nil when cancelled or out of retries.
local function startSession(store: Store, player: Player): (Profile?, string?)
	local lastErr: string? = nil
	for _ = 1, SESSION_RETRY_TICKS do
		if hasLeft(player) then
			return nil, "left"
		end
		local ok, result: any = pcall(function()
			return store:StartSessionAsync(profileKey(player), {
				Cancel = function()
					return hasLeft(player)
				end,
			})
		end)
		if ok then
			return result, nil
		end
		local errText = tostring(result)
		lastErr = errText
		if not string.find(errText, "already loaded", 1, true) then
			return nil, errText
		end
		task.wait(SESSION_RETRY_STEP)
	end
	return nil, lastErr
end

local function loadPlayer(player: Player)
	local store = state.store
	if not store then
		kickForLoadFailure(player, "DataService.Init not called")
		return
	end
	local userId = player.UserId
	-- Same-server rejoin: wait until the previous instance's load/session is gone.
	local deadline = os.clock() + REJOIN_WAIT_SECONDS
	while true do
		local loadingFor = state.loading[userId]
		local existing = state.sessions[userId]
		if loadingFor == player or (existing ~= nil and existing.player == player) then
			return -- already loading / loaded for this instance
		end
		if not loadingFor and not existing then
			break
		end
		if existing ~= nil and hasLeft(existing.player) and not existing.releasing then
			releasePlayer(existing.player)
		end
		if hasLeft(player) then
			return
		end
		if os.clock() > deadline then
			kickForLoadFailure(player, "previous session on this server did not end")
			return
		end
		task.wait(0.1)
	end
	state.loading[userId] = player

	local profile, err = startSession(store, player)

	if state.loading[userId] == player then
		state.loading[userId] = nil
	end
	if hasLeft(player) then
		if profile then
			profile:EndSession()
		end
		return
	end
	if not profile then
		kickForLoadFailure(
			player,
			`StartSessionAsync returned nil (session conflict or DataStore down): {tostring(err)}`
		)
		return
	end

	profile:AddUserId(userId)
	profile:Reconcile()

	local data = profile.Data
	local now = os.time()
	if data.Meta.createdAt == 0 then
		data.Meta.createdAt = now
	end
	data.Meta.lastSeen = now
	data.Meta.loads += 1
	runMigrations(player, data)
	Receipts.prune(data.Receipts, MAX_RECEIPTS)

	local entry: Entry = {
		player = player,
		profile = profile,
		lock = Mutex.new(),
		releasing = false,
	}
	state.sessions[userId] = entry
	profile.OnSessionEnd:Connect(function()
		onProfileReleased(player, profile)
	end)
	Log.info(TAG, "loaded", {
		userId = userId,
		version = data.Meta.version,
		loads = data.Meta.loads,
		mock = ProfileStore.DataStoreState ~= "Access",
	})
	loadedSignal:Fire(player, profile)
end

releasePlayer = function(player: Player)
	Net.forgetPlayer(player)
	local entry = entryFor(player)
	if not entry or entry.releasing then
		return
	end
	entry.releasing = true
	-- Flush hooks run while the profile is still active; each is isolated so one failing
	-- service cannot block the save. Hooks may call DataService.update (it still works here).
	for _, hook in beforeReleaseHooks do
		local ok, err: any = xpcall(hook, debug.traceback, player, entry.profile)
		if not ok then
			Log.error(
				TAG,
				"beforeRelease hook failed",
				{ userId = player.UserId, err = tostring(err) }
			)
		end
	end
	entry.profile.Data.Meta.lastSeen = os.time()
	entry.profile:EndSession()
end

-- `Init` wires the store; no yields. `migrations` run in ascending version order on every load
-- where `Meta.version < migration.version`; the template's version is the highest migration.
function DataService.Init(options: InitOptions)
	assert(typeof(options) == "table", "DataService.Init: options table required")
	assert(typeof(options.storeName) == "string" and #options.storeName > 0, "storeName required")
	assert(typeof(options.template) == "table", "template required")
	if state.store then
		Log.warn(TAG, "Init called twice; ignoring", { store = options.storeName })
		return
	end

	local migrations: { Migration } = table.clone(options.migrations or {})
	table.sort(migrations, function(a: Migration, b: Migration)
		return a.version < b.version
	end)
	local latest = 0
	for _, migration in migrations do
		assert(migration.version > latest, "DataService.Init: migration versions must be unique")
		latest = migration.version
	end
	state.migrations = migrations
	state.latestVersion = latest
	state.template = buildTemplate(options.template, latest)
	if options.kickOnFail ~= nil then
		state.kickOnFail = options.kickOnFail
	end
	if options.autosaveSeconds then
		ProfileStore.SetConstant("AUTO_SAVE_PERIOD", math.max(30, options.autosaveSeconds))
	end

	state.store = ProfileStore.New(options.storeName, state.template)

	ProfileStore.OnError:Connect(function(message: string, storeName: string, key: string)
		Log.error(TAG, "ProfileStore error", { message = message, store = storeName, key = key })
	end)
	ProfileStore.OnOverwrite:Connect(function(storeName: string, key: string)
		Log.error(TAG, "ProfileStore overwrite (corrupt key?)", { store = storeName, key = key })
	end)
	ProfileStore.OnCriticalToggle:Connect(function(isCritical: boolean)
		Log.warn(TAG, "ProfileStore critical state", { critical = isCritical })
	end)

	if RunService:IsStudio() then
		task.spawn(function()
			local deadline = os.clock() + 10
			while ProfileStore.DataStoreState == "NotReady" and os.clock() < deadline do
				task.wait(0.1)
			end
			if ProfileStore.DataStoreState ~= "Access" then
				Log.warn(
					TAG,
					"STUDIO: no DataStore access; using in-memory profiles (nothing persists)",
					{
						state = ProfileStore.DataStoreState,
					}
				)
			end
		end)
	end
end

function DataService.Start()
	if state.started then
		return
	end
	state.started = true
	assert(state.store, "DataService.Start: call Init first")

	Players.PlayerAdded:Connect(function(player)
		task.spawn(loadPlayer, player)
	end)
	Players.PlayerRemoving:Connect(releasePlayer)
	for _, player in Players:GetPlayers() do
		task.spawn(loadPlayer, player)
	end
	-- ProfileStore registers its own BindToClose that flushes every active profile; this one
	-- runs beforeRelease hooks and fires our released signals first so services can do their
	-- last writes.
	game:BindToClose(function()
		local players = {}
		for _, entry in state.sessions do
			table.insert(players, entry.player)
		end
		for _, player in players do
			releasePlayer(player)
		end
	end)
end

-- The ProfileStore profile, or nil while loading / after release / for a stale instance.
function DataService.get(player: Player): Profile?
	local entry = entryFor(player)
	return if entry then entry.profile else nil
end

-- Yields until the profile is loaded, up to `timeout` seconds (default 30). Returns nil on
-- timeout or if the player left.
function DataService.getAsync(player: Player, timeout: number?): Profile?
	local profile = DataService.get(player)
	if profile then
		return profile
	end
	local deadline = os.clock() + (timeout or DEFAULT_LOAD_TIMEOUT)
	while os.clock() < deadline do
		if player.Parent == nil then
			return nil
		end
		profile = DataService.get(player)
		if profile then
			return profile
		end
		task.wait(0.1)
	end
	return nil
end

function DataService.isLoaded(player: Player): boolean
	return entryFor(player) ~= nil
end

-- Runs `fn(data)` under the player's mutex so two yielding services cannot interleave writes.
-- `fn` may yield, but must NOT call DataService.update for the same player (not re-entrant):
-- a nested call from inside `fn` raises an error at once instead of deadlocking the player's
-- lock (and with it beforeRelease/EndSession). Inside an outer update that error is caught by
-- the outer xpcall, logged, and the outer update returns false (verification 2026-11-01).
-- Returns true when it ran and succeeded. Errors inside `fn` are logged and the lock is
-- released. Returns false without running `fn` when the profile is gone (or goes while
-- waiting for the lock).
function DataService.update(player: Player, fn: (data: ProfileData) -> ()): boolean
	local entry = entryFor(player)
	if not entry then
		return false
	end
	local lock = entry.lock
	if lock:heldByCurrent() then
		error(
			`DataService.update: nested update for player {player.UserId} (not re-entrant; `
				.. "mutate the outer update's data table instead)",
			2
		)
	end
	if not lock:acquire() then
		return false
	end
	if entryFor(player) ~= entry then
		lock:release()
		return false
	end
	local ok, err: any = xpcall(fn, debug.traceback, entry.profile.Data)
	lock:release()
	if not ok then
		Log.error(TAG, "update failed", { userId = player.UserId, err = tostring(err) })
		return false
	end
	return true
end

-- Forces an immediate save (after a purchase, a code, a rebirth). Fire-and-forget.
function DataService.save(player: Player)
	local profile = DataService.get(player)
	if profile and profile:IsActive() then
		profile:Save()
	end
end

function DataService.onLoaded(fn: (player: Player, profile: Profile) -> ()): Signal.Connection
	-- Replay for already-loaded players so late subscribers (Start order) do not miss anyone.
	for _, entry in state.sessions do
		task.spawn(fn, entry.player, entry.profile)
	end
	return loadedSignal:Connect(fn)
end

function DataService.onReleased(fn: (player: Player, profile: Profile) -> ()): Signal.Connection
	return releasedSignal:Connect(fn)
end

-- Registers a flush hook that runs inside release, BEFORE EndSession saves the profile: the
-- last chance to write runtime state (carried items, LastSeen). Hooks run in registration
-- order; an error in one is logged and does not stop the others or the save. Returns an
-- unregister function.
function DataService.beforeRelease(fn: (player: Player, profile: Profile) -> ()): () -> ()
	table.insert(beforeReleaseHooks, fn)
	return function()
		local index = table.find(beforeReleaseHooks, fn)
		if index then
			table.remove(beforeReleaseHooks, index)
		end
	end
end

-- Receipt ledger (contract: Receipts.luau and docs/BACKLOG.md "Receipt contract 2026-11").
-- Monetization writes `{ at, granted }` inside the same update that applies the effect; these
-- accessors read it.

-- "none" | "pending" | "granted" for the in-memory profile (nil profile -> "none").
function DataService.receiptStatus(player: Player, purchaseId: string): ReceiptStatus
	local profile = DataService.get(player)
	if not profile then
		return "none"
	end
	return Receipts.status(profile.Data.Receipts, tostring(purchaseId))
end

-- Compatibility: records `purchaseId` as pending when absent. Returns true when it was already
-- recorded (any status). New code writes the ledger inside its grant update instead.
function DataService.recordReceipt(player: Player, purchaseId: string): boolean
	local profile = DataService.get(player)
	if not profile then
		return false
	end
	local receipts = profile.Data.Receipts
	local id = tostring(purchaseId)
	if receipts[id] ~= nil then
		return true
	end
	Receipts.mark(receipts, id, false, os.time())
	return false
end

-- Drops a PENDING record after a grant definitively failed (policy block, no handler, hook
-- returned false). Never removes a granted record: forgetting a granted receipt is how a
-- retry double-grants.
function DataService.forgetReceipt(player: Player, purchaseId: string)
	local profile = DataService.get(player)
	if not profile then
		return
	end
	local id = tostring(purchaseId)
	if Receipts.status(profile.Data.Receipts, id) == "pending" then
		profile.Data.Receipts[id] = nil
	end
end

-- True once the receipt reached the DataStore WITH granted = true (ProfileStore.LastSavedData).
-- Monetization waits on this before returning PurchaseGranted.
function DataService.isReceiptPersisted(player: Player, purchaseId: string): boolean
	local profile = DataService.get(player)
	if not profile then
		return false
	end
	local saved: any = profile.LastSavedData
	return typeof(saved) == "table"
		and typeof(saved.Receipts) == "table"
		and Receipts.isGranted(saved.Receipts, tostring(purchaseId))
end

-- Kicks a player whose profile never loaded (e.g. a service needed data and found none after
-- the timeout). Safe to call for loaded players (no-op).
function DataService.kickIfUnloaded(player: Player)
	if DataService.get(player) then
		return
	end
	Log.warn(TAG, "kickIfUnloaded", { userId = player.UserId })
	pcall(function()
		player:Kick(KICK_MESSAGE)
	end)
end

-- Snapshot for Admin `!health` and BuildHealth.
function DataService.report(): { [string]: any }
	local loaded = 0
	for _ in state.sessions do
		loaded += 1
	end
	return {
		store = if state.store then state.store.Name else nil,
		loaded = loaded,
		players = #Players:GetPlayers(),
		version = state.latestVersion,
		dataStoreState = ProfileStore.DataStoreState,
		critical = ProfileStore.IsCriticalState,
	}
end

return DataService
