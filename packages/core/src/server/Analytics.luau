--!strict
-- Analytics: thin, pcall-wrapped facade over Roblox AnalyticsService so a malformed call or a
-- service hiccup can never break gameplay. Every argument is clamped to Roblox's documented
-- limits before the call (names <= 50 chars, step 1..100, custom fields <= 3 keys). Disabled by
-- default in Studio (see `Analytics.setEnabled`); every event is still logged at info level so
-- playtests show the funnel in the output window.
--
-- Event names come from shared/AnalyticsEvents (owned by the gameplay half); this module only
-- knows the Roblox API shapes.

local AnalyticsService = game:GetService("AnalyticsService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Log = require(Shared.Log)
local Config = require(Shared.Config)

local Analytics = {}

local TAG = "Analytics"
local MAX_NAME = 50
local MAX_SKU = 50
local MAX_CUSTOM_FIELDS = 3
local MAX_CUSTOM_VALUE = 50
local MAX_FUNNEL_STEP = 100

export type FlowType = "Source" | "Sink"
export type ProgressionStatus = "Start" | "Complete" | "Fail"
export type CustomFields = { [string]: any }?

local enabled = not RunService:IsStudio() or Config.getBool("analytics.enabledInStudio", false)
local sent = 0
local failed = 0

local function clampName(name: any, fallback: string): string
	if typeof(name) ~= "string" or #name == 0 then
		return fallback
	end
	if #name > MAX_NAME then
		return string.sub(name, 1, MAX_NAME)
	end
	return name
end

local function finiteNumber(value: any, fallback: number): number
	if typeof(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
		return fallback
	end
	return value
end

local function isLivePlayer(player: any): boolean
	return typeof(player) == "Instance" and player:IsA("Player") and player.Parent ~= nil
end

-- Roblox custom fields: up to three keys, each mapped to Enum.AnalyticsCustomFieldKeys, string
-- values <= 50 chars. We accept a plain table and map the first three keys in sorted order.
local function toCustomFields(fields: CustomFields): { [string]: any }?
	if fields == nil then
		return nil
	end
	local keys = {}
	for key in fields do
		table.insert(keys, key)
	end
	table.sort(keys)
	local out: { [string]: any } = {}
	local slots = {
		Enum.AnalyticsCustomFieldKeys.CustomField01,
		Enum.AnalyticsCustomFieldKeys.CustomField02,
		Enum.AnalyticsCustomFieldKeys.CustomField03,
	}
	for index, key in keys do
		if index > MAX_CUSTOM_FIELDS then
			break
		end
		local value = tostring(fields[key])
		if #value > MAX_CUSTOM_VALUE then
			value = string.sub(value, 1, MAX_CUSTOM_VALUE)
		end
		out[slots[index].Name] = value
	end
	return out
end

local function send(kind: string, player: Player, detail: { [string]: any }, call: () -> ())
	detail.userId = player.UserId
	Log.info(TAG, kind, detail)
	if not enabled then
		return
	end
	local ok, err: any = pcall(call)
	if ok then
		sent += 1
	else
		failed += 1
		detail.err = tostring(err)
		Log.warn(TAG, `{kind} failed`, detail)
	end
end

-- Studio defaults to off. Pass true to test against the live AnalyticsService from Studio
-- (needs API access enabled on the place).
function Analytics.setEnabled(value: boolean)
	enabled = value
end

function Analytics.isEnabled(): boolean
	return enabled
end

-- Onboarding funnel (the one Roblox charts under "Onboarding"). Steps are 1..100 and must be
-- reported in order per player; Roblox dedups repeats itself.
function Analytics.funnel(player: Player, step: number, stepName: string)
	if not isLivePlayer(player) then
		return
	end
	local stepNumber = math.clamp(math.floor(finiteNumber(step, 1)), 1, MAX_FUNNEL_STEP)
	local name = clampName(stepName, `step_{stepNumber}`)
	send("funnel", player, { step = stepNumber, name = name }, function()
		AnalyticsService:LogOnboardingFunnelStepEvent(player, stepNumber, name)
	end)
end

-- A named (non-onboarding) funnel, e.g. "shop_purchase": open -> select -> confirm.
-- `sessionId` groups the steps of one attempt; pass the same id for every step of a run.
function Analytics.funnelStep(
	player: Player,
	funnelName: string,
	sessionId: string?,
	step: number,
	stepName: string,
	fields: CustomFields
)
	if not isLivePlayer(player) then
		return
	end
	local funnel = clampName(funnelName, "funnel")
	local stepNumber = math.clamp(math.floor(finiteNumber(step, 1)), 1, MAX_FUNNEL_STEP)
	local name = clampName(stepName, `step_{stepNumber}`)
	local custom = toCustomFields(fields)
	send("funnelStep", player, { funnel = funnel, step = stepNumber, name = name }, function()
		AnalyticsService:LogFunnelStepEvent(player, funnel, sessionId, stepNumber, name, custom)
	end)
end

-- Economy: `transactionType` is one of Enum.AnalyticsEconomyTransactionType names
-- ("IAP", "Shop", "Gameplay", "ContextualPurchase", "TimedReward", "Onboarding") or any custom
-- string <= 50 chars.
function Analytics.economy(
	player: Player,
	flowType: FlowType,
	currency: string,
	amount: number,
	endingBalance: number,
	transactionType: string,
	itemSku: string?,
	fields: CustomFields
)
	if not isLivePlayer(player) then
		return
	end
	local flow = if flowType == "Sink"
		then Enum.AnalyticsEconomyFlowType.Sink
		else Enum.AnalyticsEconomyFlowType.Source
	local currencyName = clampName(currency, "Cash")
	local amountValue = math.max(0, math.floor(finiteNumber(amount, 0)))
	local balanceValue = math.max(0, math.floor(finiteNumber(endingBalance, 0)))
	local transaction = clampName(transactionType, "Gameplay")
	local sku = if itemSku ~= nil then string.sub(tostring(itemSku), 1, MAX_SKU) else nil
	local custom = toCustomFields(fields)
	send("economy", player, {
		flow = flowType,
		currency = currencyName,
		amount = amountValue,
		balance = balanceValue,
		transaction = transaction,
		sku = sku,
	}, function()
		AnalyticsService:LogEconomyEvent(
			player,
			flow,
			currencyName,
			amountValue,
			balanceValue,
			transaction,
			sku,
			custom
		)
	end)
end

-- Custom event with an optional numeric value (defaults to 1 so counts chart cleanly).
function Analytics.custom(player: Player, name: string, value: number?, fields: CustomFields)
	if not isLivePlayer(player) then
		return
	end
	local eventName = clampName(name, "custom")
	local eventValue = finiteNumber(value, 1)
	local custom = toCustomFields(fields)
	send("custom", player, { name = eventName, value = eventValue }, function()
		AnalyticsService:LogCustomEvent(player, eventName, eventValue, custom)
	end)
end

-- Progression along a named path (e.g. "rebirth", "zone"). `level` is 1-based.
function Analytics.progression(
	player: Player,
	pathName: string,
	status: ProgressionStatus,
	level: number,
	levelName: string?,
	fields: CustomFields
)
	if not isLivePlayer(player) then
		return
	end
	local name = clampName(pathName, "progression")
	local levelValue = math.max(1, math.floor(finiteNumber(level, 1)))
	local statusEnum = if status == "Complete"
		then Enum.AnalyticsProgressionType.Complete
		elseif status == "Fail" then Enum.AnalyticsProgressionType.Fail
		else Enum.AnalyticsProgressionType.Start
	local label = if levelName ~= nil then clampName(levelName, "") else nil
	local custom = toCustomFields(fields)
	send("progression", player, { path = name, status = status, level = levelValue }, function()
		AnalyticsService:LogProgressionEvent(player, name, statusEnum, levelValue, label, custom)
	end)
end

-- Counters for BuildHealth / Admin `!health`.
function Analytics.stats(): { sent: number, failed: number, enabled: boolean }
	return { sent = sent, failed = failed, enabled = enabled }
end

function Analytics.Init()
	-- Nothing to wire; present for the Init/Start lifecycle.
end

function Analytics.Start()
	Log.info(TAG, "started", { enabled = enabled, studio = RunService:IsStudio() })
end

return Analytics
