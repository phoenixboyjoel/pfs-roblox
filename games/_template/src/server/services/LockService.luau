--!strict
-- LockService: the base lock. `Lock` intent (remote or the door prompt) starts a countdown of
-- base + perRebirth × rebirths + VIP bonus seconds (Appointment.countdown); the door part turns
-- solid, and a cooldown blocks re-locking for `cooldownSeconds` after expiry. `lockEndsAt` /
-- `cooldownEndsAt` replicate through HUD_State and the plot's `Locked` attribute.
--
-- Owner pass-through: each plot has its own pair of collision groups (`PFS_Owner<i>` for the
-- owner's character parts, `PFS_Door<i>` for the door) set non-collidable with each other, so
-- the owner walks through their own locked door while everyone else bounces. 2 groups × server
-- size (6) = 12 of the 32 Roblox allows.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local PhysicsService = game:GetService("PhysicsService")

local Shared = ReplicatedStorage.PFS.Shared
local Appointment = require(Shared.Appointment)
local Products = require(Shared.Products)
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Format = require(Shared.Format)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local GameState = require(script.Parent.GameState)
local PlotService = require(script.Parent.PlotService)
local IncomeService = require(script.Parent.IncomeService)
local Mark = require(script.Parent.Mark)

local LockService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
	Monetization: typeof(require(ServerScriptService.PFS.Server.Monetization)),
}

local TAG = "Lock"

local deps: Deps? = nil
local started = false
local expiryThreads: { [Player]: thread } = {}

local function requireDeps(): Deps
	assert(deps, "LockService.Init must run before use")
	return deps :: Deps
end

local function ownerGroup(index: number): string
	return `PFS_Owner{index}`
end

local function doorGroup(index: number): string
	return `PFS_Door{index}`
end

function LockService.durationFor(player: Player): number
	local d = requireDeps()
	local profile = d.DataService.get(player)
	local rebirths = if profile then (profile.Data :: any).Rebirths or 0 else 0
	local grant = Products.combineGrants(GameConfig.products, d.Monetization.ownedKeys(player))
	local cfg = GameConfig.lock
	-- VIP bonus applied ONCE (review P2-6): the pass grant's lockBonusSeconds when it has one,
	-- else GameConfig.lock.vipBonusSeconds for a VIP grant without its own number.
	local bonus = grant.lockBonusSeconds
	if bonus == nil then
		bonus = if grant.vip then cfg.vipBonusSeconds else 0
	end
	return cfg.baseSeconds + cfg.perRebirthSeconds * rebirths + (bonus or 0)
end

function LockService.isLocked(player: Player): boolean
	local rt = GameState.runtime(player)
	return rt ~= nil and rt.lockEndsAt > Appointment.syncedNow()
end

function LockService.isPlotLocked(plotIndex: number): boolean
	local owner = PlotService.ownerOf(plotIndex)
	return owner ~= nil and LockService.isLocked(owner)
end

local function setupGroups()
	for index = 1, GameConfig.game.serverSize do
		pcall(function()
			PhysicsService:RegisterCollisionGroup(ownerGroup(index))
			PhysicsService:RegisterCollisionGroup(doorGroup(index))
			PhysicsService:CollisionGroupSetCollidable(ownerGroup(index), doorGroup(index), false)
		end)
		local door = PlotService.door(index)
		if door then
			door.CollisionGroup = doorGroup(index)
		end
	end
end

local function tagCharacter(player: Player, character: Model)
	local rt = GameState.runtime(player)
	if rt == nil or rt.plotIndex == 0 then
		return
	end
	local group = ownerGroup(rt.plotIndex)
	local function tag(instance: Instance)
		if instance:IsA("BasePart") then
			instance.CollisionGroup = group
		end
	end
	for _, descendant in character:GetDescendants() do
		tag(descendant)
	end
	character.DescendantAdded:Connect(tag)
end

local function applyDoorState(player: Player, locked: boolean)
	local rt = GameState.runtime(player)
	if rt == nil or rt.plotIndex == 0 then
		return
	end
	PlotService.setDoor(rt.plotIndex, locked)
end

-- Opens the door once the synced clock says the lock is over. The thread is cosmetic only: the
-- lock itself is `rt.lockEndsAt > Appointment.syncedNow()` (one clock, review P1-8), so a clock
-- step or a late thread can never extend or shorten a lock; on wake the thread re-validates
-- against the clock and sleeps again if it woke early.
local function expiryLoop(player: Player, endsAt: number)
	local d = requireDeps()
	while true do
		local remaining = endsAt - Appointment.syncedNow()
		if remaining <= 0 then
			break
		end
		task.wait(remaining)
	end
	expiryThreads[player] = nil
	if player.Parent == nil then
		return
	end
	local current = GameState.runtime(player)
	if current == nil or current.lockEndsAt ~= endsAt then
		return -- superseded by a newer lock / admin clear
	end
	applyDoorState(player, false)
	d.Analytics.custom(player, AnalyticsEvents.Custom.LockExpired, 1, nil)
	Remotes.Toast:FireClient(player, {
		text = "Your base is OPEN. Defend it!",
		kind = "danger",
		seconds = 3,
		sound = "lock_alarm",
	})
	Mark.ok("lockexpired")
	IncomeService.pushState(player)
end

local function setLock(player: Player, seconds: number, cooldown: number?)
	local d = requireDeps()
	local rt = GameState.runtime(player)
	if rt == nil then
		return
	end
	local existing = expiryThreads[player]
	if existing then
		task.cancel(existing)
		expiryThreads[player] = nil
	end
	if seconds <= 0 then
		rt.lockEndsAt = 0
		rt.cooldownEndsAt = 0
		applyDoorState(player, false)
		IncomeService.pushState(player)
		return
	end
	-- Both ends come from the same synced clock as every check that reads them.
	local countdown = Appointment.countdown(seconds)
	rt.lockEndsAt = countdown.endsAt
	rt.cooldownEndsAt = countdown.endsAt + (cooldown or GameConfig.lock.cooldownSeconds)
	applyDoorState(player, true)
	d.Analytics.custom(player, AnalyticsEvents.Custom.LockActivated, seconds, nil)
	Mark.ok("lock", `{Format.clock(countdown.remaining())} remaining`)
	IncomeService.pushState(player)
	expiryThreads[player] = task.defer(expiryLoop, player, countdown.endsAt)
end

local function requestLock(player: Player)
	local d = requireDeps()
	local rt = GameState.runtime(player)
	if rt == nil or rt.plotIndex == 0 or not d.DataService.isLoaded(player) then
		return
	end
	-- Single clock: "locked" and "cooling down" both compare the synced clock to the stored
	-- end times; the expiry thread's existence is never consulted.
	local now = Appointment.syncedNow()
	if LockService.isLocked(player) then
		return
	end
	if rt.cooldownEndsAt > now then
		Remotes.Toast:FireClient(player, {
			text = `Lock recharging: {Format.clock(rt.cooldownEndsAt - now)}`,
			kind = "warning",
			seconds = 2,
			sound = "error",
		})
		return
	end
	local seconds = LockService.durationFor(player)
	setLock(player, seconds)
	Remotes.Toast:FireClient(player, {
		text = `Base locked for {Format.clock(seconds)}`,
		kind = "success",
		seconds = 2,
		sound = "lock_on",
	})
end

-- Admin hook: `/pfs lock <sec>` (0 clears the lock and the cooldown).
function LockService.setLockSeconds(player: Player, seconds: number)
	setLock(player, seconds, if seconds <= 0 then 0 else nil)
end

local function bindPrompt(index: number)
	local door = PlotService.door(index)
	if door == nil then
		return
	end
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "LockPrompt"
	prompt.ActionText = "Lock base"
	prompt.ObjectText = GameConfig.theme.baseNoun
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.GamepadKeyCode = Enum.KeyCode.ButtonX
	prompt.HoldDuration = 0.4
	prompt.MaxActivationDistance = 12
	prompt.RequiresLineOfSight = false
	prompt.Enabled = true
	prompt.Triggered:Connect(function(player: Player)
		local rt = GameState.runtime(player)
		if rt == nil or rt.plotIndex ~= index then
			return
		end
		requestLock(player)
	end)
	prompt.Parent = door
end

local function bindPlayer(player: Player)
	player.CharacterAdded:Connect(function(character: Model)
		-- PlotService assigns on PlayerAdded (connected earlier in Start order), so the
		-- runtime plot index is set by the time the first character spawns.
		task.defer(tagCharacter, player, character)
	end)
	if player.Character then
		task.defer(tagCharacter, player, player.Character)
	end
end

function LockService.Init(dependencies: Deps)
	deps = dependencies
	IncomeService.addStateProvider(function(player, state)
		state.lockDuration = LockService.durationFor(player)
	end)
end

function LockService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	setupGroups()
	for index = 1, GameConfig.game.serverSize do
		bindPrompt(index)
	end
	Remotes.Lock:OnServerEvent(function(player: Player)
		requestLock(player)
	end)
	Players.PlayerAdded:Connect(bindPlayer)
	for _, player in Players:GetPlayers() do
		bindPlayer(player)
	end
	Players.PlayerRemoving:Connect(function(player: Player)
		local thread = expiryThreads[player]
		if thread then
			task.cancel(thread)
			expiryThreads[player] = nil
		end
	end)
	d.Log.info(TAG, "started", { base = GameConfig.lock.baseSeconds })
end

return LockService
