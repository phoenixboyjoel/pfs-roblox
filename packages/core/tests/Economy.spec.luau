--!strict
local Harness = require("./_harness")
local Economy = require("../src/shared/Economy")

local eq, ok, near = Harness.eq, Harness.ok, Harness.near

return Harness.suite({
	{
		name = "CAP is 1e30",
		fn = function()
			eq(Economy.CAP, 1e30)
		end,
	},
	{
		name = "computeIncome = base * (mutation + sum traits) * rebirth * pass",
		fn = function()
			Economy.reset()
			-- Research example: Gold 1.25 + 5x trait = 6.25x
			near(Economy.computeIncome(100, 1.25, { 5 }, 1, 1), 625)
			-- Lava 6 + Bombardiro 4 = 10x
			near(Economy.computeIncome(10, 6, { 4 }, 1, 1), 100)
			-- rebirth and pass are multiplicative
			near(Economy.computeIncome(10, 1, {}, 2, 2), 40)
			-- nil traits / nil multipliers default sensibly
			near(Economy.computeIncome(10, 1, nil, nil, nil), 10)
			-- multiple traits sum
			near(Economy.computeIncome(1, 1.5, { 2.5, 3 }, 1, 1), 7)
		end,
	},
	{
		name = "computeIncome clamps to CAP and never goes negative",
		fn = function()
			Economy.reset()
			eq(Economy.computeIncome(1e29, 10, { 10 }, 10, 10), Economy.CAP)
			eq(Economy.computeIncome(-5, 1, {}, 1, 1), 0)
			eq(Economy.computeIncome(0 / 0, 1, {}, 1, 1), 0)
		end,
	},
	{
		name = "rebirthMultiplier default is 1 + 0.5n",
		fn = function()
			Economy.reset()
			near(Economy.rebirthMultiplier(0), 1)
			near(Economy.rebirthMultiplier(1), 1.5)
			near(Economy.rebirthMultiplier(10), 6)
			near(Economy.rebirthMultiplier(-3), 1, nil, "negative clamps to 0 rebirths")
			near(Economy.rebirthMultiplier(2.9), 2, nil, "floors fractional n")
		end,
	},
	{
		name = "rebirthMultiplier honors configure overrides and ladder",
		fn = function()
			Economy.reset()
			Economy.configure({ rebirthMultPerLevel = 0.2 })
			near(Economy.rebirthMultiplier(5), 2)
			Economy.configure({ rebirthMultTable = { 1, 2, 4 } })
			near(Economy.rebirthMultiplier(0), 1)
			near(Economy.rebirthMultiplier(2), 4)
			near(Economy.rebirthMultiplier(3), 4.2, nil, "continues slope past ladder")
			Economy.reset()
			near(Economy.rebirthMultiplier(5), 3.5)
		end,
	},
	{
		name = "rebirthCost is geometric base * growth^n",
		fn = function()
			Economy.reset()
			near(Economy.rebirthCost(0), 500_000)
			near(Economy.rebirthCost(1), 500_000 * 2.75)
			near(Economy.rebirthCost(2), 500_000 * 2.75 ^ 2, 1e-3)
			near(Economy.rebirthCost(-1), 500_000, nil, "negative n clamps to 0")
		end,
	},
	{
		name = "rebirthCost uses costTable then continues geometrically",
		fn = function()
			Economy.reset()
			Economy.configure({ costTable = { 500_000, 1_500_000, 12_500_000 }, rebirthGrowth = 2 })
			near(Economy.rebirthCost(0), 500_000)
			near(Economy.rebirthCost(1), 1_500_000)
			near(Economy.rebirthCost(2), 12_500_000)
			near(Economy.rebirthCost(3), 25_000_000)
			near(Economy.rebirthCost(4), 50_000_000)
			Economy.reset()
		end,
	},
	{
		name = "REFERENCE_LADDER matches the Steal a Brainrot R1..R19 table",
		fn = function()
			eq(#Economy.REFERENCE_LADDER, 19)
			eq(Economy.REFERENCE_LADDER[1], 500_000)
			eq(Economy.REFERENCE_LADDER[10], 125e9)
			eq(Economy.REFERENCE_LADDER[19], 30e15)
			for i = 2, #Economy.REFERENCE_LADDER do
				ok(
					Economy.REFERENCE_LADDER[i] > Economy.REFERENCE_LADDER[i - 1],
					"ladder is increasing"
				)
			end
		end,
	},
	{
		name = "canAfford",
		fn = function()
			ok(Economy.canAfford(100, 100))
			ok(Economy.canAfford(101, 100))
			ok(not Economy.canAfford(99, 100))
			ok(not Economy.canAfford(0 / 0, 1), "NaN balance never affords")
			ok(not Economy.canAfford(math.huge, 1), "inf balance is invalid")
		end,
	},
	{
		name = "clampCurrency",
		fn = function()
			eq(Economy.clampCurrency(-1), 0)
			eq(Economy.clampCurrency(5), 5)
			eq(Economy.clampCurrency(1e31), Economy.CAP)
			eq(Economy.clampCurrency(math.huge), Economy.CAP)
			eq(Economy.clampCurrency(0 / 0), 0)
			eq(Economy.clampCurrency("x"), 0)
		end,
	},
	{
		name = "offlineAccrual caps hours and applies efficiency",
		fn = function()
			Economy.reset()
			-- 10/sec for 1 hour at default 0.5 efficiency = 18,000
			near(Economy.offlineAccrual(10, 3600, 8), 18_000)
			-- capped at 8h even if away 24h
			near(Economy.offlineAccrual(10, 86_400, 8), 10 * 8 * 3600 * 0.5)
			-- explicit efficiency
			near(Economy.offlineAccrual(10, 3600, 8, 1), 36_000)
			near(Economy.offlineAccrual(10, 3600, 8, 0), 0)
			-- negative time away is zero
			eq(Economy.offlineAccrual(10, -5, 8), 0)
			-- configure changes the default efficiency
			Economy.configure({ offlineEfficiency = 0.25 })
			near(Economy.offlineAccrual(10, 3600, 8), 9_000)
			Economy.reset()
		end,
	},
	{
		name = "discounted floors and clamps",
		fn = function()
			eq(Economy.discounted(100, 0.1), 90)
			eq(Economy.discounted(100, nil), 100)
			eq(Economy.discounted(100, 2), 0)
			eq(Economy.discounted(99, 0.333), 66)
		end,
	},
	{
		name = "getConfig returns a copy",
		fn = function()
			Economy.reset()
			local cfg = Economy.getConfig()
			cfg.rebirthGrowth = 999
			near(Economy.rebirthCost(1), 500_000 * 2.75)
		end,
	},
	{
		name = "orderedValue floors and clamps to 2^53 - 1",
		fn = function()
			eq(Economy.orderedValue(12.9), 12)
			eq(Economy.orderedValue(1e30), 2 ^ 53 - 1)
			eq(Economy.orderedValue(math.huge), 2 ^ 53 - 1)
			eq(Economy.orderedValue(-5), 0)
			eq(Economy.orderedValue(0 / 0), 0)
			eq(Economy.orderedValue(2.5, 10), 25)
		end,
	},
})
