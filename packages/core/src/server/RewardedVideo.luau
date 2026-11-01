--!strict
-- RewardedVideo: server-side wiring for Roblox rewarded video ads.
--
-- API verified against the Creator Hub AdService reference (Nov 1 2026) and
-- `.luau/globalTypes.d.luau`:
--   client : AdService:GetAdAvailabilityNowAsync(Enum.AdFormat.RewardedVideo)
--            -> { AdAvailabilityResult = Enum.AdAvailabilityResult.IsAvailable | ... }
--   server : AdService:CreateAdRewardFromDevProductId(devProductId) -> AdReward
--            AdService:ShowRewardedVideoAdAsync(player, reward, placementId?) -> Enum.ShowAdResult
--            (ShowCompleted | AdNotReady | AdAlreadyShowing | InternalError | ShowInterrupted
--             | InsufficientMemory)
--   grant  : Roblox issues the reward as a developer-product receipt through
--            MarketplaceService.ProcessReceipt with ProductPurchaseChannel.AdReward, so the
--            paid grant goes through Monetization's single ProcessReceipt (dedup, persist).
--
-- Two layers of verification therefore exist: the server observes ShowCompleted (no client
-- claim is trusted) AND the receipt channel is checked before the reward product's effect
-- runs. Policy: only players with AreAdsAllowed (13+, region) may be shown ads; a daily cap
-- per player per placement (default 10) is kept in the profile (`Data.AdViews`).
--
-- Rewards must be developer products worth ~3–10 Robux, never Robux, never a progress gate.

local AdService = game:GetService("AdService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local RewardedVideo = {}

export type Placement = {
	-- Placement key used in UI and analytics, e.g. "shop_cash", "revive".
	key: string,
	-- Developer product id that carries the reward (0 = unpublished placeholder).
	productId: number,
	-- Roblox placement id from the Creator Hub rewarded-video dashboard (optional).
	placementId: number?,
	-- Extra per-view effect once the receipt is verified (the product's effect also runs).
	reward: ((player: Player) -> ())?,
	-- Overrides the module default daily cap.
	dailyCap: number?,
}

export type Deps = {
	DataService: {
		get: (player: Player) -> any?,
		update: (player: Player, fn: (data: any) -> ()) -> boolean?,
	},
	Analytics: {
		custom: (player: Player, name: string, value: number?, fields: { [string]: any }?) -> (),
		economy: ((
			player: Player,
			flowType: string,
			currency: string,
			amount: number,
			endingBalance: number,
			transactionType: string,
			sku: string?,
			fields: { [string]: any }?
		) -> ())?,
	},
	Log: {
		info: (tag: string, msg: string, data: any?) -> (),
		warn: (tag: string, msg: string, data: any?) -> (),
		error: (tag: string, msg: string, data: any?) -> (),
	},
	Monetization: {
		areAdsAllowed: (player: Player) -> boolean,
	}?,
	Net: any?,
	Config: any?,
	AntiExploit: any?,
	RateLimiter: any?,
}

export type ShowResult =
	"completed"
	| "not_ready"
	| "already_showing"
	| "interrupted"
	| "error"
	| "ineligible"
	| "capped"
	| "disabled"

local TAG = "RewardedVideo"
local DEFAULT_DAILY_CAP = 10
-- Minimum seconds between two shows for one player (a completed 15–30s ad cannot fit faster).
local MIN_INTERVAL = 20

local placements: { [string]: Placement } = {}
local placementByProduct: { [number]: Placement } = {}
local deps: Deps? = nil
local enabled = true
local apiAvailable: boolean? = nil
local warnedUnavailable = false
local showing: { [Player]: boolean } = {}
local lastShow: { [Player]: number } = {}
local rewardCache: { [number]: any } = {}
local onRewardedListeners: { (player: Player, placement: Placement) -> () } = {}

local AD_REWARD_CHANNEL: Enum.ProductPurchaseChannel? = (function()
	local okEnum, value = pcall(function()
		return (Enum :: any).ProductPurchaseChannel.AdReward
	end)
	return if okEnum then value else nil
end)()

local function requireDeps(): Deps
	if deps == nil then
		error("RewardedVideo.Init must run before use", 3)
	end
	return deps :: Deps
end

local function dayKey(): string
	return tostring(math.floor(os.time() / 86400))
end

-- Checks the AdService methods exist in this engine build. Never throws.
local function probeApi(): boolean
	if apiAvailable ~= nil then
		return apiAvailable :: boolean
	end
	local okProbe, result = pcall(function()
		local svc: any = AdService
		return type(svc.CreateAdRewardFromDevProductId) == "function"
			and type(svc.ShowRewardedVideoAdAsync) == "function"
	end)
	apiAvailable = okProbe and result == true
	if not apiAvailable and not warnedUnavailable then
		warnedUnavailable = true
		requireDeps().Log.warn(
			TAG,
			"AdService rewarded-video API unavailable; placements are no-ops"
		)
	end
	return apiAvailable :: boolean
end

--------------------------------------------------------------------------------
-- Caps
--------------------------------------------------------------------------------

local function viewsToday(player: Player, key: string): number
	local d = requireDeps()
	local profile = d.DataService.get(player)
	if profile == nil or type(profile.Data) ~= "table" then
		return 0
	end
	local views = profile.Data.AdViews
	if type(views) ~= "table" or views.day ~= dayKey() then
		return 0
	end
	local n = views[key]
	return if type(n) == "number" then n else 0
end

local function bumpViews(player: Player, key: string)
	local d = requireDeps()
	local today = dayKey()
	pcall(d.DataService.update, player, function(data: any)
		if type(data) ~= "table" then
			return
		end
		if type(data.AdViews) ~= "table" or data.AdViews.day ~= today then
			data.AdViews = { day = today }
		end
		data.AdViews[key] = (if type(data.AdViews[key]) == "number" then data.AdViews[key] else 0)
			+ 1
	end)
end

function RewardedVideo.remainingToday(player: Player, key: string): number
	local placement = placements[key]
	if placement == nil then
		return 0
	end
	local cap = placement.dailyCap or DEFAULT_DAILY_CAP
	return math.max(0, cap - viewsToday(player, key))
end

--------------------------------------------------------------------------------
-- Eligibility
--------------------------------------------------------------------------------

-- Policy + feature + API availability for this player (13+ via PolicyService AreAdsAllowed).
function RewardedVideo.isAvailable(player: Player, key: string?): boolean
	if not enabled or deps == nil then
		return false
	end
	if not probeApi() then
		return false
	end
	local d = requireDeps()
	if d.Monetization == nil then
		return false
	end
	if not d.Monetization.areAdsAllowed(player) then
		return false
	end
	if key ~= nil then
		local placement = placements[key]
		if placement == nil or placement.productId <= 0 then
			return false
		end
		if RewardedVideo.remainingToday(player, key) <= 0 then
			return false
		end
	end
	return true
end

-- Alias from the ARCHITECTURE contract.
function RewardedVideo.canShow(player: Player, key: string?): boolean
	return RewardedVideo.isAvailable(player, key)
end

--------------------------------------------------------------------------------
-- Show
--------------------------------------------------------------------------------

local function getReward(productId: number): any?
	local cached = rewardCache[productId]
	if cached ~= nil then
		return cached
	end
	local okCreate, reward = pcall(function()
		return AdService:CreateAdRewardFromDevProductId(productId)
	end)
	if not okCreate then
		requireDeps().Log.warn(
			TAG,
			"CreateAdRewardFromDevProductId failed",
			{ productId = productId, err = tostring(reward) }
		)
		return nil
	end
	rewardCache[productId] = reward
	return reward
end

-- Show the ad for `key` to `player` (call from a Net handler after the client's button).
-- Yields until the ad closes. The reward itself arrives via ProcessReceipt (AdReward channel).
function RewardedVideo.show(player: Player, key: string): ShowResult
	local d = requireDeps()
	local placement = placements[key]
	if placement == nil then
		d.Log.warn(TAG, "show for unknown placement", { key = key })
		return "error"
	end
	if not enabled then
		return "disabled"
	end
	if not probeApi() then
		return "error"
	end
	if not RewardedVideo.isAvailable(player) then
		d.Analytics.custom(player, "RewardedVideoFailed", 1, { key = key, reason = "ineligible" })
		return "ineligible"
	end
	if RewardedVideo.remainingToday(player, key) <= 0 then
		d.Analytics.custom(player, "RewardedVideoCapped", 1, { key = key })
		return "capped"
	end
	if showing[player] then
		return "already_showing"
	end
	local now = os.clock()
	if now - (lastShow[player] or -math.huge) < MIN_INTERVAL then
		if d.AntiExploit ~= nil and type(d.AntiExploit.flag) == "function" then
			pcall(d.AntiExploit.flag, player, "rewarded_video_spam", 5)
		end
		return "not_ready"
	end
	local reward = getReward(placement.productId)
	if reward == nil then
		return "error"
	end

	showing[player] = true
	lastShow[player] = now
	d.Analytics.custom(player, "RewardedVideoShown", 1, { key = key })
	local okShow, result = pcall(function()
		return AdService:ShowRewardedVideoAdAsync(player, reward, placement.placementId)
	end)
	showing[player] = nil
	if not okShow then
		d.Log.warn(TAG, "ShowRewardedVideoAdAsync errored", { key = key, err = tostring(result) })
		d.Analytics.custom(player, "RewardedVideoFailed", 1, { key = key, reason = "error" })
		return "error"
	end

	local outcome: ShowResult = "error"
	if result == Enum.ShowAdResult.ShowCompleted then
		outcome = "completed"
	elseif result == Enum.ShowAdResult.AdNotReady then
		outcome = "not_ready"
	elseif result == Enum.ShowAdResult.AdAlreadyShowing then
		outcome = "already_showing"
	elseif result == Enum.ShowAdResult.ShowInterrupted then
		outcome = "interrupted"
	end
	if outcome == "completed" then
		-- Count the view now; the paid grant lands via ProcessReceipt (AdReward channel).
		bumpViews(player, key)
		d.Log.info(TAG, "ad completed", { userId = player.UserId, key = key })
	else
		d.Analytics.custom(player, "RewardedVideoFailed", 1, { key = key, reason = outcome })
	end
	return outcome
end

-- Called by the reward product's grant path once Monetization has verified the receipt.
-- Returns true when the receipt came through the ad channel for a known placement; the
-- caller (the product's onPurchase) should only pay when this is true.
function RewardedVideo.verifyReceipt(player: Player, receipt: { [string]: any }): boolean
	local d = requireDeps()
	local placement = placementByProduct[receipt.ProductId]
	if placement == nil then
		return false
	end
	if AD_REWARD_CHANNEL ~= nil and receipt.ProductPurchaseChannel ~= AD_REWARD_CHANNEL then
		-- A real Robux purchase of the ad-reward product (price 0 products cannot be bought,
		-- but guard anyway) is not an ad view: do not count it as one.
		d.Log.warn(TAG, "reward product receipt outside AdReward channel", { key = placement.key })
		return false
	end
	if placement.reward ~= nil then
		local hook = placement.reward :: (Player) -> ()
		local okReward, err = pcall(function()
			hook(player)
		end)
		if not okReward then
			d.Log.error(
				TAG,
				"placement reward hook failed",
				{ key = placement.key, err = tostring(err) }
			)
		end
	end
	d.Analytics.custom(player, "RewardedVideoRewarded", 1, { key = placement.key })
	if d.Analytics.economy ~= nil then
		d.Analytics.economy(player, "Source", "AdView", 1, 0, "TimedReward", placement.key, nil)
	end
	for _, fn in onRewardedListeners do
		task.spawn(fn, player, placement)
	end
	return true
end

-- A product `onPurchase` that pays via `fn` only for verified ad receipts.
function RewardedVideo.grantFor(
	key: string,
	fn: (player: Player) -> boolean
): (player: Player, product: any, receipt: any?) -> boolean
	return function(player: Player, _product: any, receipt: any?): boolean
		local placement = placements[key]
		if placement == nil then
			return false
		end
		if receipt ~= nil and not RewardedVideo.verifyReceipt(player, receipt) then
			return false
		end
		return fn(player) == true
	end
end

-- applyGrant-shaped variant (receipt contract 2026-11): `fn(data, player)` runs inside the
-- receipt's DataService.update and must not yield or call DataService. Pays only for receipts
-- verified as ad views.
function RewardedVideo.applyGrantFor(
	key: string,
	fn: (data: any, player: Player) -> boolean
): (
	data: any,
	player: Player,
	product: any,
	receipt: any?
) -> boolean
	return function(data: any, player: Player, _product: any, receipt: any?): boolean
		local placement = placements[key]
		if placement == nil then
			return false
		end
		if receipt ~= nil and not RewardedVideo.verifyReceipt(player, receipt) then
			return false
		end
		return fn(data, player) == true
	end
end

function RewardedVideo.onRewarded(fn: (player: Player, placement: Placement) -> ()): () -> ()
	table.insert(onRewardedListeners, fn)
	return function()
		local i = table.find(onRewardedListeners, fn)
		if i then
			table.remove(onRewardedListeners, i)
		end
	end
end

function RewardedVideo.placement(key: string): Placement?
	return placements[key]
end

function RewardedVideo.placementForProduct(productId: number): Placement?
	return placementByProduct[productId]
end

function RewardedVideo.setEnabled(value: boolean)
	enabled = value
end

--------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------

function RewardedVideo.Init(list: { Placement }, dependencies: Deps)
	assert(type(list) == "table", "RewardedVideo.Init: placements required")
	assert(
		type(dependencies) == "table" and dependencies.Log ~= nil,
		"RewardedVideo.Init: deps.Log required"
	)
	deps = dependencies
	table.clear(placements)
	table.clear(placementByProduct)
	for _, placement in list do
		assert(
			type(placement.key) == "string" and #placement.key > 0,
			"RewardedVideo placement key required"
		)
		assert(type(placement.productId) == "number", "RewardedVideo placement productId required")
		if placements[placement.key] ~= nil then
			error(`RewardedVideo.Init: duplicate placement key "{placement.key}"`)
		end
		placements[placement.key] = placement
		if placement.productId > 0 then
			placementByProduct[placement.productId] = placement
		else
			dependencies.Log.warn(
				TAG,
				"placement has productId 0 (unpublished)",
				{ key = placement.key }
			)
		end
	end
	if dependencies.Monetization == nil then
		dependencies.Log.warn(TAG, "deps.Monetization missing: ads will never be available")
	end
end

function RewardedVideo.Start()
	local d = requireDeps()
	probeApi()
	Players.PlayerRemoving:Connect(function(player: Player)
		showing[player] = nil
		lastShow[player] = nil
	end)
	if RunService:IsStudio() then
		d.Log.info(TAG, "Studio: rewarded video shows test ads only")
	end
	local n = 0
	for _ in placements do
		n += 1
	end
	d.Log.info(TAG, "started", { placements = n, api = apiAvailable })
end

function RewardedVideo.reset()
	table.clear(placements)
	table.clear(placementByProduct)
	deps = nil
	enabled = true
	apiAvailable = nil
	warnedUnavailable = false
	table.clear(showing)
	table.clear(lastShow)
	table.clear(rewardCache)
	table.clear(onRewardedListeners)
end

return RewardedVideo
