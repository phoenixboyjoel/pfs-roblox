--!strict
local Harness = require("./_harness")
local RateLimiter = require("../src/shared/RateLimiter")

-- Injected clock so the sliding window is deterministic.
local function fakeClock(): (() -> number, (number) -> ())
	local now = 1000
	return function()
		return now
	end, function(dt: number)
		now += dt
	end
end

return Harness.suite({
	{
		name = "allows up to count then denies",
		fn = function()
			local clock = fakeClock()
			local limiter = RateLimiter.new(3, 10, clock)
			Harness.ok(limiter:allow("a"))
			Harness.ok(limiter:allow("a"))
			Harness.ok(limiter:allow("a"))
			Harness.eq(limiter:allow("a"), false)
			Harness.eq(limiter:remaining("a"), 0)
		end,
	},
	{
		name = "keys are independent",
		fn = function()
			local clock = fakeClock()
			local limiter = RateLimiter.new(1, 10, clock)
			Harness.ok(limiter:allow(1))
			Harness.eq(limiter:allow(1), false)
			Harness.ok(limiter:allow(2))
		end,
	},
	{
		name = "window slides per hit, not per fixed bucket",
		fn = function()
			local clock, advance = fakeClock()
			local limiter = RateLimiter.new(2, 10, clock)
			Harness.ok(limiter:allow("k")) -- t=1000
			advance(6)
			Harness.ok(limiter:allow("k")) -- t=1006
			advance(3)
			Harness.eq(limiter:allow("k"), false) -- t=1009: both still inside 10s
			advance(1.5)
			Harness.ok(limiter:allow("k")) -- t=1010.5: first hit (1000) aged out
			Harness.eq(limiter:allow("k"), false) -- hits at 1006 and 1010.5 fill it
			advance(5)
			Harness.eq(limiter:allow("k"), false) -- t=1015.5: 1006 is 9.5s old, still inside
			advance(1)
			Harness.ok(limiter:allow("k")) -- t=1016.5: 1006 aged out
		end,
	},
	{
		name = "peek does not consume",
		fn = function()
			local clock = fakeClock()
			local limiter = RateLimiter.new(1, 10, clock)
			Harness.ok(limiter:peek("k"))
			Harness.ok(limiter:peek("k"))
			Harness.ok(limiter:allow("k"))
			Harness.eq(limiter:peek("k"), false)
		end,
	},
	{
		name = "retryAfter reports time until the oldest hit expires",
		fn = function()
			local clock, advance = fakeClock()
			local limiter = RateLimiter.new(2, 10, clock)
			Harness.eq(limiter:retryAfter("k"), 0)
			limiter:allow("k")
			advance(2)
			limiter:allow("k")
			Harness.near(limiter:retryAfter("k"), 8)
			advance(8)
			Harness.eq(limiter:retryAfter("k"), 0)
		end,
	},
	{
		name = "reset and clear",
		fn = function()
			local clock = fakeClock()
			local limiter = RateLimiter.new(1, 10, clock)
			limiter:allow("a")
			limiter:allow("b")
			limiter:reset("a")
			Harness.ok(limiter:allow("a"))
			Harness.eq(limiter:allow("b"), false)
			limiter:clear()
			Harness.ok(limiter:allow("b"))
		end,
	},
	{
		name = "prune drops idle keys only",
		fn = function()
			local clock, advance = fakeClock()
			local limiter = RateLimiter.new(1, 10, clock)
			limiter:allow("old")
			advance(11)
			limiter:allow("fresh")
			Harness.eq(limiter:prune(), 1)
			Harness.eq(limiter:allow("fresh"), false)
			Harness.ok(limiter:allow("old"))
		end,
	},
	{
		name = "constructor validates arguments",
		fn = function()
			Harness.eq(pcall(RateLimiter.new, 0, 1), false)
			Harness.eq(pcall(RateLimiter.new, 1.5, 1), false)
			Harness.eq(pcall(RateLimiter.new, 1, 0), false)
		end,
	},
	{
		name = "default clock is os.clock (smoke)",
		fn = function()
			local limiter = RateLimiter.new(2, 60)
			Harness.ok(limiter:allow("x"))
			Harness.ok(limiter:allow("x"))
			Harness.eq(limiter:allow("x"), false)
		end,
	},
})
