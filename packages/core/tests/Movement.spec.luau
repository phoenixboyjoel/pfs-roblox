--!strict
local Harness = require("./_harness")
local Movement = require("../src/shared/Movement")

type Sample = Movement.Sample

-- Ring of `n` samples at 10 Hz moving `speed` studs/s along +X, ending at t = 10.
local function line(n: number, speed: number): { Sample }
	local ring: { Sample } = {}
	for i = 1, n do
		local t = 10 - (n - i) * 0.1
		table.insert(ring, { x = speed * t, y = 3, z = 0, t = t })
	end
	return ring
end

-- Carrier limit in the template: 16 × carrySpeedMult 0.6 × carrierTolerance 1.2.
local CARRY_MAX = 16 * 0.6 * 1.2

-- Feeds `positions` (x along +X, one per 10 Hz tick from t = 0.1) through Movement.push into a
-- 10-sample ring and sustainedExceeded. `seed` (optional) is the first sample at t = 0, as
-- TheftService seeds the carry ring with the pad position at steal time. Returns the tick index
-- that tripped (nil if never) and the peak speed.
local function simulate(positions: { number }, maxSpeed: number, seed: number?): (number?, number)
	local ring: { Sample } = {}
	if seed ~= nil then
		Movement.push(ring, { x = seed, y = 3, z = 0, t = 0 }, 10)
	end
	local streak, peak = 0, 0
	for i, x in positions do
		Movement.push(ring, { x = x, y = 3, z = 0, t = i * 0.1 }, 10)
		local tripped, nextStreak, speed = Movement.sustainedExceeded(ring, maxSpeed, streak)
		streak = nextStreak
		peak = math.max(peak, speed)
		if tripped then
			return i, peak
		end
	end
	return nil, peak
end

-- Server-seen positions of an honest carrier at `speed` whose replication stalls for
-- `stall` seconds starting at `stallAt` (server keeps the last position, then catches up).
local function stalledWalk(speed: number, stallAt: number, stall: number, total: number): { number }
	local out: { number } = {}
	local ticks = math.floor(total * 10 + 0.5)
	local stallTicks = math.floor(stall * 10 + 0.5)
	local startTick = math.floor(stallAt * 10 + 0.5)
	for i = 1, ticks do
		local t = i * 0.1
		if i > startTick and i <= startTick + stallTicks then
			table.insert(out, speed * startTick * 0.1)
		else
			table.insert(out, speed * t)
		end
	end
	return out
end

return Harness.suite({
	{
		name = "walking speed is not exceeded",
		fn = function()
			local exceeded, speed = Movement.speedExceeded(line(10, 16), 24)
			Harness.eq(exceeded, false)
			Harness.near(speed, 16, 1e-6)
		end,
	},
	{
		name = "speed hack is caught",
		fn = function()
			local exceeded, speed = Movement.speedExceeded(line(10, 100), 24)
			Harness.ok(exceeded)
			Harness.near(speed, 100, 1e-6)
		end,
	},
	{
		name = "short rings are never judged",
		fn = function()
			Harness.eq((Movement.speedExceeded(line(2, 500), 24)), false)
			Harness.eq((Movement.speedExceeded({}, 24)), false)
		end,
	},
	{
		name = "vertical motion (falling) is ignored",
		fn = function()
			local ring: { Sample } = {}
			for i = 1, 10 do
				table.insert(ring, { x = 0, y = 200 - i * 30, z = 0, t = i * 0.1 })
			end
			Harness.eq((Movement.speedExceeded(ring, 24)), false)
		end,
	},
	{
		name = "replication burst does not inflate path speed",
		fn = function()
			-- 16 studs/s, but positions arrive in a lump: three identical samples then a jump.
			local ring: { Sample } = {
				{ x = 0, y = 0, z = 0, t = 0 },
				{ x = 0, y = 0, z = 0, t = 0.1 },
				{ x = 0, y = 0, z = 0, t = 0.2 },
				{ x = 4.8, y = 0, z = 0, t = 0.3 },
			}
			local exceeded, speed = Movement.speedExceeded(ring, 24)
			Harness.eq(exceeded, false)
			Harness.near(speed, 16, 1e-6)
		end,
	},
	{
		name = "teleport there and back counts both legs",
		fn = function()
			local ring: { Sample } = {
				{ x = 0, y = 0, z = 0, t = 0 },
				{ x = 0, y = 0, z = 0, t = 0.1 },
				{ x = 80, y = 0, z = 0, t = 0.2 },
				{ x = 0, y = 0, z = 0, t = 0.3 },
			}
			Harness.ok((Movement.speedExceeded(ring, 24)))
		end,
	},
	{
		name = "push caps the ring",
		fn = function()
			local ring: { Sample } = {}
			for i = 1, 15 do
				Movement.push(ring, { x = i, y = 0, z = 0, t = i }, 10)
			end
			Harness.eq(#ring, 10)
			Harness.eq(ring[1].x, 6)
		end,
	},
	{
		name = "withinHistory accepts a walk-up",
		fn = function()
			-- Walked toward the pad at x=0 at 16 studs/s, now 8 studs away.
			local ring: { Sample } = {}
			for i = 0, 5 do
				table.insert(
					ring,
					{ x = 8 + 16 * (0.5 - i * 0.1), y = 0, z = 0, t = 9.5 + i * 0.1 }
				)
			end
			local current = { x = 8, y = 0, z = 0, t = 10 }
			Harness.ok(
				Movement.withinHistory(ring, 10, current, { x = 0, y = 0, z = 0 }, 16, 24, 0.5)
			)
		end,
	},
	{
		name = "withinHistory rejects a one-frame teleport",
		fn = function()
			local ring: { Sample } = {
				{ x = 200, y = 0, z = 0, t = 9.8 },
				{ x = 200, y = 0, z = 0, t = 9.9 },
			}
			local current = { x = 2, y = 0, z = 0, t = 10 }
			Harness.eq(
				Movement.withinHistory(ring, 10, current, { x = 0, y = 0, z = 0 }, 16, 24, 0.5),
				false
			)
		end,
	},
	{
		name = "withinHistory rejects when current is out of range",
		fn = function()
			Harness.eq(
				Movement.withinHistory(
					{},
					10,
					{ x = 30, y = 0, z = 0, t = 10 },
					{ x = 0, y = 0, z = 0 },
					16,
					24,
					0.5
				),
				false
			)
		end,
	},
	{
		name = "withinHistory ignores samples older than the window",
		fn = function()
			local ring: { Sample } = { { x = 500, y = 0, z = 0, t = 1 } }
			Harness.ok(
				Movement.withinHistory(
					ring,
					10,
					{ x = 1, y = 0, z = 0, t = 10 },
					{ x = 0, y = 0, z = 0 },
					16,
					24,
					0.5
				)
			)
		end,
	},
	{
		name = "steal then jump home next frame is caught (seeded carry ring)",
		fn = function()
			-- Verifier probe: Steal at the pad (x = 0), teleport 200 studs home on the next frame
			-- and stay there. The pad seed makes the jump part of the first judged window.
			local home: { number } = {}
			for _ = 1, 10 do
				table.insert(home, 200)
			end
			local tick = simulate(home, CARRY_MAX, 0)
			Harness.ok(tick ~= nil and tick <= 3, "tripped within 0.3 s")
			-- Without the seed the ring only ever holds home samples: the probe's blind spot.
			Harness.eq((simulate(home, CARRY_MAX)), nil)
		end,
	},
	{
		name = "deliver minimum travel time rejects the jump and accepts a real run",
		fn = function()
			local pad = { x = 0, y = 3, z = 0 }
			local floor = { x = 200, y = 0, z = 0 }
			local slack = 40 + 10 + 6
			Harness.eq(Movement.reachable(pad, floor, 0.6, CARRY_MAX, slack), false)
			Harness.ok(Movement.reachable(pad, floor, (200 - slack) / 9.6, CARRY_MAX, slack))
			Harness.ok(Movement.reachable(pad, floor, 0, CARRY_MAX, 250))
		end,
	},
	{
		name = "honest replication stalls up to 1.0 s are not flagged",
		fn = function()
			for _, stall in { 0.2, 0.3, 0.5, 1.0 } do
				local tick, peak = simulate(stalledWalk(9.6, 2, stall, 5), CARRY_MAX)
				Harness.eq(tick, nil, `stall {stall} s (peak {peak})`)
			end
		end,
	},
	{
		name = "step-teleport is still flagged",
		fn = function()
			local steps: { number } = {}
			for i = 1, 20 do
				table.insert(steps, i * 5) -- 5 studs per tick = 50 studs/s
			end
			local tick = simulate(steps, CARRY_MAX)
			Harness.ok(tick ~= nil and tick <= 4, "tripped")
		end,
	},
	{
		name = "faked stalls (stand still 1 s, jump 20) are still flagged",
		fn = function()
			local xs: { number } = {}
			local x = 0
			for _ = 1, 4 do
				for _ = 1, 10 do
					table.insert(xs, x)
				end
				x += 20
				table.insert(xs, x)
			end
			Harness.ok((simulate(xs, CARRY_MAX)) ~= nil)
		end,
	},
	{
		name = "one over-limit window does not trip; two consecutive do",
		fn = function()
			local ring: { Sample } = {
				{ x = 0, y = 0, z = 0, t = 0 },
				{ x = 0.5, y = 0, z = 0, t = 0.1 },
				{ x = 20, y = 0, z = 0, t = 0.2 },
			}
			local tripped, streak = Movement.sustainedExceeded(ring, CARRY_MAX, 0)
			Harness.eq(tripped, false)
			Harness.eq(streak, 1)
			tripped, streak = Movement.sustainedExceeded(ring, CARRY_MAX, streak)
			Harness.ok(tripped)
			-- A judged window under the limit resets the streak; an unjudged one keeps it.
			local _, reset = Movement.sustainedExceeded(line(10, 1), CARRY_MAX, 1)
			Harness.eq(reset, 0)
			local _, kept = Movement.sustainedExceeded(line(2, 500), CARRY_MAX, 1)
			Harness.eq(kept, 1)
		end,
	},
	{
		name = "touching uses XZ radius plus a vertical allowance (hovering carrier is tagged)",
		fn = function()
			local owner = { x = 0, y = 3, z = 0 }
			Harness.ok(Movement.touching({ x = 3, y = 10, z = 0 }, owner, 4.5, 8))
			Harness.eq(Movement.touching({ x = 3, y = 12, z = 0 }, owner, 4.5, 8), false)
			Harness.eq(Movement.touching({ x = 5, y = 3, z = 0 }, owner, 4.5, 8), false)
		end,
	},
	{
		name = "hoverCheck drops sustained hovering but not a jump",
		fn = function()
			-- Jump: 1 tick at 13 studs, then back down.
			local tripped, since = Movement.hoverCheck(nil, 13, 1.0, 12, 1)
			Harness.eq(tripped, false)
			tripped, since = Movement.hoverCheck(since, 3, 1.1, 12, 1)
			Harness.eq(tripped, false)
			Harness.eq(since, nil)
			-- Hover at 14 studs for 1.2 s.
			since = nil
			local t = 0
			local hit = false
			while t <= 1.2 + 1e-9 do
				tripped, since = Movement.hoverCheck(since, 14, t, 12, 1)
				hit = hit or tripped
				t += 0.1
			end
			Harness.ok(hit)
		end,
	},
	{
		name = "push stamps since across a stationary run",
		fn = function()
			local ring: { Sample } = {}
			Movement.push(ring, { x = 1, y = 0, z = 0, t = 1 }, 10)
			Movement.push(ring, { x = 1, y = 5, z = 0, t = 1.1 }, 10)
			Movement.push(ring, { x = 2, y = 0, z = 0, t = 1.2 }, 10)
			Harness.eq(ring[2].since, 1)
			Harness.eq(ring[3].since, 1.2)
		end,
	},
})
