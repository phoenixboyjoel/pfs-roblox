--!strict
local Harness = require("../../../packages/core/tests/_harness")
local SpinRules = require("../src/shared/SpinRules")

local eq, ok, near = Harness.eq, Harness.ok, Harness.near

local PRIZES: { SpinRules.Prize } = {
	{ weight = 30, coins = 50 },
	{ weight = 15, coins = 100 },
	{ weight = 20, coins = 150 },
	{ weight = 12, coins = 250 },
	{ weight = 10, coins = 400 },
	{ weight = 8, coins = 600 },
	{ weight = 4, coins = 1500 },
	{ weight = 1, coins = 5000 },
}

return Harness.suite({
	{
		name = "odds sum to 100 and follow the weights",
		fn = function()
			local odds = SpinRules.odds(PRIZES)
			local sum = 0
			for _, p in odds do
				sum += p
			end
			near(sum, 100, 1e-9)
			near(odds[1], 30, 1e-9)
			near(odds[8], 1, 1e-9)
		end,
	},
	{
		name = "pick covers every slice and respects the boundaries",
		fn = function()
			eq(SpinRules.pick(PRIZES, 0), 1)
			eq(SpinRules.pick(PRIZES, 0.2999), 1)
			eq(SpinRules.pick(PRIZES, 0.30), 2)
			eq(SpinRules.pick(PRIZES, 0.9899), 7)
			eq(SpinRules.pick(PRIZES, 0.99), 8)
			eq(SpinRules.pick(PRIZES, 0.999999), 8)
			eq(SpinRules.pick(PRIZES, 1), 8, "a roll of exactly 1 still lands on a slice")
			eq(SpinRules.pick(PRIZES, -1), 1)
		end,
	},
	{
		name = "a large sample of picks matches the displayed odds",
		fn = function()
			local counts = table.create(#PRIZES, 0)
			local n = 200000
			for i = 0, n - 1 do
				local index = SpinRules.pick(PRIZES, (i + 0.5) / n)
				counts[index] += 1
			end
			for index, percent in SpinRules.odds(PRIZES) do
				near(counts[index] / n * 100, percent, 0.01, `slice {index}`)
			end
		end,
	},
	{
		name = "free spin first, then banked, then nothing",
		fn = function()
			eq(SpinRules.available({ freeAt = 0, spins = 0 }, 100), "free")
			eq(SpinRules.available({ freeAt = 100, spins = 0 }, 100), "free")
			eq(SpinRules.available({ freeAt = 101, spins = 2 }, 100), "banked")
			eq(SpinRules.available({ freeAt = 101, spins = 0 }, 100), nil)
			eq(SpinRules.nextFreeAt(1000, 24), 1000 + 86400)
			eq(SpinRules.nextFreeAt(1000, 0.5), 1000 + 1800)
		end,
	},
	{
		name = "the wheel stops on the slice the server picked",
		fn = function()
			for index = 1, 8 do
				for _, from in { 0, 17, 200, 359.5, 725 } do
					for _, offset in { -0.5, 0, 0.5 } do
						local to = SpinRules.stopAngle(from, index, 8, 5, offset)
						ok(to >= from + 360 * 5, "turns forward at least the full turns")
						ok(to < from + 360 * 6 + 1e-6, "and less than one more")
						eq(SpinRules.sliceAt(to, 8), index, `from {from} offset {offset}`)
					end
				end
			end
		end,
	},
	{
		name = "ease starts at 0, ends at 1 and never goes backwards",
		fn = function()
			eq(SpinRules.ease(0), 0)
			eq(SpinRules.ease(1), 1)
			eq(SpinRules.ease(2), 1)
			local last = 0
			for i = 1, 100 do
				local v = SpinRules.ease(i / 100)
				ok(v >= last)
				last = v
			end
		end,
	},
	{
		name = "text helpers",
		fn = function()
			eq(SpinRules.percentText(30), "30%")
			eq(SpinRules.percentText(12.4), "12%")
			eq(SpinRules.percentText(4), "4%")
			eq(SpinRules.percentText(0.5), "0.5%")
			eq(SpinRules.timeText(0), "now")
			eq(SpinRules.timeText(65), "1m 05s")
			eq(SpinRules.timeText(3 * 3600 + 12 * 60), "3h 12m")
		end,
	},
	{
		name = "validate catches a bad table and passes a good one",
		fn = function()
			eq(#SpinRules.validate(PRIZES, 8), 0)
			ok(#SpinRules.validate({ { weight = 1, coins = 10 } }, 8) > 0)
			ok(#SpinRules.validate({ { weight = 0, coins = 10 } }, 1) > 0)
			ok(#SpinRules.validate({ { weight = 1, coins = 0.5 } }, 1) > 0)
		end,
	},
})
