--!strict
-- Lune test runner. Usage: lune run scripts/test  (from repo root)
local fs = require("@lune/fs")
local process = require("@lune/process")

local testDir = "packages/core/tests"
local passed, failed = 0, 0
local failures: { string } = {}

for _, name in fs.readDir(testDir) do
	if string.match(name, "%.spec%.luau$") then
		local ok, err = pcall(function()
			local modName = string.gsub(name, "%.luau$", "")
			local mod = require(`../{testDir}/{modName}`) :: any
			if type(mod) == "table" and type(mod.run) == "function" then
				local p, f, msgs = mod.run()
				passed += p
				failed += f
				for _, m in msgs do
					table.insert(failures, `{name}: {m}`)
				end
			end
		end)
		if not ok then
			failed += 1
			table.insert(failures, `{name}: {tostring(err)}`)
		end
	end
end

print(`tests: {passed} passed, {failed} failed`)
for _, f in failures do
	print("  FAIL " .. f)
end
if failed > 0 then
	process.exit(1)
end
