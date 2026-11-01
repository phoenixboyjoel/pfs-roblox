--!strict
local Harness = require("./_harness")
local TheftRules = require("../src/shared/TheftRules")

return Harness.suite({
	{
		name = "newbieTake is a capped fraction",
		fn = function()
			Harness.eq(TheftRules.newbieTake(1000, 0.05, 500), 50)
			Harness.eq(TheftRules.newbieTake(1e9, 0.05, 500), 500)
			Harness.eq(TheftRules.newbieTake(19, 0.05, 500), 0)
		end,
	},
	{
		name = "newbieTake rejects bad input",
		fn = function()
			Harness.eq(TheftRules.newbieTake(0, 0.05, 500), 0)
			Harness.eq(TheftRules.newbieTake(-10, 0.05, 500), 0)
			Harness.eq(TheftRules.newbieTake(0 / 0, 0.05, 500), 0)
			Harness.eq(TheftRules.newbieTake(1000, 0 / 0, 500), 0)
			Harness.eq(TheftRules.newbieTake(1000, 5, 1e9), 1000)
		end,
	},
	{
		name = "three capped grabs leave most of a newbie's cash",
		fn = function()
			-- The 3/24h cap and the flat ceiling together bound the loss to 3 * maxTake.
			local cash = 100000
			for _ = 1, 3 do
				cash -= TheftRules.newbieTake(cash, 0.05, 500)
			end
			Harness.eq(cash, 98500)
		end,
	},
	{
		name = "cooldownLeft",
		fn = function()
			Harness.eq(TheftRules.cooldownLeft(nil, 100, 60), 0)
			Harness.eq(TheftRules.cooldownLeft(0, 100, 60), 0)
			Harness.eq(TheftRules.cooldownLeft(90, 100, 60), 50)
			Harness.eq(TheftRules.cooldownLeft(10, 100, 60), 0)
		end,
	},
	{
		name = "median odd/even/empty and does not mutate",
		fn = function()
			local values = { 5, 1, 3 }
			Harness.eq(TheftRules.median(values), 3)
			Harness.eq(values[1], 5)
			Harness.eq(TheftRules.median({ 4, 1, 3, 2 }), 2.5)
			Harness.eq(TheftRules.median({}), 0)
		end,
	},
	{
		name = "underdog needs two players and < ratio x median",
		fn = function()
			Harness.eq(TheftRules.isUnderdog(1, { 1 }, 0.25), false)
			-- two players: median = (100 + 10000) / 2 = 5050; 25 % = 1262.5
			Harness.ok(TheftRules.isUnderdog(100, { 100, 10000 }, 0.25))
			Harness.eq(TheftRules.isUnderdog(2000, { 2000, 10000 }, 0.25), false)
			Harness.ok(TheftRules.isUnderdog(10, { 10, 500, 600, 700 }, 0.25))
		end,
	},
	{
		name = "recentCount windows the log",
		fn = function()
			Harness.eq(TheftRules.recentCount({ 1, 50, 99 }, 100, 60), 2)
			Harness.eq(TheftRules.recentCount({}, 100, 60), 0)
		end,
	},
})
