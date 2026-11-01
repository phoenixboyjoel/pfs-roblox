--!strict
local Harness = require("./_harness")
local Format = require("../src/shared/Format")

return Harness.suite({
	{
		name = "abbrev below 1000 is a plain integer",
		fn = function()
			Harness.eq(Format.abbrev(0), "0")
			Harness.eq(Format.abbrev(999), "999")
			Harness.eq(Format.abbrev(42.9), "42")
		end,
	},
	{
		name = "abbrev K/M/B/T with one decimal and trimmed zeros",
		fn = function()
			Harness.eq(Format.abbrev(1234), "1.2K")
			Harness.eq(Format.abbrev(2000), "2K")
			Harness.eq(Format.abbrev(1.5e6), "1.5M")
			Harness.eq(Format.abbrev(3.4e9), "3.4B")
			Harness.eq(Format.abbrev(5.6e12), "5.6T")
		end,
	},
	{
		name = "abbrev never rounds up past the real value",
		fn = function()
			Harness.eq(Format.abbrev(999950), "999.9K")
			Harness.eq(Format.abbrev(1999), "1.9K")
		end,
	},
	{
		name = "abbrev reaches Qa..Dc and beyond",
		fn = function()
			Harness.eq(Format.abbrev(1e15), "1Qa")
			Harness.eq(Format.abbrev(1e18), "1Qi")
			Harness.eq(Format.abbrev(1e21), "1Sx")
			Harness.eq(Format.abbrev(1e24), "1Sp")
			Harness.eq(Format.abbrev(1e27), "1Oc")
			Harness.eq(Format.abbrev(1e30), "1No")
			Harness.eq(Format.abbrev(1e33), "1Dc")
			Harness.eq(Format.abbrev(1e66), "1.00e+66")
		end,
	},
	{
		name = "abbrev custom decimals, negatives and non-finite",
		fn = function()
			Harness.eq(Format.abbrev(1.5e6, 2), "1.5M")
			Harness.eq(Format.abbrev(123456789, 2), "123.45M")
			Harness.eq(Format.abbrev(123456, 0), "123K")
			Harness.eq(Format.abbrev(-1500), "-1.5K")
			Harness.eq(Format.abbrev(0 / 0), "0")
			Harness.eq(Format.abbrev(math.huge), "inf")
		end,
	},
	{
		name = "clock mm:ss and h:mm:ss",
		fn = function()
			Harness.eq(Format.clock(0), "00:00")
			Harness.eq(Format.clock(75), "01:15")
			Harness.eq(Format.clock(599.9), "09:59")
			Harness.eq(Format.clock(3600), "1:00:00")
			Harness.eq(Format.clock(3725), "1:02:05")
			Harness.eq(Format.clock(-5), "00:00")
		end,
	},
	{
		name = "duration",
		fn = function()
			Harness.eq(Format.duration(0), "0s")
			Harness.eq(Format.duration(59), "59s")
			Harness.eq(Format.duration(61), "1m 1s")
			Harness.eq(Format.duration(3725), "1h 2m")
			Harness.eq(Format.duration(90000), "1d 1h")
		end,
	},
	{
		name = "percent",
		fn = function()
			Harness.eq(Format.percent(0.125), "13%")
			Harness.eq(Format.percent(0.125, 1), "12.5%")
			Harness.eq(Format.percent(1), "100%")
			Harness.eq(Format.percent(0.5, 2), "50%")
			Harness.eq(Format.percent(0 / 0), "0%")
		end,
	},
	{
		name = "commas",
		fn = function()
			Harness.eq(Format.commas(0), "0")
			Harness.eq(Format.commas(999), "999")
			Harness.eq(Format.commas(1000), "1,000")
			Harness.eq(Format.commas(1234567), "1,234,567")
			Harness.eq(Format.commas(1234567.5), "1,234,567.5")
			Harness.eq(Format.commas(-1000), "-1,000")
			Harness.eq(Format.commas(1e20), "100,000,000,000,000,000,000")
		end,
	},
	{
		name = "plural and multiplier",
		fn = function()
			Harness.eq(Format.plural(1, "coin"), "1 coin")
			Harness.eq(Format.plural(2000, "coin"), "2,000 coins")
			Harness.eq(Format.plural(3, "box", "boxes"), "3 boxes")
			Harness.eq(Format.plural(0, "coin"), "0 coins")
			Harness.eq(Format.multiplier(2), "x2")
			Harness.eq(Format.multiplier(1.5), "x1.5")
			Harness.eq(Format.multiplier(1.25), "x1.25")
		end,
	},
})
