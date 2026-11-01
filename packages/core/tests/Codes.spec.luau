--!strict
local Harness = require("./_harness")
local Codes = require("../src/shared/Codes")

return Harness.suite({
	{
		name = "normalize uppercases and strips separators",
		fn = function()
			Harness.eq(Codes.normalize("summer2026"), "SUMMER2026")
			Harness.eq(Codes.normalize(" sum-mer 20_26 "), "SUMMER2026")
			Harness.eq(Codes.normalize("\tLAUNCH\n"), "LAUNCH")
			Harness.eq(Codes.normalize(""), "")
		end,
	},
	{
		name = "normalize rejects non-strings and oversized input",
		fn = function()
			Harness.eq(Codes.normalize(nil), "")
			Harness.eq(Codes.normalize(123), "")
			Harness.eq(Codes.normalize({}), "")
			Harness.eq(Codes.normalize(string.rep("A", Codes.MAX_RAW_LENGTH + 1)), "")
			Harness.eq(
				#Codes.normalize(string.rep("A", Codes.MAX_RAW_LENGTH)),
				Codes.MAX_RAW_LENGTH
			)
		end,
	},
	{
		name = "isValidFormat: canonical A-Z0-9 within length bounds",
		fn = function()
			Harness.ok(Codes.isValidFormat("ABC"))
			Harness.ok(Codes.isValidFormat("LAUNCH2026"))
			Harness.eq(Codes.isValidFormat("AB"), false)
			Harness.eq(Codes.isValidFormat(string.rep("A", Codes.MAX_LENGTH + 1)), false)
			Harness.ok(Codes.isValidFormat(string.rep("A", Codes.MAX_LENGTH)))
			Harness.eq(Codes.isValidFormat("abc"), false)
			Harness.eq(Codes.isValidFormat("A-B-C"), false)
			Harness.eq(Codes.isValidFormat("A B C"), false)
			Harness.eq(Codes.isValidFormat("ÀBC"), false)
			Harness.eq(Codes.isValidFormat(nil), false)
			Harness.eq(Codes.isValidFormat(123), false)
		end,
	},
	{
		name = "canonical combines both",
		fn = function()
			Harness.eq(Codes.canonical(" free-cash "), "FREECASH")
			Harness.eq(Codes.canonical("!!"), nil)
			Harness.eq(Codes.canonical("a"), nil)
			Harness.eq(Codes.canonical(nil), nil)
			Harness.eq(Codes.canonical("no!bang"), nil)
		end,
	},
	{
		name = "two spellings of the same code collide (by design)",
		fn = function()
			Harness.eq(Codes.canonical("WEEK-1"), Codes.canonical("week 1"))
		end,
	},
})
