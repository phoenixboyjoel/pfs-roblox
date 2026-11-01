--!strict
-- BuildHealth: boot-time self-check. Verifies the things that silently break a live server
-- (a service that never started, a remote defined on one side only, a placeholder product id,
-- the wrong avatar type, DataStore access) and publishes the verdict two ways:
--
--   * `ServerScriptService:GetAttribute("BuildHealth")` = "RELEASE READY" | "PLAYTEST READY" |
--     "NOT RELEASE READY" plus `BuildHealthReport` (JSON) — what the Studio MCP playtest reads.
--   * Log output `[PFS][BuildHealth] ...` and the Log ring buffer for Admin `!health`.
--
-- The game registers what it expects via `BuildHealth.expectServices`, `expectRemotes`,
-- `expectProducts` and `addCheck`; `BuildHealth.Start()` runs the suite 5s after boot and every
-- 60s after that. Nothing here throws: a health check that crashes the server is worse than
-- the bug it would have reported.

local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local StarterPlayer = game:GetService("StarterPlayer")
local TextChatService = game:GetService("TextChatService")

local Shared = ReplicatedStorage.PFS.Shared
local Log = require(Shared.Log)
local Net = require(Shared.Net)
local Config = require(Shared.Config)

local BuildHealth = {}

local TAG = "BuildHealth"
local ATTRIBUTE_STATUS = "BuildHealth"
local ATTRIBUTE_REPORT = "BuildHealthReport"
local FIRST_RUN_DELAY = 5
local REFRESH_SECONDS = 60
local MAX_LINES = 6

export type Severity = "BLOCKER" | "WARN"
export type Issue = { severity: Severity, message: string }
export type Status = "RELEASE READY" | "PLAYTEST READY" | "NOT RELEASE READY"
export type Report = {
	status: Status,
	blockers: number,
	warnings: number,
	issues: { Issue },
	lines: { string },
	at: number,
}

export type Check = (addIssue: (severity: Severity, message: string) -> ()) -> ()

local expectedServices: { [string]: boolean } = {}
local startedServices: { [string]: boolean } = {}
local expectedRemotes: { string } = {}
local expectedProducts: { { key: string, id: number } } = {}
local customChecks: { { name: string, fn: Check } } = {}
local lastReport: Report? = nil
local started = false

-- Registration (call from Bootstrap before Start) -----------------------------------------

function BuildHealth.expectServices(names: { string })
	for _, name in names do
		expectedServices[name] = true
	end
end

-- Bootstrap calls this after each service's Start() succeeds.
function BuildHealth.markStarted(name: string)
	startedServices[name] = true
end

function BuildHealth.expectRemotes(names: { string })
	for _, name in names do
		table.insert(expectedRemotes, name)
	end
end

function BuildHealth.expectProducts(products: { { key: string, id: number } })
	for _, product in products do
		table.insert(expectedProducts, { key = product.key, id = product.id })
	end
end

function BuildHealth.addCheck(name: string, fn: Check)
	table.insert(customChecks, { name = name, fn = fn })
end

-- Checks ----------------------------------------------------------------------------------

local function runCoreChecks(addIssue: (Severity, string) -> ())
	for name in expectedServices do
		if not startedServices[name] then
			addIssue("BLOCKER", `Service not started: {name}`)
		end
	end

	local missingRemotes = Net.ready()
	for _, name in missingRemotes do
		addIssue("BLOCKER", `Remote missing instance: {name}`)
	end
	local defined: { [string]: boolean } = {}
	for _, name in Net.names() do
		defined[name] = true
	end
	for _, name in expectedRemotes do
		if not defined[name] then
			addIssue("BLOCKER", `Remote not defined: {name}`)
		end
	end

	local placeholders = 0
	for _, product in expectedProducts do
		if typeof(product.id) ~= "number" or product.id <= 0 then
			placeholders += 1
		end
	end
	if placeholders > 0 then
		-- A published place (GameConfig game.placeId set) with an id-0 product ships a dead
		-- shop button: BLOCKER. Unpublished prototypes / Studio: WARN (review P2-11).
		local published = Config.getNumber("game.placeId", 0) ~= 0
		addIssue(
			if published then "BLOCKER" else "WARN",
			`Placeholder product ids: {placeholders}{if published
				then " (game.placeId is set: paste the Creator Hub ids)"
				else ""}`
		)
	end

	-- A-4: R15 only.
	local avatarOk, avatarErr: any = pcall(function()
		if StarterPlayer.GameSettingsAvatar ~= Enum.GameAvatarType.R15 then
			addIssue(
				"BLOCKER",
				`Avatar type is {StarterPlayer.GameSettingsAvatar.Name}, must be R15`
			)
		end
	end)
	if not avatarOk then
		addIssue("WARN", `Could not read avatar type: {tostring(avatarErr)}`)
	end

	-- A-4: TextChatService only.
	local chatOk, chatErr: any = pcall(function()
		if TextChatService.ChatVersion ~= Enum.ChatVersion.TextChatService then
			addIssue("BLOCKER", "ChatVersion is LegacyChatService, must be TextChatService")
		end
	end)
	if not chatOk then
		addIssue("WARN", `Could not read ChatVersion: {tostring(chatErr)}`)
	end

	if game.PlaceId == 0 and not RunService:IsStudio() then
		addIssue("BLOCKER", "PlaceId is 0 outside Studio")
	end
	if Config.getNumber("game.placeId", 0) ~= 0 and game.PlaceId ~= 0 then
		if Config.getNumber("game.placeId", 0) ~= game.PlaceId then
			addIssue(
				"WARN",
				`GameConfig.game.placeId {Config.get("game.placeId")} != live {game.PlaceId}`
			)
		end
	end
	if not Config.isLoaded() then
		addIssue("WARN", "Config.load never called; running on core defaults")
	end

	local admins = Config.get("admin.userIds")
	if typeof(admins) ~= "table" or #admins == 0 then
		addIssue("WARN", "No admin user ids configured")
	end

	local errors = Log.count("error")
	if errors > 0 then
		addIssue("WARN", `{errors} error log entries since boot`)
	end
end

local function runCustomChecks(addIssue: (Severity, string) -> ())
	for _, check in customChecks do
		local ok, err: any = pcall(check.fn, addIssue)
		if not ok then
			addIssue("WARN", `Check "{check.name}" threw: {tostring(err)}`)
		end
	end
end

function BuildHealth.run(): Report
	local issues: { Issue } = {}
	local function addIssue(severity: Severity, message: string)
		table.insert(issues, { severity = severity, message = message })
	end
	runCoreChecks(addIssue)
	runCustomChecks(addIssue)

	local blockers, warnings = 0, 0
	for _, issue in issues do
		if issue.severity == "BLOCKER" then
			blockers += 1
		else
			warnings += 1
		end
	end
	local status: Status = if blockers > 0
		then "NOT RELEASE READY"
		elseif warnings > 0 then "PLAYTEST READY"
		else "RELEASE READY"

	local lines = { `BUILD HEALTH: {status}`, `Blockers {blockers} | Warnings {warnings}` }
	for index, issue in issues do
		if index > MAX_LINES then
			table.insert(lines, `+{#issues - MAX_LINES} more`)
			break
		end
		table.insert(lines, `{issue.severity}: {issue.message}`)
	end

	local report: Report = {
		status = status,
		blockers = blockers,
		warnings = warnings,
		issues = issues,
		lines = lines,
		at = os.time(),
	}
	lastReport = report
	BuildHealth.publish(report)
	return report
end

function BuildHealth.publish(report: Report)
	pcall(function()
		ServerScriptService:SetAttribute(ATTRIBUTE_STATUS, report.status)
		local encoded = HttpService:JSONEncode({
			status = report.status,
			blockers = report.blockers,
			warnings = report.warnings,
			issues = report.issues,
			at = report.at,
		})
		-- Attributes cap strings well above this, but keep the MCP read cheap.
		if #encoded > 4000 then
			encoded = string.sub(encoded, 1, 3997) .. "..."
		end
		ServerScriptService:SetAttribute(ATTRIBUTE_REPORT, encoded)
	end)
	local summary = table.concat(report.lines, " | ")
	if report.blockers > 0 then
		Log.warn(TAG, summary)
	else
		Log.info(TAG, summary)
	end
end

function BuildHealth.last(): Report?
	return lastReport
end

function BuildHealth.Init()
	-- Nothing to wire; present for the Init/Start lifecycle.
end

function BuildHealth.Start()
	if started then
		return
	end
	started = true
	task.delay(FIRST_RUN_DELAY, function()
		BuildHealth.run()
		while true do
			task.wait(REFRESH_SECONDS)
			BuildHealth.run()
		end
	end)
end

return BuildHealth
