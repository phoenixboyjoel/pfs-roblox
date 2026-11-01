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

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Log = require(Shared.Log)
local Signal = require(Shared.Signal)
local Types = require(Shared.Types)
local Net = require(Shared.Net)

-- ProfileStore is nonstrict and its `Profile<T>` uses a `T & JSONAcceptable` intersection that
-- does not unify with our indexer-typed ProfileData, so the boundary is cast once here and the
-- surface we use is re-declared below with the shapes from ProfileStore's header comment.
local ProfileStore: ProfileStoreModule = require(script.Parent.vendor.ProfileStore) :: any

local DataService = {}

local TAG = "Data"
local MAX_RECEIPTS = 500
local KICK_MESSAGE = "Data failed to load — please rejoin"
local DEFAULT_LOAD_TIMEOUT = 30

export type ProfileData = Types.PlayerProfileData
export type Migration = Types.Migration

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

type State = {
	store: Store?,
	template: ProfileData?,
	migrations: { Migration },
	latestVersion: number,
	profiles: { [Player]: Profile },
	loading: { [Player]: boolean },
	releasing: { [Player]: boolean },
	locks: { [Player]: { waiting: number, held: boolean, queue: { thread } } },
	kickOnFail: boolean,
	started: boolean,
}

local state: State = {
	store = nil,
	template = nil,
	migrations = {},
	latestVersion = 0,
	profiles = {},
	loading = {},
	releasing = {},
	locks = {},
	kickOnFail = not RunService:IsStudio(),
	started = false,
}

local loadedSignal = Signal.new() :: Signal.Signal<Player, Profile>
local releasedSignal = Signal.new() :: Signal.Signal<Player, Profile>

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

local function profileKey(player: Player): string
	return `p_{player.UserId}`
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

local function pruneReceipts(receipts: { [string]: number })
	local count = 0
	for _ in receipts do
		count += 1
	end
	if count <= MAX_RECEIPTS then
		return
	end
	local entries = {}
	for id, stamp in receipts do
		table.insert(entries, { id = id, at = stamp })
	end
	table.sort(entries, function(a: { id: string, at: number }, b: { id: string, at: number })
		return a.at < b.at
	end)
	for index = 1, count - MAX_RECEIPTS do
		receipts[entries[index].id] = nil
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
	if state.profiles[player] ~= profile then
		return
	end
	state.profiles[player] = nil
	state.locks[player] = nil
	local intentional = state.releasing[player] == true
	state.releasing[player] = nil
	releasedSignal:Fire(player, profile)
	-- ProfileStore also fires OnSessionEnd when another server steals the session or a save
	-- discovers the lock is gone; the player must not keep playing on stale data.
	if not intentional and player.Parent ~= nil then
		Log.warn(TAG, "session ended externally; kicking", { userId = player.UserId })
		pcall(function()
			player:Kick("Your data was loaded on another server — please rejoin")
		end)
	end
end

local function loadPlayer(player: Player)
	local store = state.store
	if not store then
		kickForLoadFailure(player, "DataService.Init not called")
		return
	end
	if state.profiles[player] or state.loading[player] then
		return
	end
	state.loading[player] = true

	local profile = store:StartSessionAsync(profileKey(player), {
		Cancel = function()
			return player.Parent == nil
		end,
	})

	state.loading[player] = nil
	if player.Parent == nil then
		if profile then
			profile:EndSession()
		end
		return
	end
	if not profile then
		kickForLoadFailure(
			player,
			"StartSessionAsync returned nil (session conflict or DataStore down)"
		)
		return
	end

	profile:AddUserId(player.UserId)
	profile:Reconcile()

	local data = profile.Data
	local now = os.time()
	if data.Meta.createdAt == 0 then
		data.Meta.createdAt = now
	end
	data.Meta.lastSeen = now
	data.Meta.loads += 1
	runMigrations(player, data)
	pruneReceipts(data.Receipts)

	profile.OnSessionEnd:Connect(function()
		onProfileReleased(player, profile)
	end)

	state.profiles[player] = profile
	state.locks[player] = { waiting = 0, held = false, queue = {} }
	Log.info(TAG, "loaded", {
		userId = player.UserId,
		version = data.Meta.version,
		loads = data.Meta.loads,
		mock = ProfileStore.DataStoreState ~= "Access",
	})
	loadedSignal:Fire(player, profile)
end

local function releasePlayer(player: Player)
	Net.forgetPlayer(player)
	local profile = state.profiles[player]
	if not profile then
		return
	end
	profile.Data.Meta.lastSeen = os.time()
	state.releasing[player] = true
	profile:EndSession()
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
	-- fires our released signals first so services can do their last writes.
	game:BindToClose(function()
		for player in state.profiles do
			releasePlayer(player)
		end
	end)
end

-- The ProfileStore profile, or nil while loading / after release.
function DataService.get(player: Player): Profile?
	return state.profiles[player]
end

-- Yields until the profile is loaded, up to `timeout` seconds (default 30). Returns nil on
-- timeout or if the player left.
function DataService.getAsync(player: Player, timeout: number?): Profile?
	local profile = state.profiles[player]
	if profile then
		return profile
	end
	local deadline = os.clock() + (timeout or DEFAULT_LOAD_TIMEOUT)
	while os.clock() < deadline do
		if player.Parent == nil then
			return nil
		end
		profile = state.profiles[player]
		if profile then
			return profile
		end
		task.wait(0.1)
	end
	return nil
end

function DataService.isLoaded(player: Player): boolean
	return state.profiles[player] ~= nil
end

local function acquire(player: Player): boolean
	local lock = state.locks[player]
	if not lock then
		return false
	end
	if lock.held then
		table.insert(lock.queue, coroutine.running())
		coroutine.yield()
		-- Woken by release; re-check the profile still exists (player may have left).
		if state.locks[player] ~= lock then
			return false
		end
	end
	lock.held = true
	return true
end

local function release(player: Player)
	local lock = state.locks[player]
	if not lock then
		return
	end
	lock.held = false
	local next = table.remove(lock.queue, 1)
	if next then
		task.spawn(next)
	end
end

-- Runs `fn(data)` under the player's mutex so two yielding services cannot interleave writes.
-- `fn` may yield. Returns true when it ran and succeeded. Errors inside `fn` are logged and
-- the lock is released.
function DataService.update(player: Player, fn: (data: ProfileData) -> ()): boolean
	local profile = state.profiles[player]
	if not profile then
		return false
	end
	if not acquire(player) then
		return false
	end
	local ok, err: any = xpcall(fn, debug.traceback, profile.Data)
	release(player)
	if not ok then
		Log.error(TAG, "update failed", { userId = player.UserId, err = tostring(err) })
		return false
	end
	return true
end

-- Forces an immediate save (after a purchase, a code, a rebirth). Fire-and-forget.
function DataService.save(player: Player)
	local profile = state.profiles[player]
	if profile and profile:IsActive() then
		profile:Save()
	end
end

function DataService.onLoaded(fn: (player: Player, profile: Profile) -> ()): Signal.Connection
	-- Replay for already-loaded players so late subscribers (Start order) do not miss anyone.
	for player, profile in state.profiles do
		task.spawn(fn, player, profile)
	end
	return loadedSignal:Connect(fn)
end

function DataService.onReleased(fn: (player: Player, profile: Profile) -> ()): Signal.Connection
	return releasedSignal:Connect(fn)
end

-- Receipt dedup for ProcessReceipt. Returns true when the purchaseId was already recorded
-- (grant nothing, return PurchaseGranted). Otherwise records it and returns false; the caller
-- must then grant and persist before returning PurchaseGranted. Oldest entries are pruned at
-- 500 so the profile cannot grow without bound.
function DataService.recordReceipt(player: Player, purchaseId: string): boolean
	local profile = state.profiles[player]
	if not profile then
		return false
	end
	local receipts = profile.Data.Receipts
	local id = tostring(purchaseId)
	if receipts[id] ~= nil then
		return true
	end
	receipts[id] = os.time()
	pruneReceipts(receipts)
	return false
end

-- Undo a receipt record when the grant failed, so Roblox's retry can grant it.
function DataService.forgetReceipt(player: Player, purchaseId: string)
	local profile = state.profiles[player]
	if profile then
		profile.Data.Receipts[tostring(purchaseId)] = nil
	end
end

-- True once the receipt has reached the DataStore (ProfileStore.LastSavedData). Monetization
-- waits on this before returning PurchaseGranted.
function DataService.isReceiptPersisted(player: Player, purchaseId: string): boolean
	local profile = state.profiles[player]
	if not profile then
		return false
	end
	local saved: any = profile.LastSavedData
	return typeof(saved) == "table"
		and typeof(saved.Receipts) == "table"
		and saved.Receipts[tostring(purchaseId)] ~= nil
end

-- Kicks a player whose profile never loaded (e.g. a service needed data and found none after
-- the timeout). Safe to call for loaded players (no-op).
function DataService.kickIfUnloaded(player: Player)
	if state.profiles[player] then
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
	for _ in state.profiles do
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
