--!strict
-- AdminHooks: installs the real game implementations behind core Admin's built-in commands
-- (`/pfs cash 1000`, `/pfs give mochi_legs Gold` for a part, `/pfs give fig:mochi+ember+pixel`
-- for a finished figure, `/pfs mult 3`, `/pfs lock 30`, `/pfs offline 3600`, `/pfs announce
-- text`, `/pfs health`) plus template-specific extras (`restock`, `steal`,
-- `rebirth`, `pass <key>`). Core re-checks admin status on every call; nothing here is reachable
-- by a non-admin.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Format = require(Shared.Format)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local GameState = require(script.Parent.GameState)
local PlotService = require(script.Parent.PlotService)
local IncomeService = require(script.Parent.IncomeService)
local SpawnService = require(script.Parent.SpawnService)
local AssemblyService = require(script.Parent.AssemblyService)
local LockService = require(script.Parent.LockService)
local RebirthService = require(script.Parent.RebirthService)
local SpinService = require(script.Parent.SpinService)
local TheftService = require(script.Parent.TheftService)

local AdminHooks = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	Admin: typeof(require(ServerScriptService.PFS.Server.Admin)),
	BuildHealth: typeof(require(ServerScriptService.PFS.Server.BuildHealth)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	Monetization: typeof(require(ServerScriptService.PFS.Server.Monetization)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
}

local TAG = "AdminHooks"

local deps: Deps? = nil
local started = false

local function findPlayer(name: string?): Player?
	if name == nil then
		return nil
	end
	local lowered = string.lower(name)
	for _, p in Players:GetPlayers() do
		if string.lower(p.Name) == lowered or string.lower(p.DisplayName) == lowered then
			return p
		end
	end
	for _, p in Players:GetPlayers() do
		if string.sub(string.lower(p.Name), 1, #lowered) == lowered then
			return p
		end
	end
	return nil
end

function AdminHooks.Init(dependencies: Deps)
	deps = dependencies
	local d = dependencies
	d.Admin.setHooks({
		addCash = function(player: Player, amount: number): number
			local balance = IncomeService.addCash(player, amount, "admin", "Onboarding")
			IncomeService.pushState(player)
			return balance
		end,
		giveItem = function(player: Player, itemKey: string, mutation: string?): boolean
			return SpawnService.give(player, itemKey, mutation)
		end,
		setMultiplier = function(player: Player, mult: number)
			IncomeService.setTempMult(player, mult)
			IncomeService.pushState(player)
		end,
		setLock = function(player: Player, seconds: number)
			LockService.setLockSeconds(player, seconds)
		end,
		simulateOffline = function(player: Player, seconds: number): number
			return IncomeService.applyOffline(player, seconds)
		end,
		announce = function(player: Player?, text: string)
			local payload = { text = text, kind = "info", seconds = 4 }
			if player then
				Remotes.Toast:FireClient(player, payload)
			else
				Remotes.Toast:FireAllClients(payload)
			end
		end,
		health = function(): string
			local report = d.BuildHealth.last() or d.BuildHealth.run()
			local data = d.DataService.report()
			return `{report.status} blockers={report.blockers} warnings={report.warnings} profiles={data.loaded} store={tostring(
				data.dataStoreState
			)}`
		end,
	})

	d.Admin.register("restock", function(): string?
		SpawnService.restockNow()
		return "restocked"
	end, "")
	d.Admin.register("spawnitem", function(_player, args): string?
		SpawnService.spawnOne(args[1])
		return `spawned{if args[1] then " " .. args[1] .. "+" else ""}`
	end, "[minRarity]")
	d.Admin.register("spinreset", function(player): string?
		return if SpinService.reset(player) then "free spin ready" else "spin reset failed"
	end, "")
	d.Admin.register("rebirth", function(player): string?
		return if RebirthService.grantFree(player, 1) then "rebirthed" else "rebirth failed"
	end, "")
	d.Admin.register("pass", function(player, args): string?
		local key = args[1]
		if key == nil then
			return "pass: key required"
		end
		d.Monetization.grantPassLocally(player, key)
		return `granted {key} (session only)`
	end, "<key>")
	d.Admin.register("steal", function(player, args): string?
		local plot = tonumber(args[1])
		local slot = tonumber(args[2]) or 1
		if plot == nil then
			return "steal <plot> [slot]"
		end
		local victim = PlotService.ownerOf(plot)
		if victim == nil then
			return "steal: plot has no owner"
		end
		local reason = TheftService.denyReason(player, victim, plot)
		if reason then
			return `steal denied: {reason}`
		end
		local item = IncomeService.itemAt(victim, slot)
		return `steal allowed: plot {plot} slot {slot} = {if item then item.key else "empty"}; use the pad prompt`
	end, "<plot> [slot]")
	d.Admin.register("profile", function(player, args): string?
		local target = findPlayer(args[1]) or player
		local profile = d.DataService.get(target)
		if profile == nil then
			return "profile: not loaded"
		end
		local pd = profile.Data :: GameState.Profile
		return `{target.Name}: cash={Format.abbrev(pd.Cash)} rebirths={pd.Rebirths} items={GameState.usedSlots(
			pd
		)} pocket={#pd.Pocket} newbie={tostring(TheftService.isNewbie(target))} underdog={tostring(
			TheftService.isUnderdog(target)
		)}`
	end, "[name]")
	d.Admin.register("wipe", function(player): string?
		d.DataService.update(player, function(raw)
			local pd = raw :: GameState.Profile
			pd.Cash = GameConfig.economy.startingCash
			pd.Rebirths = 0
			pd.Slots = {}
			pd.Pocket = {}
			pd.Workbench = {}
			pd.Index = {}
		end)
		AssemblyService.refresh(player)
		IncomeService.renderAll(player)
		IncomeService.recompute(player)
		IncomeService.pushState(player)
		return "wiped (session data; save to persist)"
	end, "")
end

function AdminHooks.Start()
	if started then
		return
	end
	started = true
	(deps :: Deps).Log.info(TAG, "hooks installed")
end

return AdminHooks
