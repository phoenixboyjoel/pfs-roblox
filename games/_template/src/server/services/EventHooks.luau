--!strict
-- EventHooks: LiveOps glue. Registers the template's event-only mutation tiers, schedules the
-- weekly "admin abuse" window the research calls for (Saturday 2–3 PM ET, before the 3 PM
-- update), and turns every LiveOps state change into a Toast broadcast + an income recompute
-- (because LiveOps.income() multiplies every placed item).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Mutations = require(Shared.Mutations)

local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local IncomeService = require(script.Parent.IncomeService)

local EventHooks = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	LiveOps: typeof(require(ServerScriptService.PFS.Server.LiveOps)),
}

local TAG = "EventHooks"
-- Saturday 14:00–15:00 America/New_York expressed as UTC (EDT = UTC-4, so 18:00–19:00 UTC).
-- The window recurs: EventHooks re-schedules the next occurrence after each one ends.
local WEEK = 7 * 24 * 3600
local SAT_1400_ET_UTC_OFFSET = 18 * 3600

local deps: Deps? = nil
local started = false
local wasActive: { [string]: boolean } = {}

-- Unix time of the next Saturday 18:00 UTC strictly after `now`.
local function nextSaturdayWindow(now: number): number
	-- Unix epoch (Thu 1970-01-01) -> Saturday is day index 2 within the 7-day cycle from epoch.
	local dayIndexEpoch = 2
	local daysSinceEpoch = now // 86400
	local cycle = (daysSinceEpoch - dayIndexEpoch) % 7
	local saturday = (daysSinceEpoch - cycle) * 86400 + SAT_1400_ET_UTC_OFFSET
	if saturday <= now then
		saturday += WEEK
	end
	return saturday
end

local function scheduleAdminAbuse()
	local d = deps :: Deps
	local startsAt = nextSaturdayWindow(os.time())
	d.LiveOps.schedule({
		name = "AdminAbuse",
		startsAt = startsAt,
		endsAt = startsAt + 3600,
		luckBoost = 2,
		incomeBoost = 1.5,
		mutationBoost = { Lava = 0.08, Galaxy = 0.03 },
		banner = "ADMIN ABUSE HOUR: 2x luck, event mutations rolling!",
		durationSeconds = 3600,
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
		banner = "LUCK RUSH: triple luck on the belt!",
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
