--!strict
-- AnalyticsEvents: the single source of event names passed to `Analytics` so Creator Hub
-- dashboards never drift between prototypes. Frozen; add a name here before logging it.
--
-- Funnel steps are ordered: `Analytics.funnel(player, step, name)` uses the index as the
-- step number, so never reorder, only append.

local AnalyticsEvents = {}

-- Onboarding funnel (LogOnboardingFunnelStepEvent). Index = step number.
AnalyticsEvents.Funnel = table.freeze({
	"Spawned",
	"FirstPurchase",
	"FirstPlace",
	"FirstTheft",
	"FirstRebirth",
	"FirstRobux",
})

AnalyticsEvents.FunnelStep = table.freeze({
	Spawned = 1,
	FirstPurchase = 2,
	FirstPlace = 3,
	FirstTheft = 4,
	FirstRebirth = 5,
	FirstRobux = 6,
})

-- Currency names (LogEconomyEvent currencyType).
AnalyticsEvents.Currency = table.freeze({
	Cash = "Cash",
	Gems = "Gems",
	LuckRolls = "LuckRolls",
})

-- Economy transaction types. Values are Enum.AnalyticsEconomyTransactionType names, which
-- Analytics resolves to the enum on the server; strings keep this module Lune-safe.
AnalyticsEvents.Transaction = table.freeze({
	IAP = "IAP",
	Shop = "Shop",
	Gameplay = "Gameplay",
	ContextualPurchase = "ContextualPurchase",
	TimedReward = "TimedReward",
	Onboarding = "Onboarding",
})

-- Economy flow type names (Enum.AnalyticsEconomyFlowType).
AnalyticsEvents.Flow = table.freeze({
	Source = "Source",
	Sink = "Sink",
})

-- Item SKU labels for economy events (the `sku` argument). Products use their catalog key.
AnalyticsEvents.Sku = table.freeze({
	Income = "income",
	Offline = "offline",
	Theft = "theft",
	Stolen = "stolen",
	Rebirth = "rebirth",
	ItemBuy = "item_buy",
	Code = "code",
	GroupReward = "group_reward",
	Admin = "admin",
	RewardedVideo = "rewarded_video",
	Starter = "starter",
})

-- Custom events (LogCustomEvent).
AnalyticsEvents.Custom = table.freeze({
	AdminCommand = "AdminCommand",
	JoinedFromEvent = "JoinedFromEvent",
	LiveOpsStarted = "LiveOpsStarted",
	LiveOpsEnded = "LiveOpsEnded",
	PassPurchased = "PassPurchased",
	ProductGranted = "ProductGranted",
	ProductGrantFailed = "ProductGrantFailed",
	ReceiptDuplicate = "ReceiptDuplicate",
	PaidRandomBlocked = "PaidRandomBlocked",
	RewardedVideoShown = "RewardedVideoShown",
	RewardedVideoRewarded = "RewardedVideoRewarded",
	RewardedVideoFailed = "RewardedVideoFailed",
	RewardedVideoCapped = "RewardedVideoCapped",
	GroupPerkGranted = "GroupPerkGranted",
	LeaderboardSubmit = "LeaderboardSubmit",
	LockActivated = "LockActivated",
	LockExpired = "LockExpired",
	TheftStarted = "TheftStarted",
	TheftDelivered = "TheftDelivered",
	TheftFoiled = "TheftFoiled",
	RestockSeen = "RestockSeen",
	SecretRolled = "SecretRolled",
	CodeRedeemed = "CodeRedeemed",
	SessionMinutes = "SessionMinutes",
})

-- Progression paths (LogProgressionEvent progressionPathName).
AnalyticsEvents.Progression = table.freeze({
	Rebirth = "Rebirth",
	PlotSlots = "PlotSlots",
	Index = "Index",
	Region = "Region",
})

-- Progression statuses (Enum.AnalyticsProgressionType names).
AnalyticsEvents.Status = table.freeze({
	Start = "Start",
	Complete = "Complete",
	Fail = "Fail",
})

-- True when `name` is a registered custom event (BuildHealth can audit call sites).
function AnalyticsEvents.isCustom(name: string): boolean
	for _, value in AnalyticsEvents.Custom do
		if value == name then
			return true
		end
	end
	return false
end

function AnalyticsEvents.funnelIndex(name: string): number?
	return AnalyticsEvents.FunnelStep[name]
end

return table.freeze(AnalyticsEvents)
