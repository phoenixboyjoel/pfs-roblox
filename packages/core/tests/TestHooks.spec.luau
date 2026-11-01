--!strict
local Harness = require("./_harness")
local TestHooks = require("../src/server/TestHooks")

return Harness.suite({
	{
		name = "registered hook returns its result",
		fn = function()
			TestHooks.reset()
			TestHooks.register("add", function(a: number, b: number): number
				return a + b
			end)
			local reply = TestHooks.dispatch("add", 2, 3)
			Harness.eq(reply.ok, true)
			Harness.eq(reply.result, 5)
			Harness.eq(reply.err, nil)
		end,
	},
	{
		name = "unknown hook is ok=false and lists what exists",
		fn = function()
			TestHooks.reset()
			TestHooks.register("state", function()
				return 1
			end)
			local reply = TestHooks.dispatch("nope")
			Harness.eq(reply.ok, false)
			Harness.ok(string.find(reply.err :: string, "nope", 1, true), "names the missing hook")
			Harness.ok(string.find(reply.err :: string, "state", 1, true), "lists registered hooks")
		end,
	},
	{
		name = "a throwing handler is caught, not propagated",
		fn = function()
			TestHooks.reset()
			TestHooks.register("boom", function()
				error("no player -1", 0)
			end)
			local reply = TestHooks.dispatch("boom")
			Harness.eq(reply.ok, false)
			Harness.eq(reply.err, "no player -1")
		end,
	},
	{
		name = "non-string name is rejected",
		fn = function()
			TestHooks.reset()
			local reply = TestHooks.dispatch(42)
			Harness.eq(reply.ok, false)
		end,
	},
	{
		name = "built-in hooks lists names and survives reset",
		fn = function()
			TestHooks.reset()
			TestHooks.register("age", function()
				return true
			end)
			local reply = TestHooks.dispatch("hooks")
			Harness.eq(reply.ok, true)
			local names = reply.result :: { string }
			Harness.eq(#names, 2)
			Harness.eq(names[1], "age")
			Harness.eq(names[2], "hooks")
		end,
	},
	{
		name = "register validates its arguments",
		fn = function()
			Harness.eq(pcall(TestHooks.register, "", function() end), false, "empty name")
			Harness.eq(pcall(TestHooks.register, "x", 1 :: any), false, "non-function handler")
		end,
	},
	{
		name = "install outside Studio creates nothing",
		fn = function()
			TestHooks.reset()
			Harness.eq(TestHooks.install(false), nil)
		end,
	},
})
