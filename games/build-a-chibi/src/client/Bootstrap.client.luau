--!strict
-- Bootstrap (client): the one LocalScript. Loads config + remotes, wires Audio and the Theme
-- sound hook, then runs Init/Start on every controller in a fixed order. Controllers are
-- ModuleScripts under `controllers/` with the same Init/Start contract as server services.
--
-- Order: Settings (reduced motion must be known before any GUI builds) -> Toast (every other
-- controller may push a toast) -> HUD -> Workbench (reads HUD state) -> Shop -> Leaderboard ->
-- SpawnReveal -> BeltMotion -> FigureReveal -> ChatCommand -> Tutorial (last, so its banner
-- sits on top of a finished HUD).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

-- With `emitLegacyScripts: false` Rojo emits this as a Script with RunContext = Client, and
-- such a script runs wherever it sits: once in StarterPlayerScripts itself and once in the copy
-- under the player's PlayerScripts. Seen in Studio on 2026-11-27: every ScreenGui existed twice
-- and every remote had two listeners. Only the per-player copy may start.
if not script:IsDescendantOf(Players) then
	return
end

local Shared = ReplicatedStorage.PFS.Shared
local Client = ReplicatedStorage.PFS.Client

local Config = require(Shared.Config)
local Log = require(Shared.Log)
local Economy = require(Shared.Economy)
local ClientNet = require(Client.ClientNet)
local Input = require(Client.Input)
local Audio = require(Client.Audio)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)

local TAG = "ClientBootstrap"

local GameConfigModule = ReplicatedStorage.Game.Shared.GameConfig
Config.load(GameConfigModule)
local GameConfig = require(GameConfigModule)
ClientNet.load(ReplicatedStorage.Game.Shared.Remotes)

-- Mirror server economy settings so HUD previews (rebirth cost) match server math.
Economy.configure({
	rebirthBaseCost = GameConfig.economy.rebirthBase,
	rebirthGrowth = GameConfig.economy.rebirthGrowth,
	rebirthMultPerLevel = GameConfig.economy.rebirthMultStep,
	offlineEfficiency = GameConfig.economy.offlineEfficiency,
})

-- Audio: skip id 0 placeholders so an unwired prototype is silent rather than warning-spammy.
local audioDefs: { [string]: any } = {}
for key, def in GameConfig.audio :: { [string]: any } do
	if typeof(def) == "table" and typeof(def.id) == "number" and def.id > 0 then
		audioDefs[key] = def
	end
end
Audio.load(audioDefs)
Theme.setSoundHook(function(key: string)
	if Audio.has(key) then
		Audio.play(key)
	end
end)

Input.Init()
Input.Start()

-- Background music, at the default music volume until the player changes it in Settings.
if Audio.has("music_base") then
	Audio.playMusic("music_base", 2)
end

local Controllers = script.Parent.controllers
local order = {
	"SettingsController",
	"ToastController",
	"HUDController",
	"WorkbenchController",
	"SpinMenuController",
	"ShopController",
	"LeaderboardController",
	"SpawnRevealController",
	"BeltMotionController",
	"FigureRevealController",
	"ChatCommandController",
	"TutorialController",
}

type Controller = { Init: (() -> ())?, Start: (() -> ())? }
local loaded: { { name: string, module: Controller } } = {}

for _, name in order do
	local moduleScript = Controllers:FindFirstChild(name)
	if moduleScript == nil then
		Log.error(TAG, "controller missing", { name = name })
		continue
	end
	local okRequire, controller = pcall(require, moduleScript)
	if not okRequire then
		Log.error(TAG, "controller failed to load", { name = name, err = tostring(controller) })
		continue
	end
	table.insert(loaded, { name = name, module = controller :: Controller })
end

for _, entry in loaded do
	local init = entry.module.Init
	if init then
		local okInit, err = pcall(function()
			init()
		end)
		if not okInit then
			Log.error(TAG, "Init failed", { controller = entry.name, err = tostring(err) })
		end
	end
end
for _, entry in loaded do
	local start = entry.module.Start
	if start then
		local okStart, err = pcall(function()
			start()
		end)
		if not okStart then
			Log.error(TAG, "Start failed", { controller = entry.name, err = tostring(err) })
		end
	end
end

-- Every controller's listeners are connected now: ask the server for the join snapshots.
ClientNet.ready()

Log.info(TAG, "started", {
	controllers = #loaded,
	device = Input.deviceClass(),
	player = Players.LocalPlayer.UserId,
})
