--!strict
-- Minimal test harness for Lune specs. A spec returns { run = function() -> passed, failed, messages }.
local Harness = {}

export type Case = { name: string, fn: () -> () }

function Harness.suite(cases: { Case }): { run: () -> (number, number, { string }) }
	return {
		run = function()
			local passed, failed, msgs = 0, 0, {}
			for _, c in cases do
				local ok, err = pcall(c.fn)
				if ok then
					passed += 1
				else
					failed += 1
					table.insert(msgs, `{c.name}: {tostring(err)}`)
				end
			end
			return passed, failed, msgs
		end,
	}
end

function Harness.eq(a: any, b: any, label: string?)
	if a ~= b then
		error(`{label or "eq"}: expected {tostring(b)}, got {tostring(a)}`, 2)
	end
end

function Harness.ok(v: any, label: string?)
	if not v then
		error(`{label or "ok"}: expected truthy`, 2)
	end
end

function Harness.near(a: number, b: number, eps: number?, label: string?)
	if math.abs(a - b) > (eps or 1e-9) then
		error(`{label or "near"}: expected {b}, got {a}`, 2)
	end
end

return Harness
