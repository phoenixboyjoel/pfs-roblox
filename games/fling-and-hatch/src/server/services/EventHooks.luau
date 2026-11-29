--!strict
-- EventHooks: LiveOps glue. Registers the template's event-only mutation tiers, schedules the
-- weekly "admin abuse" window the research calls for (Saturday 2 PM ET, before the 3 PM
-- update) from GameConfig.liveOps.adminAbuse, which is stated in UTC (see the DST note there),
-- and turns every LiveOps state change into a Toast broadcast + an income recompute (because
-- LiveOps.income() multiplies every placed item).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Mutations = require(Shared.Mutations)
local Appointment = require(Shared.Appointment)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)

local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local IncomeService = require(script.Parent.IncomeService)

local EventHooks = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	LiveOps: typeof(require(ServerScriptService.PFS.Server.LiveOps)),
}

local TAG = "EventHooks"

local deps: Deps? = nil
local started = false
local wasActive: { [string]: boolean } = {}

-- Unix time of the next admin-abuse window start strictly after `now` (UTC, no DST logic:
-- the GameConfig hour is moved twice a year; see GameConfig.liveOps).
local function nextAdminAbuseWindow(now: number): number
	local cfg = GameConfig.liveOps.adminAbuse
	return Appointment.nextWeeklyUtc(now, cfg.weekdayUtc, cfg.startHourUtc)
end

local function scheduleAdminAbuse()
	local d = deps :: Deps
	local startsAt = nextAdminAbuseWindow(os.time())
	local seconds = GameConfig.liveOps.adminAbuse.durationMinutes * 60
	d.LiveOps.schedule({
		name = "AdminAbuse",
		startsAt = startsAt,
		endsAt = startsAt + seconds,
		luckBoost = 2,
		incomeBoost = 1.5,
		mutationBoost = { Lava = 0.08, Galaxy = 0.03 },
		banner = "ADMIN ABUSE HOUR: 2x luck, event mutations rolling!",
		durationSeconds = seconds,
	})
end

function EventHooks.Init(dependencies: Deps)
	deps = dependencies
	Mutations.registerEvent("Lava", Mutations.REFERENCE_EVENT_TIERS.Lava, { 255, 90, 30 })
	Mutations.registerEvent("Galaxy", Mutations.REFERENCE_EVENT_TIERS.Galaxy, { 120, 80, 255 })
	-- Manual admin events (`/pfs event LuckRush on 600`).
	dependencies.LiveOps.schedule({
		name = "LuckRush",
		startsAt = 0,
		endsAt = 0,
		luckBoost = 3,
		banner = "LUCK RUSH: boosted luck on every fling!",
		durationSeconds = 600,
	})
	dependencies.LiveOps.schedule({
		name = "DoubleIncome",
		startsAt = 0,
		endsAt = 0,
		incomeBoost = 2,
		banner = "DOUBLE INCOME is live!",
		durationSeconds = 900,
	})
	scheduleAdminAbuse()
end

function EventHooks.Start()
	if started then
		return
	end
	started = true
	local d = deps :: Deps
	d.LiveOps.onChanged(function(active)
		local nowActive: { [string]: boolean } = {}
		for _, event in active do
			nowActive[event.name] = true
			if not wasActive[event.name] and event.banner then
				Remotes.Toast:FireAllClients({
					text = event.banner,
					kind = "warning",
					seconds = 6,
					sound = "restock",
				})
			end
		end
		for name in wasActive do
			if not nowActive[name] then
				Remotes.Toast:FireAllClients({
					text = `{name} has ended.`,
					kind = "info",
					seconds = 3,
				})
				if name == "AdminAbuse" then
					scheduleAdminAbuse()
				end
			end
		end
		wasActive = nowActive
		for _, player in Players:GetPlayers() do
			IncomeService.recompute(player)
			IncomeService.pushState(player)
		end
	end)
	d.Log.info(TAG, "started", { events = d.LiveOps.names() })
end

return EventHooks
