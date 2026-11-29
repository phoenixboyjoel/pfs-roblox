--!strict
-- vendor_spinwheel: lifts the menu and look of BloxBase's free Spin Wheel template out of its
-- place file into two text model files Rojo can mount. Nothing in the place is run.
--
--   lune run scripts/assets/vendor_spinwheel.luau <SpinWheelTemplate.rbxl> <out dir>
--
-- Taken: StarterGui.SpinWheelGui (the menu, the rail button, the client script) and
-- ReplicatedStorage.SpinWheel (the kit's button and text templates, wheel face, confetti).
-- Left behind: the template's server (raw remotes, SetAsync, its own ProcessReceipt), its
-- in-world wheel stand, and its Remotes folder. Two sources are changed, both marked below:
--   * SpinConfig returns Game.Shared.SpinWheelConfig, so GameConfig.spin is the one table.
--   * SpinClient talks to the server through ClientNet (Spin_Request, Spin_Notify).
-- Terms: assets/LICENSES.md.

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local source, out = process.args[1], process.args[2]
assert(source and out, "usage: vendor_spinwheel.luau <place.rbxl> <out dir>")

local place = roblox.deserializePlace(fs.readFile(source)) :: any

local function child(parent: any, name: string): any
	local found = parent:FindFirstChild(name)
	assert(found, `{parent.Name} has no {name}`)
	return found
end

local function service(name: string): any
	for _, s in place:GetChildren() do
		if s.ClassName == name then
			return s
		end
	end
	error(`no {name} in the place`)
end

local function replaceOnce(text: string, old: string, new: string, what: string): string
	local first = string.find(text, old, 1, true)
	assert(first, `{what}: expected text not found`)
	assert(string.find(text, old, first + 1, true) == nil, `{what}: expected text found twice`)
	return string.sub(text, 1, first - 1) .. new .. string.sub(text, first + #old)
end

local gui = child(service("StarterGui"), "SpinWheelGui")
local shared = child(service("ReplicatedStorage"), "SpinWheel")

-- 1. One config table for the whole game.
local config = child(shared, "SpinConfig")
config.Source = [[
-- PFS: replaced. The template's settings now come from GameConfig.spin through
-- Game.Shared.SpinWheelConfig, so the wheel, the odds list and the server roll share one table.
return require(game:GetService("ReplicatedStorage"):WaitForChild("Game"):WaitForChild("Shared"):WaitForChild("SpinWheelConfig"))
]]

-- 2. The client asks the server through the repo's Net layer, not raw remotes.
local client = child(gui, "SpinClient")
client.Source = replaceOnce(
	client.Source,
	'local Remotes = Shared:WaitForChild("Remotes")',
	[[-- PFS: replaced. The template's raw remotes are swapped for the repo's Net layer
-- (schema and rate limit on the server side: Game.Shared.Remotes).
local ClientNet = require(ReplicatedStorage:WaitForChild("PFS"):WaitForChild("Client"):WaitForChild("ClientNet"))
local function netObject(kind, name)
	-- The game's client Bootstrap loads the remote definitions; this script can start first.
	local deadline = os.clock() + 20
	while true do
		local ok, object = pcall(ClientNet[kind], name)
		if ok then return object end
		if os.clock() > deadline then error(object) end
		task.wait(0.1)
	end
end
local Remotes = {
	SpinRequest = {
		InvokeServer = function()
			return netObject("func", "Spin_Request"):InvokeServer()
		end,
	},
	BuySpins = { FireServer = function() end }, -- no spins are sold in this build
	Notify = {
		OnClientEvent = {
			Connect = function(_, fn)
				task.spawn(function()
					netObject("event", "Spin_Notify"):OnClientEvent(fn)
				end)
			end,
		},
	},
}]],
	"SpinClient remotes"
)

local stale = shared:FindFirstChild("Remotes")
if stale then
	stale:Destroy()
end

if not fs.isDir(out) then
	fs.writeDir(out)
end
local function count(inst: any): number
	return #inst:GetDescendants() + 1
end
fs.writeFile(`{out}/spin-wheel-gui.rbxmx`, roblox.serializeModel({ gui }, true))
fs.writeFile(`{out}/spin-wheel.rbxmx`, roblox.serializeModel({ shared }, true))
print(`spin-wheel-gui.rbxmx: {count(gui)} instances`)
print(`spin-wheel.rbxmx: {count(shared)} instances`)
for _, d in gui:GetDescendants() do
	if d.ClassName == "LocalScript" or d.ClassName == "Script" or d.ClassName == "ModuleScript" then
		print("  script", d.ClassName, d.Name)
	end
end
for _, d in shared:GetDescendants() do
	if d.ClassName == "LocalScript" or d.ClassName == "Script" or d.ClassName == "ModuleScript" then
		print("  script", d.ClassName, d.Name)
	end
end
