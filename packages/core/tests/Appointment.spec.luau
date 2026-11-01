--!strict
local Harness = require("./_harness")
local Appointment = require("../src/shared/Appointment")

local eq, ok, near = Harness.eq, Harness.ok, Harness.near

return Harness.suite({
	{
		name = "phaseAt / remainingAt / indexAt with epoch 0",
		fn = function()
			near(Appointment.phaseAt(0, 300), 0)
			near(Appointment.remainingAt(0, 300), 300)
			near(Appointment.phaseAt(299, 300), 299)
			near(Appointment.remainingAt(299, 300), 1)
			near(Appointment.phaseAt(300, 300), 0)
			near(Appointment.phaseAt(1_700_000_123, 300), 1_700_000_123 % 300)
			eq(Appointment.indexAt(0, 300), 0)
			eq(Appointment.indexAt(299.99, 300), 0)
			eq(Appointment.indexAt(300, 300), 1)
			eq(Appointment.indexAt(1_700_000_123, 300), math.floor(1_700_000_123 / 300))
		end,
	},
	{
		name = "custom epoch shifts the boundary",
		fn = function()
			near(Appointment.phaseAt(100, 300, 100), 0)
			near(Appointment.remainingAt(100, 300, 100), 300)
			near(Appointment.phaseAt(250, 300, 100), 150)
			eq(Appointment.indexAt(399, 300, 100), 0)
			eq(Appointment.indexAt(400, 300, 100), 1)
			-- time before epoch still well-defined
			near(Appointment.phaseAt(50, 300, 100), 250)
			eq(Appointment.indexAt(50, 300, 100), -1)
		end,
	},
	{
		name = "every server computes the same boundary for the same now",
		fn = function()
			-- Simulate three servers reading synced time with a few ms of skew
			local base = 1_762_000_000.4
			local a = Appointment.nextBoundaryAt(base, 300)
			local b = Appointment.nextBoundaryAt(base + 0.02, 300)
			local c = Appointment.nextBoundaryAt(base - 0.03, 300)
			near(a, b)
			near(a, c)
			near(a % 300, 0, 1e-6, "boundary lands on a multiple of the period")
		end,
	},
	{
		name = "progressAt in [0, 1)",
		fn = function()
			near(Appointment.progressAt(0, 300), 0)
			near(Appointment.progressAt(150, 300), 0.5)
			ok(Appointment.progressAt(299.999, 300) < 1)
		end,
	},
	{
		name = "invalid period errors",
		fn = function()
			ok(not pcall(Appointment.phaseAt, 10, 0))
			ok(not pcall(Appointment.phaseAt, 10, -5))
			ok(not pcall(Appointment.new, "bad", 0))
		end,
	},
	{
		name = "remainingUntil never negative",
		fn = function()
			near(Appointment.remainingUntil(100, 90), 10)
			near(Appointment.remainingUntil(100, 100), 0)
			near(Appointment.remainingUntil(100, 150), 0)
		end,
	},
	{
		name = "countdown with explicit now: remaining / extend / isDone / reset",
		fn = function()
			local cd = Appointment.countdown(60, 1000)
			near(cd.endsAt, 1060)
			near(cd.remaining(1000), 60)
			near(cd.remaining(1030), 30)
			ok(not cd.isDone(1059))
			ok(cd.isDone(1060))
			near(cd.remaining(1100), 0)
			-- VIP +10s
			near(cd.extend(10), 1070)
			near(cd.remaining(1060), 10)
			cd.extend(-30)
			ok(cd.isDone(1041))
			near(cd.reset(5, 2000), 2005)
			near(cd.remaining(2000), 5)
			-- negative seconds clamps
			local zero = Appointment.countdown(-5, 10)
			near(zero.endsAt, 10)
			ok(zero.isDone(10))
		end,
	},
	{
		name = "fromEndsAt wraps a replicated number",
		fn = function()
			local cd = Appointment.fromEndsAt(500)
			near(cd.endsAt, 500)
			near(cd.remaining(480), 20)
			ok(cd.isDone(500))
		end,
	},
	{
		name = "instances use injected clock; onTick fires once per boundary, never double-fires",
		fn = function()
			Appointment.reset()
			local now = 1000
			Appointment.setClock(function()
				return now
			end)
			local restock = Appointment.new("Restock", 300)
			near(restock:remaining(), 200)
			near(restock:phase(), 100)
			eq(restock:index(), 3)
			near(restock:endsAt(), 1200)

			local fired: { number } = {}
			local skippedSeen = -1
			local disconnect = restock:onTick(function(index, skipped)
				table.insert(fired, index)
				skippedSeen = skipped
			end)
			-- no retroactive fire
			Appointment.step()
			eq(#fired, 0)
			-- still inside the same period
			now = 1199.9
			Appointment.step()
			eq(#fired, 0)
			-- cross the boundary
			now = 1200
			Appointment.step()
			eq(#fired, 1)
			eq(fired[1], 4)
			eq(skippedSeen, 0)
			-- repeated steps in the same period do not re-fire
			Appointment.step()
			now = 1350
			Appointment.step()
			eq(#fired, 1)
			-- jumping two boundaries fires once with skipped = 1
			now = 1800
			Appointment.step()
			eq(#fired, 2)
			eq(fired[2], 6)
			eq(skippedSeen, 1)
			-- disconnect stops firing
			disconnect()
			now = 2100
			Appointment.step()
			eq(#fired, 2)
			Appointment.reset()
		end,
	},
	{
		name = "new returns the same instance by name; destroy removes it",
		fn = function()
			Appointment.reset()
			Appointment.setClock(function()
				return 0
			end)
			local a = Appointment.new("Nest", 120)
			local b = Appointment.new("Nest", 120)
			ok(a == b)
			ok(Appointment.get("Nest") == a)
			a:destroy()
			eq(Appointment.get("Nest"), nil)
			local c = Appointment.new("Nest", 120)
			ok(c ~= a)
			ok(not pcall(function()
				a:onTick(function() end)
			end))
			Appointment.reset()
		end,
	},
	{
		name = "syncedNow uses the injected clock",
		fn = function()
			Appointment.setClock(function()
				return 42
			end)
			near(Appointment.syncedNow(), 42)
			local cd = Appointment.countdown(8)
			near(cd.endsAt, 50)
			near(cd.remaining(), 8)
			Appointment.reset()
		end,
	},
	{
		name = "nextWeeklyUtc finds the next Saturday 19:00 UTC",
		fn = function()
			-- 2026-11-01 00:00:00 UTC is a Sunday (1793491200).
			local sunday = 1793491200
			local sat = Appointment.nextWeeklyUtc(sunday, 6, 19)
			Harness.eq(sat, sunday + 6 * 86400 + 19 * 3600)
			-- exactly at the window start -> next week
			Harness.eq(Appointment.nextWeeklyUtc(sat, 6, 19), sat + 7 * 86400)
			-- one second before -> same window
			Harness.eq(Appointment.nextWeeklyUtc(sat - 1, 6, 19), sat)
			-- same weekday, later hour already passed today
			Harness.eq(Appointment.nextWeeklyUtc(sat + 3600, 6, 19), sat + 7 * 86400)
			-- Thursday epoch sanity: next Thursday 00:00 after epoch is +7 days
			Harness.eq(Appointment.nextWeeklyUtc(0, 4, 0), 7 * 86400)
			Harness.eq(Appointment.nextWeeklyUtc(0, 6, 0, 30), 2 * 86400 + 1800)
		end,
	},
})
