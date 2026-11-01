--!strict
local Harness = require("./_harness")
local Trove = require("../src/shared/Trove")
local Signal = require("../src/shared/Signal")

-- Minimal fakes that look like the Roblox shapes Trove duck-types on.
local function fakeDestroyable(log: { string }, name: string)
	return {
		Destroy = function(_self)
			table.insert(log, `destroy:{name}`)
		end,
	}
end

local function fakeConnection(log: { string }, name: string)
	return {
		Disconnect = function(_self)
			table.insert(log, `disconnect:{name}`)
		end,
	}
end

return Harness.suite({
	{
		name = "Add returns the object and Clean runs in reverse order",
		fn = function()
			local log = {}
			local trove = Trove.new()
			local a = trove:Add(fakeDestroyable(log, "a"))
			trove:Add(fakeDestroyable(log, "b"))
			trove:Add(fakeConnection(log, "c"))
			Harness.ok(a ~= nil)
			trove:Clean()
			Harness.eq(table.concat(log, ","), "disconnect:c,destroy:b,destroy:a")
		end,
	},
	{
		name = "functions are called, explicit method name is honored",
		fn = function()
			local log = {}
			local trove = Trove.new()
			trove:Add(function()
				table.insert(log, "fn")
			end)
			trove:Add({
				Close = function(_self)
					table.insert(log, "close")
				end,
			}, "Close")
			trove:Clean()
			Harness.eq(table.concat(log, ","), "close,fn")
		end,
	},
	{
		name = "Connect wires a Signal and Clean disconnects it",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<>
			local trove = Trove.new()
			local count = 0
			trove:Connect(signal, function()
				count += 1
			end)
			signal:Fire()
			trove:Clean()
			signal:Fire()
			Harness.eq(count, 1)
		end,
	},
	{
		name = "Extend creates a child trove cleaned with the parent",
		fn = function()
			local log = {}
			local trove = Trove.new()
			local child = trove:Extend()
			child:Add(fakeDestroyable(log, "child"))
			trove:Add(fakeDestroyable(log, "parent"))
			trove:Clean()
			Harness.eq(table.concat(log, ","), "destroy:parent,destroy:child")
		end,
	},
	{
		name = "Remove cleans just that object",
		fn = function()
			local log = {}
			local trove = Trove.new()
			local a = trove:Add(fakeDestroyable(log, "a"))
			trove:Add(fakeDestroyable(log, "b"))
			Harness.ok(trove:Remove(a))
			Harness.eq(trove:Remove(a), false)
			Harness.eq(table.concat(log, ","), "destroy:a")
			trove:Clean()
			Harness.eq(table.concat(log, ","), "destroy:a,destroy:b")
		end,
	},
	{
		name = "Clean is reusable and an erroring entry does not stop the rest",
		fn = function()
			local log = {}
			local trove = Trove.new()
			trove:Add(fakeDestroyable(log, "ok"))
			trove:Add(function()
				error("boom")
			end)
			trove:Clean()
			Harness.eq(table.concat(log, ","), "destroy:ok")
			trove:Add(fakeDestroyable(log, "again"))
			trove:Clean()
			Harness.eq(table.concat(log, ","), "destroy:ok,destroy:again")
		end,
	},
	{
		name = "threads are closed",
		fn = function()
			local trove = Trove.new()
			local thread = coroutine.create(function()
				coroutine.yield()
			end)
			coroutine.resume(thread)
			trove:Add(thread)
			trove:Clean()
			Harness.eq(coroutine.status(thread), "dead")
		end,
	},
	{
		name = "unknown object shape errors at Add time",
		fn = function()
			local trove = Trove.new()
			local ok = pcall(function()
				trove:Add({ nothing = true })
			end)
			Harness.eq(ok, false)
			Harness.eq(
				pcall(function()
					trove:Add(5)
				end),
				false
			)
		end,
	},
	{
		name = "Destroy is an alias of Clean",
		fn = function()
			local log = {}
			local trove = Trove.new()
			trove:Add(fakeDestroyable(log, "x"))
			trove:Destroy()
			Harness.eq(table.concat(log, ","), "destroy:x")
		end,
	},
})
