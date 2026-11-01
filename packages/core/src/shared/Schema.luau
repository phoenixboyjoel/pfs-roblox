--!strict
-- Schema: composable validators for remote arguments and config tables.
--
-- A validator is `{ name, check(value, path) -> (ok, err?) }`. `Schema.check(validator, value)`
-- runs it. Everything a client can send is untrusted, so the defaults are strict: numbers must
-- be finite, strings have a maximum length even when you forget to set one, tables reject
-- unknown keys unless `open = true`, and nesting is capped so a hostile payload cannot recurse
-- the server into a stack overflow.
--
-- Pure: safe to require under Lune. `Schema.instanceOf` touches `typeof`/`IsA` only when it
-- actually checks a value.

local Schema = {}

export type Validator = {
	name: string,
	check: (value: any, path: string) -> (boolean, string?),
}

export type NumberOpts = { min: number?, max: number?, integer: boolean? }
export type StringOpts = { max: number?, min: number?, pattern: string? }
export type TableOpts = { open: boolean? }
export type ArrayOpts = { max: number?, min: number? }
export type MapOpts = { max: number? }

local DEFAULT_STRING_MAX = 256
local DEFAULT_ARRAY_MAX = 256
local DEFAULT_MAP_MAX = 256
local MAX_DEPTH = 8

local function describe(value: any): string
	local kind = typeof(value)
	if kind == "string" then
		local s = value :: string
		if #s > 24 then
			s = string.sub(s, 1, 24) .. "…"
		end
		return `string "{s}"`
	elseif kind == "number" or kind == "boolean" then
		return `{kind} {tostring(value)}`
	end
	return kind
end

local function fail(path: string, message: string): (boolean, string?)
	return false, `{path}: {message}`
end

local function depthOf(path: string): number
	local _, dots = string.gsub(path, "[%.%[]", "")
	return dots
end

local function make(
	name: string,
	check: (value: any, path: string) -> (boolean, string?)
): Validator
	return { name = name, check = check }
end

-- Entry point. `path` defaults to "value" and is used to build readable error messages.
function Schema.check(validator: Validator, value: any, path: string?): (boolean, string?)
	return validator.check(value, path or "value")
end

-- Throws on failure; for config validation at boot where a bad value should stop the server.
function Schema.assert(validator: Validator, value: any, path: string?)
	local ok, err = validator.check(value, path or "value")
	if not ok then
		error(`Schema: {err}`, 2)
	end
end

function Schema.any(): Validator
	return make("any", function(_value, _path)
		return true
	end)
end

function Schema.boolean(): Validator
	return make("boolean", function(value, path)
		if typeof(value) ~= "boolean" then
			return fail(path, `expected boolean, got {describe(value)}`)
		end
		return true
	end)
end

function Schema.number(opts: NumberOpts?): Validator
	local o: NumberOpts = opts or {}
	return make("number", function(value, path)
		if typeof(value) ~= "number" then
			return fail(path, `expected number, got {describe(value)}`)
		end
		local n = value :: number
		if n ~= n or n == math.huge or n == -math.huge then
			return fail(path, "expected finite number")
		end
		if o.integer and n % 1 ~= 0 then
			return fail(path, `expected integer, got {n}`)
		end
		if o.min ~= nil and n < o.min then
			return fail(path, `expected >= {o.min}, got {n}`)
		end
		if o.max ~= nil and n > o.max then
			return fail(path, `expected <= {o.max}, got {n}`)
		end
		return true
	end)
end

-- Positive integer; use for user IDs, asset IDs, slot indices.
function Schema.integer(opts: NumberOpts?): Validator
	local o: NumberOpts = opts or {}
	return Schema.number({ min = o.min, max = o.max, integer = true })
end

function Schema.string(opts: StringOpts?): Validator
	local o: StringOpts = opts or {}
	local max = o.max or DEFAULT_STRING_MAX
	local min = o.min or 0
	return make("string", function(value, path)
		if typeof(value) ~= "string" then
			return fail(path, `expected string, got {describe(value)}`)
		end
		local s = value :: string
		if #s > max then
			return fail(path, `string longer than {max}`)
		end
		if #s < min then
			return fail(path, `string shorter than {min}`)
		end
		if o.pattern and not string.find(s, o.pattern) then
			return fail(path, `string does not match {o.pattern}`)
		end
		return true
	end)
end

-- Accepts exactly one of the listed values (strings or numbers). Table form: Schema.enum({ "a", "b" }).
function Schema.enum(values: { any }): Validator
	local allowed: { [any]: boolean } = {}
	local names = {}
	for _, v in values do
		allowed[v] = true
		table.insert(names, tostring(v))
	end
	local label = table.concat(names, "|")
	return make(`enum({label})`, function(value, path)
		if allowed[value] ~= true then
			return fail(path, `expected one of {label}, got {describe(value)}`)
		end
		return true
	end)
end

function Schema.literal(expected: any): Validator
	return make(`literal({tostring(expected)})`, function(value, path)
		if value ~= expected then
			return fail(path, `expected {tostring(expected)}, got {describe(value)}`)
		end
		return true
	end)
end

function Schema.optional(inner: Validator): Validator
	return make(`optional({inner.name})`, function(value, path)
		if value == nil then
			return true
		end
		return inner.check(value, path)
	end)
end

function Schema.union(...: Validator): Validator
	local options = { ... }
	local names = {}
	for _, v in options do
		table.insert(names, v.name)
	end
	local label = table.concat(names, "|")
	return make(`union({label})`, function(value, path)
		local errors = {}
		for _, v in options do
			local ok, err = v.check(value, path)
			if ok then
				return true
			end
			table.insert(errors, err or "?")
		end
		return fail(path, `no variant matched ({table.concat(errors, "; ")})`)
	end)
end

-- Struct with named fields. Unknown keys are rejected unless `opts.open`; missing keys fail
-- unless the field validator is `Schema.optional`.
function Schema.table(fields: { [string]: Validator }, opts: TableOpts?): Validator
	local o: TableOpts = opts or {}
	return make("table", function(value, path)
		if typeof(value) ~= "table" then
			return fail(path, `expected table, got {describe(value)}`)
		end
		if depthOf(path) >= MAX_DEPTH then
			return fail(path, "nested too deep")
		end
		local t = value :: { [any]: any }
		for key, validator in fields do
			local ok, err = validator.check(t[key], `{path}.{key}`)
			if not ok then
				return false, err
			end
		end
		if not o.open then
			for key in t do
				if typeof(key) ~= "string" then
					return fail(path, `unexpected non-string key {describe(key)}`)
				end
				if fields[key] == nil then
					return fail(path, `unexpected key "{key}"`)
				end
			end
		end
		return true
	end)
end

-- Dense array (1..n, no holes) of `item`. Default cap 256 entries.
function Schema.array(item: Validator, opts: ArrayOpts?): Validator
	local o: ArrayOpts = opts or {}
	local max = o.max or DEFAULT_ARRAY_MAX
	local min = o.min or 0
	return make(`array({item.name})`, function(value, path)
		if typeof(value) ~= "table" then
			return fail(path, `expected array, got {describe(value)}`)
		end
		if depthOf(path) >= MAX_DEPTH then
			return fail(path, "nested too deep")
		end
		local t = value :: { any }
		local n = #t
		if n > max then
			return fail(path, `array longer than {max}`)
		end
		if n < min then
			return fail(path, `array shorter than {min}`)
		end
		local seen = 0
		for key in t do
			seen += 1
			if typeof(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > n then
				return fail(path, `expected dense array, found key {describe(key)}`)
			end
		end
		if seen ~= n then
			return fail(path, "expected dense array")
		end
		for index = 1, n do
			local ok, err = item.check(t[index], `{path}[{index}]`)
			if not ok then
				return false, err
			end
		end
		return true
	end)
end

-- Dictionary with validated keys and values. Default cap 256 entries.
function Schema.map(keyValidator: Validator, valueValidator: Validator, opts: MapOpts?): Validator
	local o: MapOpts = opts or {}
	local max = o.max or DEFAULT_MAP_MAX
	return make(`map({keyValidator.name}, {valueValidator.name})`, function(value, path)
		if typeof(value) ~= "table" then
			return fail(path, `expected map, got {describe(value)}`)
		end
		if depthOf(path) >= MAX_DEPTH then
			return fail(path, "nested too deep")
		end
		local count = 0
		for key, child in value :: { [any]: any } do
			count += 1
			if count > max then
				return fail(path, `map larger than {max}`)
			end
			local ok, err = keyValidator.check(key, `{path}[key]`)
			if not ok then
				return false, err
			end
			ok, err = valueValidator.check(child, `{path}[{tostring(key)}]`)
			if not ok then
				return false, err
			end
		end
		return true
	end)
end

-- Roblox Instance of the given class (IsA, so subclasses pass). Only touches `typeof`/`IsA`
-- when checking, so the module loads under Lune.
function Schema.instanceOf(className: string): Validator
	return make(`Instance<{className}>`, function(value, path)
		if typeof(value) ~= "Instance" then
			return fail(path, `expected {className}, got {describe(value)}`)
		end
		local ok, isA = pcall(function()
			return (value :: any):IsA(className)
		end)
		if not ok or isA ~= true then
			return fail(path, `expected {className}`)
		end
		return true
	end)
end

-- Vector3 with finite components and an optional magnitude cap (teleport/aim intents).
function Schema.vector3(maxMagnitude: number?): Validator
	return make("Vector3", function(value, path)
		if typeof(value) ~= "Vector3" then
			return fail(path, `expected Vector3, got {describe(value)}`)
		end
		local v = value :: any
		local x, y, z = v.X, v.Y, v.Z
		for _, c in { x, y, z } do
			if c ~= c or c == math.huge or c == -math.huge then
				return fail(path, "expected finite Vector3")
			end
		end
		if maxMagnitude and v.Magnitude > maxMagnitude then
			return fail(path, `Vector3 magnitude > {maxMagnitude}`)
		end
		return true
	end)
end

-- Custom predicate escape hatch.
function Schema.custom(name: string, predicate: (value: any) -> (boolean, string?)): Validator
	return make(name, function(value, path)
		local ok, err = predicate(value)
		if not ok then
			return fail(path, err or `failed {name}`)
		end
		return true
	end)
end

-- Validates a positional argument list (what Net uses). `schema` is one validator per argument;
-- extra arguments are rejected so a client cannot smuggle data past the handler.
function Schema.checkArgs(
	schema: { Validator },
	args: { any },
	argCount: number
): (boolean, string?)
	if argCount > #schema then
		return false, `expected {#schema} arguments, got {argCount}`
	end
	for index, validator in schema do
		local ok, err = validator.check(args[index], `arg{index}`)
		if not ok then
			return false, err
		end
	end
	return true
end

return Schema
