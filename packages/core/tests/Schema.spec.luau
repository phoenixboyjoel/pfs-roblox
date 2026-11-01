--!strict
local Harness = require("./_harness")
local Schema = require("../src/shared/Schema")

local function passes(validator: Schema.Validator, value: any, label: string?)
	local ok, err = Schema.check(validator, value)
	if not ok then
		error(`{label or "passes"}: expected ok, got "{tostring(err)}"`, 2)
	end
end

local function fails(validator: Schema.Validator, value: any, label: string?): string
	local ok, err = Schema.check(validator, value)
	if ok then
		error(`{label or "fails"}: expected failure`, 2)
	end
	return err or ""
end

return Harness.suite({
	{
		name = "number: type, finite, integer, min, max",
		fn = function()
			passes(Schema.number(), 1.5)
			fails(Schema.number(), "1")
			fails(Schema.number(), 0 / 0)
			fails(Schema.number(), math.huge)
			passes(Schema.number({ integer = true }), 3)
			fails(Schema.number({ integer = true }), 3.5)
			passes(Schema.number({ min = 0, max = 10 }), 10)
			fails(Schema.number({ min = 0, max = 10 }), 11)
			fails(Schema.number({ min = 0 }), -1)
			passes(Schema.integer({ min = 1 }), 1)
			fails(Schema.integer({ min = 1 }), 0)
		end,
	},
	{
		name = "string: type, default max 256, custom max/min, pattern",
		fn = function()
			passes(Schema.string(), "hi")
			fails(Schema.string(), 5)
			fails(Schema.string(), string.rep("x", 257))
			passes(Schema.string(), string.rep("x", 256))
			fails(Schema.string({ max = 3 }), "abcd")
			fails(Schema.string({ min = 2 }), "a")
			passes(Schema.string({ pattern = "^[A-Z]+$" }), "ABC")
			fails(Schema.string({ pattern = "^[A-Z]+$" }), "abc")
		end,
	},
	{
		name = "boolean, literal, enum, any",
		fn = function()
			passes(Schema.boolean(), false)
			fails(Schema.boolean(), nil)
			fails(Schema.boolean(), 0)
			passes(Schema.literal("x"), "x")
			fails(Schema.literal("x"), "y")
			local kind = Schema.enum({ "pass", "product" })
			passes(kind, "pass")
			fails(kind, "PASS")
			fails(kind, nil)
			passes(Schema.enum({ 1, 2 }), 2)
			passes(Schema.any(), nil)
			passes(Schema.any(), { nested = true })
		end,
	},
	{
		name = "optional and union",
		fn = function()
			local opt = Schema.optional(Schema.number())
			passes(opt, nil)
			passes(opt, 1)
			fails(opt, "1")
			local either = Schema.union(Schema.number(), Schema.string({ max = 2 }))
			passes(either, 5)
			passes(either, "ab")
			fails(either, "abc")
			fails(either, true)
		end,
	},
	{
		name = "table: required fields, optional fields, unknown keys closed by default",
		fn = function()
			local shape = Schema.table({
				id = Schema.integer({ min = 1 }),
				name = Schema.optional(Schema.string({ max = 8 })),
			})
			passes(shape, { id = 1 })
			passes(shape, { id = 1, name = "ok" })
			fails(shape, { id = 0 })
			fails(shape, { name = "x" })
			local err = fails(shape, { id = 1, extra = true })
			Harness.ok(string.find(err, "unexpected key", 1, true) ~= nil, "unknown key message")
			fails(shape, { id = 1, [1] = "array part" })
			fails(shape, "not a table")
			local open = Schema.table({ id = Schema.integer() }, { open = true })
			passes(open, { id = 1, extra = true })
		end,
	},
	{
		name = "table: error path points at the field",
		fn = function()
			local shape = Schema.table({ inner = Schema.table({ n = Schema.number() }) })
			local err = fails(shape, { inner = { n = "x" } })
			Harness.ok(string.find(err, "value.inner.n", 1, true) ~= nil, err)
		end,
	},
	{
		name = "array: dense, bounded, items validated",
		fn = function()
			local arr = Schema.array(Schema.integer(), { max = 3 })
			passes(arr, {})
			passes(arr, { 1, 2, 3 })
			fails(arr, { 1, 2, 3, 4 })
			fails(arr, { 1, "2" })
			fails(arr, { [1] = 1, [3] = 3 })
			fails(arr, { a = 1 })
			fails(Schema.array(Schema.integer(), { min = 1 }), {})
			-- Default cap 256
			local big = table.create(257, 1)
			fails(Schema.array(Schema.integer()), big)
		end,
	},
	{
		name = "map: keys and values validated, bounded",
		fn = function()
			local m = Schema.map(Schema.string({ max = 4 }), Schema.number(), { max = 2 })
			passes(m, {})
			passes(m, { a = 1, b = 2 })
			fails(m, { a = 1, b = 2, c = 3 })
			fails(m, { toolong = 1 })
			fails(m, { a = "x" })
			fails(m, { [1] = 1 })
		end,
	},
	{
		name = "nesting depth is capped",
		fn = function()
			local function nest(depth: number): Schema.Validator
				if depth == 0 then
					return Schema.number()
				end
				return Schema.table({ c = nest(depth - 1) })
			end
			local function value(depth: number): any
				if depth == 0 then
					return 1
				end
				return { c = value(depth - 1) }
			end
			passes(nest(5), value(5))
			fails(nest(12), value(12))
		end,
	},
	{
		name = "instanceOf rejects non-Instances without touching Roblox globals",
		fn = function()
			local v = Schema.instanceOf("Player")
			fails(v, {})
			fails(v, "Player")
			fails(v, nil)
		end,
	},
	{
		name = "vector3 rejects non-vectors under Lune",
		fn = function()
			fails(Schema.vector3(10), { X = 1, Y = 2, Z = 3 })
		end,
	},
	{
		name = "custom predicate",
		fn = function()
			local even = Schema.custom("even", function(value)
				return typeof(value) == "number" and value % 2 == 0, "not even"
			end)
			passes(even, 2)
			local err = fails(even, 3)
			Harness.ok(string.find(err, "not even", 1, true) ~= nil, err)
		end,
	},
	{
		name = "checkArgs: positional, trailing nils counted, extras rejected",
		fn = function()
			local schema = { Schema.string({ max = 8 }), Schema.optional(Schema.integer()) }
			Harness.ok((Schema.checkArgs(schema, { "a", 1 }, 2)))
			Harness.ok((Schema.checkArgs(schema, { "a" }, 1)))
			Harness.ok((Schema.checkArgs(schema, { "a", nil }, 2)))
			Harness.eq((Schema.checkArgs(schema, { "a", 1, 2 }, 3)), false)
			Harness.eq((Schema.checkArgs(schema, { 1 }, 1)), false)
			Harness.eq((Schema.checkArgs({}, { "x" }, 1)), false)
			Harness.ok((Schema.checkArgs({}, {}, 0)))
			local ok, err = Schema.checkArgs(schema, { "a", "b" }, 2)
			Harness.eq(ok, false)
			Harness.ok(string.find(err or "", "arg2", 1, true) ~= nil, tostring(err))
		end,
	},
	{
		name = "assert throws with the message",
		fn = function()
			local ok, err = pcall(Schema.assert, Schema.number(), "x", "cfg.n")
			Harness.eq(ok, false)
			Harness.ok(string.find(tostring(err), "cfg.n", 1, true) ~= nil, tostring(err))
		end,
	},
})
