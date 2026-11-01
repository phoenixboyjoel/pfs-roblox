--!strict
local Harness = require("./_harness")
local Signal = require("../src/shared/Signal")

return Harness.suite({
	{
		name = "Connect receives every Fire with all arguments",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<number, string>
			local got = {}
			signal:Connect(function(n, s)
				table.insert(got, `{n}:{s}`)
			end)
			signal:Fire(1, "a")
			signal:Fire(2, "b")
			Harness.eq(#got, 2)
			Harness.eq(got[1], "1:a")
			Harness.eq(got[2], "2:b")
		end,
	},
	{
		name = "handlers run in connect order",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<>
			local order = {}
			signal:Connect(function()
				table.insert(order, "first")
			end)
			signal:Connect(function()
				table.insert(order, "second")
			end)
			signal:Fire()
			Harness.eq(table.concat(order, ","), "first,second")
		end,
	},
	{
		name = "Disconnect stops delivery and is idempotent",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<>
			local count = 0
			local connection = signal:Connect(function()
				count += 1
			end)
			signal:Fire()
			connection:Disconnect()
			connection:Disconnect()
			signal:Fire()
			Harness.eq(count, 1)
			Harness.eq(connection.Connected, false)
		end,
	},
	{
		name = "Once fires exactly once",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<number>
			local got = {}
			local connection = signal:Once(function(n)
				table.insert(got, n)
			end)
			signal:Fire(1)
			signal:Fire(2)
			Harness.eq(#got, 1)
			Harness.eq(got[1], 1)
			Harness.eq(connection.Connected, false)
		end,
	},
	{
		name = "disconnecting during Fire does not skip other handlers",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<>
			local calls = {}
			local a: Signal.Connection
			a = signal:Connect(function()
				table.insert(calls, "a")
				a:Disconnect()
			end)
			signal:Connect(function()
				table.insert(calls, "b")
			end)
			signal:Fire()
			signal:Fire()
			Harness.eq(table.concat(calls, ","), "a,b,b")
		end,
	},
	{
		name = "connecting during Fire does not run the new handler in that dispatch",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<>
			local calls = 0
			signal:Connect(function()
				calls += 1
				if calls == 1 then
					signal:Connect(function()
						calls += 100
					end)
				end
			end)
			signal:Fire()
			Harness.eq(calls, 1)
			signal:Fire()
			Harness.eq(calls, 102)
		end,
	},
	{
		name = "an erroring handler does not stop the others",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<>
			local reached = false
			signal:Connect(function()
				error("boom")
			end)
			signal:Connect(function()
				reached = true
			end)
			signal:Fire()
			Harness.ok(reached)
		end,
	},
	{
		name = "Wait resumes with the fired values",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<string, number>
			local result: { any } = {}
			local thread = coroutine.create(function()
				local s, n = signal:Wait()
				result = { s, n }
			end)
			coroutine.resume(thread)
			Harness.eq(coroutine.status(thread), "suspended")
			signal:Fire("x", 7)
			Harness.eq(coroutine.status(thread), "dead")
			Harness.eq(result[1], "x")
			Harness.eq(result[2], 7)
		end,
	},
	{
		name = "DisconnectAll and Destroy",
		fn = function()
			local signal = Signal.new() :: Signal.Signal<>
			local count = 0
			local c1 = signal:Connect(function()
				count += 1
			end)
			signal:DisconnectAll()
			Harness.eq(c1.Connected, false)
			signal:Fire()
			Harness.eq(count, 0)
			signal:Connect(function()
				count += 1
			end)
			signal:Destroy()
			signal:Fire()
			Harness.eq(count, 0)
			local ok = pcall(function()
				signal:Connect(function() end)
			end)
			Harness.eq(ok, false, "connect after destroy errors")
		end,
	},
})
