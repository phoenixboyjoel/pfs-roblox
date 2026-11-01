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
})
