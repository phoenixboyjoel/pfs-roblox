--!strict
local Harness = require("./_harness")
local Mutex = require("../src/shared/Mutex")
local task = require("@lune/task")

return Harness.suite({
	{
		name = "uncontended acquire/release",
		fn = function()
			local m = Mutex.new(task.spawn)
			Harness.ok(m:acquire())
			Harness.ok(m.held)
			m:release()
			Harness.eq(m.held, false)
		end,
	},
	{
		name = "release hands off: a fresh acquire cannot jump the queue",
		fn = function()
			local m = Mutex.new(task.spawn)
			local order: { string } = {}
			Harness.ok(m:acquire())
			local suspendedSpawn = function(thread: thread, ...: any)
				-- Defer the resume so we can observe the window between release and resume.
				task.defer(thread, ...)
			end
			m.spawn = suspendedSpawn
			task.spawn(function()
				if m:acquire() then
					table.insert(order, "waiter")
					m:release()
				end
			end)
			Harness.eq(m:waiting(), 1)
			m:release()
			-- The waiter has not run yet, but the lock is already its: held stays true.
			Harness.ok(m.held, "held across hand-off")
			task.spawn(function()
				if m:acquire() then
					table.insert(order, "fresh")
					m:release()
				end
			end)
			task.wait(0.05)
			Harness.eq(order[1], "waiter")
			Harness.eq(order[2], "fresh")
			Harness.eq(m.held, false)
		end,
	},
	{
		name = "FIFO order for several waiters",
		fn = function()
			local m = Mutex.new(task.spawn)
			local order: { number } = {}
			Harness.ok(m:acquire())
			for i = 1, 3 do
				task.spawn(function()
					if m:acquire() then
						table.insert(order, i)
						m:release()
					end
				end)
			end
			m:release()
			Harness.eq(#order, 3)
			Harness.eq(order[1], 1)
			Harness.eq(order[3], 3)
		end,
	},
	{
		name = "close drains every waiter with false and refuses new acquires",
		fn = function()
			local m = Mutex.new(task.spawn)
			local results: { boolean } = {}
			Harness.ok(m:acquire())
			for _ = 1, 3 do
				task.spawn(function()
					table.insert(results, m:acquire())
				end)
			end
			Harness.eq(m:waiting(), 3)
			m:close()
			Harness.eq(#results, 3)
			for _, r in results do
				Harness.eq(r, false)
			end
			Harness.eq(m:waiting(), 0)
			Harness.eq(m:acquire(), false)
			m:release() -- holder finishing after close is harmless
			Harness.eq(m.held, false)
		end,
	},
})
