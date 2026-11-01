--!strict
-- Monetization: the one ProcessReceipt for the place, gamepass ownership cache, policy gates.
--
-- Dependencies arrive through `deps` so this module never requires DataService/Analytics at
-- load time (unit-testable, load-order-proof). Receipt contract (2026-11, review P0-3; see
-- shared/Receipts.luau and docs/BACKLOG.md):
--   * ONE DataService.update writes `Receipts[id] = { at, granted = false }`, runs the
--     product's `applyGrant(data, ...)` and sets `granted = true`. A save therefore contains
--     either nothing, a pending record (effect not applied -> the retry re-runs the grant), or
--     the effect plus a granted record. `afterGrant` (render/toasts) runs after the commit.
--   * PurchaseGranted is returned ONLY once LastSavedData holds the id with granted == true
--     (bounded wait; otherwise NotProcessedYet and Roblox retries; the retry sees "granted"
--     in memory and only waits for the save).
--   * `forgetReceipt` runs only when the grant DEFINITIVELY failed (policy block, no handler,
--     hook returned false/errored). Never after a success, never because the player left.
--   * Unknown product ids: always NotProcessedYet (a newer build or a mistyped id must never
--     lose a real purchase), logged as ERROR once per receipt per server. Only ids on
--     `monetization.retiredProductIds` in GameConfig are acknowledged, with an ERROR log
--     (verification 2026-11-01, P0-3 P2; Receipts.unknownProductDecision).
--   * Gamepass ownership: one `UserOwnsGamePassAsync` per player per pass per session, cached,
--     refreshed on PromptGamePassPurchaseFinished and recorded in profile.Data.Passes.
--   * PolicyService paid-random gate fails CLOSED (restricted) when the API errors.

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PolicyService = game:GetService("PolicyService")
local RunService = game:GetService("RunService")

local Receipts = require(ReplicatedStorage.PFS.Shared.Receipts)
local Config = require(ReplicatedStorage.PFS.Shared.Config)

local Monetization = {}

export type Pass = {
	key: string,
	id: number,
	name: string,
	priceHint: number,
	kind: "pass",
	grant: { [string]: any },
	onGrant: ((player: Player, pass: Pass) -> ())?,
}

export type Product = {
	key: string,
	id: number,
	name: string,
	priceHint: number,
	kind: "product",
	effect: { [string]: any },
	paidRandom: boolean?,
	adReward: boolean?,
	-- Preferred: applied inside the receipt's DataService.update (no yields, no DataService).
	applyGrant: ((data: any, player: Player, product: Product, receipt: any?) -> boolean)?,
	afterGrant: ((player: Player, product: Product, receipt: any?) -> ())?,
	-- Legacy: called as onPurchase(player, product, receipt?); not atomic with the receipt.
	onPurchase: ((player: Player, product: Product, receipt: any?) -> boolean)?,
}

export type Catalog = {
	passes: { Pass },
	products: { Product },
	byKey: { [string]: Pass | Product },
	byPassId: { [number]: Pass },
	byProductId: { [number]: Product },
}

export type Deps = {
	DataService: {
		get: (player: Player) -> any?,
		update: (player: Player, fn: (data: any) -> ()) -> boolean?,
		-- Returns TRUE when the purchaseId was already recorded (DataService contract).
		recordReceipt: ((player: Player, purchaseId: string) -> boolean)?,
		forgetReceipt: ((player: Player, purchaseId: string) -> ())?,
		isReceiptPersisted: ((player: Player, purchaseId: string) -> boolean)?,
		save: ((player: Player) -> any)?,
		onLoaded: ((fn: (player: Player, profile: any) -> ()) -> any)?,
	},
	Analytics: {
		economy: (
			player: Player,
			flowType: string,
			currency: string,
			amount: number,
			endingBalance: number,
			transactionType: string,
			sku: string?,
			fields: { [string]: any }?
		) -> (),
		custom: (player: Player, name: string, value: number?, fields: { [string]: any }?) -> (),
		funnel: ((player: Player, step: number, name: string) -> ())?,
	},
	Log: {
		info: (tag: string, msg: string, data: any?) -> (),
		warn: (tag: string, msg: string, data: any?) -> (),
		error: (tag: string, msg: string, data: any?) -> (),
	},
	Net: any?,
	Config: any?,
	AntiExploit: any?,
	RateLimiter: any?,
}

export type ReceiptInfo = {
	PurchaseId: string,
	PlayerId: number,
	ProductId: number,
	PlaceIdWherePurchased: number?,
	CurrencySpent: number?,
	CurrencyType: Enum.CurrencyType?,
	ProductPurchaseChannel: Enum.ProductPurchaseChannel?,
}

export type GrantFn = (player: Player, product: Product, receipt: ReceiptInfo) -> boolean

local TAG = "Monetization"
-- Bounded wait for the receipt to reach the DataStore before PurchaseGranted (ProfileStore
-- saves are async). 10 x 0.5s = 5s; Roblox retries the receipt if we return NotProcessedYet.
local PERSIST_WAIT_TICKS = 10
local PERSIST_WAIT_STEP = 0.5
local AD_REWARD_CHANNEL: Enum.ProductPurchaseChannel? = (function()
	local okEnum, value = pcall(function()
		return (Enum :: any).ProductPurchaseChannel.AdReward
	end)
	return if okEnum then value else nil
end)()

local catalog: Catalog? = nil
local deps: Deps? = nil
local enabled = true
local started = false

-- player -> passKey -> owned (session cache; refreshed on purchase)
local ownershipCache: { [Player]: { [string]: boolean } } = {}
-- player -> PolicyService dictionary (session cache; the API is rate-limited)
local policyCache: { [Player]: { [string]: any } } = {}
local policyInflight: { [Player]: boolean } = {}
-- Receipts being processed right now (closes the re-entrancy window inside one server).
local inflightReceipts: { [string]: boolean } = {}
-- purchaseId -> NotProcessedYet answers given for an unknown product id (per server; only
-- used to log the ERROR once per receipt instead of on every retry).
local unknownReceiptTries: { [string]: number } = {}
-- Optional default grant when a product has no onPurchase; games set it from their
-- economy service (`Monetization.setDefaultGrant`).
local defaultGrant: GrantFn? = nil
-- Listeners for ownership changes (ShopService re-renders, IncomeService re-computes).
local ownershipListeners: { (player: Player, key: string, owned: boolean) -> () } = {}

local function requireDeps(): Deps
	if deps == nil then
		error("Monetization.Init must run before use", 3)
	end
	return deps :: Deps
end

local function requireCatalog(): Catalog
	if catalog == nil then
		error("Monetization.Init must run before use", 3)
	end
	return catalog :: Catalog
end

local function fireOwnership(player: Player, key: string, owned: boolean)
	for _, fn in ownershipListeners do
		task.spawn(fn, player, key, owned)
	end
end

local function recordPassInProfile(player: Player, key: string, owned: boolean)
	local d = requireDeps()
	pcall(d.DataService.update, player, function(data: any)
		if type(data) ~= "table" then
			return
		end
		if type(data.Passes) ~= "table" then
			data.Passes = {}
		end
		data.Passes[key] = if owned then true else nil
	end)
end

--------------------------------------------------------------------------------
-- Ownership
--------------------------------------------------------------------------------

local function queryOwnership(player: Player, pass: Pass): boolean?
	if pass.id <= 0 then
		-- Unpublished placeholder: nothing to ask Roblox; the profile record (admin grants in
		-- Studio) is the only source.
		return nil
	end
	local okCall, owns = pcall(function()
		return MarketplaceService:UserOwnsGamePassAsync(player.UserId, pass.id)
	end)
	if not okCall then
		requireDeps().Log.warn(
			TAG,
			"UserOwnsGamePassAsync failed",
			{ key = pass.key, err = tostring(owns) }
		)
		return nil
	end
	return owns == true
end

-- Refresh every pass for a player (join, or after a purchase). Yields.
function Monetization.refresh(player: Player)
	local cat = requireCatalog()
	local cache = ownershipCache[player]
	if cache == nil then
		cache = {}
		ownershipCache[player] = cache
	end
	local d = requireDeps()
	local profile = d.DataService.get(player)
	local stored: { [string]: any } = if profile
			and type(profile.Data) == "table"
			and type(profile.Data.Passes) == "table"
		then profile.Data.Passes
		else {}
	for _, pass in cat.passes do
		local queried = queryOwnership(player, pass)
		-- API failed: trust the profile record so a transient outage never strips a paid perk.
		local owns: boolean = if queried == nil then stored[pass.key] == true else queried == true
		local before = cache[pass.key]
		cache[pass.key] = owns
		if owns ~= (stored[pass.key] == true) then
			recordPassInProfile(player, pass.key, owns)
		end
		-- Fire on a real change, or on the first refresh when the pass is owned (so income
		-- services apply 2x Cash as soon as the session knows about it).
		if (before ~= nil and before ~= owns) or (before == nil and owns) then
			fireOwnership(player, pass.key, owns)
		end
	end
end

-- True when the player owns the pass (cached per session). Unknown keys are false.
function Monetization.owns(player: Player, key: string): boolean
	local cache = ownershipCache[player]
	if cache ~= nil and cache[key] ~= nil then
		return cache[key]
	end
	-- Not cached yet (join refresh still running): fall back to the profile record.
	local d = deps
	if d ~= nil then
		local profile = d.DataService.get(player)
		if profile and type(profile.Data) == "table" and type(profile.Data.Passes) == "table" then
			return profile.Data.Passes[key] == true
		end
	end
	return false
end

-- All owned pass keys (for Products.combineGrants).
function Monetization.ownedKeys(player: Player): { string }
	local keys = {}
	local cat = requireCatalog()
	for _, pass in cat.passes do
		if Monetization.owns(player, pass.key) then
			table.insert(keys, pass.key)
		end
	end
	return keys
end

function Monetization.onOwnershipChanged(
	fn: (player: Player, key: string, owned: boolean) -> ()
): () -> ()
	table.insert(ownershipListeners, fn)
	return function()
		local i = table.find(ownershipListeners, fn)
		if i then
			table.remove(ownershipListeners, i)
		end
	end
end

-- Admin/test path: mark a pass owned for this session without a purchase.
function Monetization.grantPassLocally(player: Player, key: string)
	local cache = ownershipCache[player]
	if cache == nil then
		cache = {}
		ownershipCache[player] = cache
	end
	cache[key] = true
	recordPassInProfile(player, key, true)
	fireOwnership(player, key, true)
end

local function onPassPurchased(player: Player, pass: Pass)
	local d = requireDeps()
	local cache = ownershipCache[player]
	if cache == nil then
		cache = {}
		ownershipCache[player] = cache
	end
	local already = cache[pass.key] == true
	cache[pass.key] = true
	recordPassInProfile(player, pass.key, true)
	if pass.onGrant ~= nil then
		local hook = pass.onGrant :: (Player, Pass) -> ()
		local okGrant, err = pcall(function()
			hook(player, pass)
		end)
		if not okGrant then
			d.Log.error(TAG, "pass onGrant failed", { key = pass.key, err = tostring(err) })
		end
	end
	if not already then
		fireOwnership(player, pass.key, true)
	end
	d.Analytics.custom(player, "PassPurchased", 1, { key = pass.key })
	d.Analytics.economy(player, "Source", "Robux", pass.priceHint, 0, "IAP", pass.key, nil)
	if d.Analytics.funnel ~= nil then
		d.Analytics.funnel(player, 6, "FirstRobux")
	end
	d.Log.info(TAG, "pass purchased", { userId = player.UserId, key = pass.key })
end

--------------------------------------------------------------------------------
-- Policy / premium
--------------------------------------------------------------------------------

local function fetchPolicy(player: Player): { [string]: any }?
	local cached = policyCache[player]
	if cached ~= nil then
		return cached
	end
	if policyInflight[player] then
		-- Another thread is fetching; wait briefly for it rather than double-calling.
		for _ = 1, 40 do
			task.wait(0.1)
			if policyCache[player] ~= nil then
				return policyCache[player]
			end
		end
		return nil
	end
	policyInflight[player] = true
	local okCall, info = pcall(function()
		return PolicyService:GetPolicyInfoForPlayerAsync(player)
	end)
	policyInflight[player] = nil
	if okCall and type(info) == "table" then
		policyCache[player] = info
		return info
	end
	requireDeps().Log.warn(
		TAG,
		"GetPolicyInfoForPlayerAsync failed",
		{ userId = player.UserId, err = tostring(info) }
	)
	return nil
end

-- Cached PolicyService dictionary (nil when the API failed). Yields on first call.
function Monetization.policy(player: Player): { [string]: any }?
	return fetchPolicy(player)
end

-- Paid-random (lucky block, egg) gate. Fails CLOSED: unknown policy -> not allowed.
function Monetization.canShowPaidRandom(player: Player): boolean
	local info = fetchPolicy(player)
	if info == nil then
		return false
	end
	return info.ArePaidRandomItemsRestricted ~= true
end

-- Rewarded-video eligibility from policy (13+ and region). Fails CLOSED.
function Monetization.areAdsAllowed(player: Player): boolean
	local info = fetchPolicy(player)
	if info == nil then
		return false
	end
	return info.AreAdsAllowed == true
end

function Monetization.isPremium(player: Player): boolean
	return player.MembershipType == Enum.MembershipType.Premium
end

--------------------------------------------------------------------------------
-- Prompts
--------------------------------------------------------------------------------

-- Prompt a pass or product purchase by catalog key. Returns false when disabled, unknown,
-- unpublished (id 0) or policy-blocked.
function Monetization.prompt(player: Player, key: string): boolean
	local d = requireDeps()
	local cat = requireCatalog()
	if not enabled then
		d.Log.warn(TAG, "prompt while disabled", { key = key })
		return false
	end
	local entry = cat.byKey[key]
	if entry == nil then
		d.Log.warn(TAG, "prompt for unknown key", { key = key })
		return false
	end
	if entry.id <= 0 then
		d.Log.warn(TAG, "prompt for unpublished product (id 0)", { key = key })
		return false
	end
	if entry.kind == "pass" then
		if Monetization.owns(player, key) then
			return false
		end
		local okPrompt, err = pcall(function()
			MarketplaceService:PromptGamePassPurchase(player, entry.id)
		end)
		if not okPrompt then
			d.Log.warn(TAG, "PromptGamePassPurchase failed", { key = key, err = tostring(err) })
		end
		return okPrompt
	end
	local product = entry :: Product
	if product.paidRandom and not Monetization.canShowPaidRandom(player) then
		d.Analytics.custom(player, "PaidRandomBlocked", 1, { key = key })
		return false
	end
	local okPrompt, err = pcall(function()
		MarketplaceService:PromptProductPurchase(player, product.id)
	end)
	if not okPrompt then
		d.Log.warn(TAG, "PromptProductPurchase failed", { key = key, err = tostring(err) })
	end
	return okPrompt
end

--------------------------------------------------------------------------------
-- Receipts
--------------------------------------------------------------------------------

local function receiptKey(receipt: ReceiptInfo): string
	return tostring(receipt.PurchaseId)
end

local function receiptsOf(player: Player): { [string]: any }?
	local profile = requireDeps().DataService.get(player)
	if profile and type(profile.Data) == "table" and type(profile.Data.Receipts) == "table" then
		return profile.Data.Receipts
	end
	return nil
end

local function statusOf(player: Player, purchaseId: string): Receipts.Status
	return Receipts.status(receiptsOf(player), purchaseId)
end

local function unrecord(player: Player, purchaseId: string)
	local d = requireDeps()
	if d.DataService.forgetReceipt ~= nil then
		local forget = d.DataService.forgetReceipt :: (Player, string) -> ()
		pcall(function()
			forget(player, purchaseId)
		end)
		return
	end
	pcall(d.DataService.update, player, function(data: any)
		if type(data) == "table" and type(data.Receipts) == "table" then
			if Receipts.status(data.Receipts, purchaseId) == "pending" then
				data.Receipts[purchaseId] = nil
			end
		end
	end)
end

-- Forces a save and waits (bounded) until LastSavedData holds the id with granted == true.
local function persist(player: Player, purchaseId: string): boolean
	local d = requireDeps()
	if d.DataService.save ~= nil then
		local save = d.DataService.save :: (Player) -> any
		local okSave, err = pcall(function()
			save(player)
		end)
		if not okSave then
			d.Log.warn(
				TAG,
				"forced save errored; profile stays dirty in memory",
				{ err = tostring(err) }
			)
			return false
		end
	end
	if d.DataService.isReceiptPersisted ~= nil then
		local isPersisted = d.DataService.isReceiptPersisted :: (Player, string) -> boolean
		for _ = 1, PERSIST_WAIT_TICKS do
			local okCheck, done = pcall(isPersisted, player, purchaseId)
			if okCheck and done == true then
				return true
			end
			if player.Parent == nil then
				return false
			end
			task.wait(PERSIST_WAIT_STEP)
		end
		d.Log.warn(
			TAG,
			"receipt not yet persisted; returning NotProcessedYet for retry",
			{ id = purchaseId }
		)
		return false
	end
	-- No persistence probe: the in-memory granted record is the best available evidence.
	return statusOf(player, purchaseId) == "granted"
end

type GrantOutcome = "granted" | "failed" | "noprofile"

-- Atomic path: record pending, apply, mark granted, all in one update.
local function grantAtomically(
	player: Player,
	product: Product,
	receipt: ReceiptInfo,
	key: string
): GrantOutcome
	local d = requireDeps()
	local apply = product.applyGrant :: (any, Player, Product, any?) -> boolean
	local outcome: GrantOutcome = "noprofile"
	local okUpdate, ran = pcall(d.DataService.update, player, function(data: any)
		if type(data.Receipts) ~= "table" then
			data.Receipts = {}
		end
		if Receipts.status(data.Receipts, key) == "granted" then
			outcome = "granted" -- a concurrent path already granted it
			return
		end
		local entry = Receipts.mark(data.Receipts, key, false, os.time())
		local okApply, applied = pcall(apply, data, player, product, receipt)
		if okApply and applied == true then
			entry.granted = true
			outcome = "granted"
		else
			if not okApply then
				d.Log.error(
					TAG,
					"applyGrant errored",
					{ key = product.key, err = tostring(applied) }
				)
			end
			outcome = "failed"
		end
	end)
	if not okUpdate or ran ~= true then
		-- Profile released / update refused: nothing was committed by us; keep any record so
		-- the retry (on rejoin) re-runs the grant. Never forget here.
		return if outcome == "failed" then "failed" else "noprofile"
	end
	return outcome
end

-- Legacy path for `onPurchase` / the default grant (yielding hooks): pending record, hook,
-- granted record. A crash between the hook and the second update leaves a pending record
-- whose retry re-runs the hook; prefer applyGrant for anything that must not double-grant.
local function grantLegacy(
	player: Player,
	product: Product,
	receipt: ReceiptInfo,
	key: string,
	fn: GrantFn
): GrantOutcome
	local d = requireDeps()
	local recorded = false
	pcall(d.DataService.update, player, function(data: any)
		if type(data.Receipts) ~= "table" then
			data.Receipts = {}
		end
		if Receipts.status(data.Receipts, key) == "none" then
			Receipts.mark(data.Receipts, key, false, os.time())
		end
		recorded = true
	end)
	if not recorded then
		return "noprofile"
	end
	local okGrant, granted = pcall(fn, player, product, receipt)
	if not okGrant then
		d.Log.error(TAG, "product grant errored", { key = product.key, err = tostring(granted) })
		return "failed"
	end
	if granted ~= true then
		return "failed"
	end
	local marked = false
	pcall(d.DataService.update, player, function(data: any)
		Receipts.mark(data.Receipts, key, true, os.time())
		marked = true
	end)
	if not marked then
		d.Log.error(
			TAG,
			"legacy grant applied but receipt could not be marked granted",
			{ key = product.key, id = key }
		)
		return "noprofile"
	end
	return "granted"
end

local function grantProduct(
	player: Player,
	product: Product,
	receipt: ReceiptInfo,
	key: string
): GrantOutcome
	local d = requireDeps()
	if product.paidRandom and not Monetization.canShowPaidRandom(player) then
		-- Server-side enforcement regardless of how the prompt was reached.
		d.Analytics.custom(player, "PaidRandomBlocked", 1, { key = product.key })
		d.Log.warn(
			TAG,
			"paid-random grant blocked by policy",
			{ key = product.key, userId = player.UserId }
		)
		return "failed"
	end
	if product.applyGrant ~= nil then
		return grantAtomically(player, product, receipt, key)
	end
	-- Product hooks are typed (player, product) in Products; the receipt is passed as a third
	-- argument so ad-reward hooks (RewardedVideo.grantFor) can verify the purchase channel.
	local fn: GrantFn? = if product.onPurchase ~= nil
		then product.onPurchase :: any
		else defaultGrant
	if fn == nil then
		d.Log.error(TAG, "no grant handler for product", { key = product.key })
		return "failed"
	end
	return grantLegacy(player, product, receipt, key, fn :: GrantFn)
end

local function runAfterGrant(player: Player, product: Product, receipt: ReceiptInfo)
	if product.afterGrant == nil then
		return
	end
	local after = product.afterGrant :: (Player, Product, any?) -> ()
	local okAfter, err = pcall(function()
		after(player, product, receipt)
	end)
	if not okAfter then
		requireDeps().Log.error(
			TAG,
			"afterGrant errored",
			{ key = product.key, err = tostring(err) }
		)
	end
end

-- The single ProcessReceipt for the place. Exposed for tests and for RewardedVideo (which
-- receives its rewards through the same callback with ProductPurchaseChannel.AdReward).
function Monetization.processReceipt(receipt: ReceiptInfo): Enum.ProductPurchaseDecision
	local d = requireDeps()
	local cat = requireCatalog()
	local NotYet = Enum.ProductPurchaseDecision.NotProcessedYet
	local Granted = Enum.ProductPurchaseDecision.PurchaseGranted

	if not enabled then
		return NotYet
	end
	local key = receiptKey(receipt)
	local product = cat.byProductId[receipt.ProductId]
	if product == nil then
		local retired = Config.get("monetization.retiredProductIds")
		if Receipts.unknownProductDecision(receipt.ProductId, retired) == "acknowledge" then
			d.Log.error(TAG, "receipt for RETIRED product id; acknowledging, nothing granted", {
				productId = receipt.ProductId,
				id = key,
				playerId = receipt.PlayerId,
			})
			unknownReceiptTries[key] = nil
			return Granted
		end
		local tries = (unknownReceiptTries[key] or 0) + 1
		unknownReceiptTries[key] = tries
		if tries == 1 then
			d.Log.error(TAG, "receipt for unknown product id; NotProcessedYet until catalogued", {
				productId = receipt.ProductId,
				id = key,
				playerId = receipt.PlayerId,
			})
		end
		return NotYet
	end
	local player = Players:GetPlayerByUserId(receipt.PlayerId)
	if player == nil then
		-- Roblox retries when the player rejoins.
		return NotYet
	end
	local profile = d.DataService.get(player)
	if profile == nil then
		return NotYet
	end
	if inflightReceipts[key] then
		return NotYet
	end

	inflightReceipts[key] = true
	local okFlow, decision = pcall(function(): Enum.ProductPurchaseDecision
		if statusOf(player, key) == "granted" then
			-- Effect already applied (this session or a saved earlier one); confirm once saved.
			d.Analytics.custom(player, "ReceiptDuplicate", 1, { key = product.key })
			return if persist(player, key) then Granted else NotYet
		end
		-- "none" or "pending": (re-)run the grant. A pending record means an earlier attempt
		-- never confirmed its effect, so running again is the correct (single) grant.
		local outcome = grantProduct(player, product, receipt, key)
		if outcome == "failed" then
			unrecord(player, key)
			d.Analytics.custom(player, "ProductGrantFailed", 1, { key = product.key })
			return NotYet
		end
		if outcome == "noprofile" then
			return NotYet
		end
		runAfterGrant(player, product, receipt)
		if not persist(player, key) then
			-- Granted in memory; Roblox retries and the duplicate branch confirms once saved.
			return NotYet
		end
		local isAd = AD_REWARD_CHANNEL ~= nil
			and receipt.ProductPurchaseChannel == AD_REWARD_CHANNEL
		local spent = if isAd then 0 else (receipt.CurrencySpent or product.priceHint)
		d.Analytics.custom(player, "ProductGranted", 1, { key = product.key, ad = isAd })
		d.Analytics.economy(player, "Source", "Robux", spent, 0, "IAP", product.key, nil)
		if not isAd and d.Analytics.funnel ~= nil then
			d.Analytics.funnel(player, 6, "FirstRobux")
		end
		d.Log.info(TAG, "product granted", { userId = player.UserId, key = product.key, ad = isAd })
		return Granted
	end)
	inflightReceipts[key] = nil
	if not okFlow then
		d.Log.error(TAG, "processReceipt errored", { err = tostring(decision), key = key })
		return NotYet
	end
	return decision
end

--------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------

function Monetization.setEnabled(value: boolean)
	enabled = value
	if deps ~= nil then
		(deps :: Deps).Log.info(TAG, if value then "enabled" else "disabled")
	end
end

function Monetization.isEnabled(): boolean
	return enabled
end

-- Fallback grant for products without `onPurchase` (a game's economy service installs it).
function Monetization.setDefaultGrant(fn: GrantFn?)
	defaultGrant = fn
end

function Monetization.catalog(): Catalog
	return requireCatalog()
end

-- Catalog keys still carrying id 0 (BuildHealth).
function Monetization.unresolved(): { string }
	local cat = requireCatalog()
	local keys = {}
	for _, pass in cat.passes do
		if pass.id == 0 then
			table.insert(keys, pass.key)
		end
	end
	for _, product in cat.products do
		if product.id == 0 then
			table.insert(keys, product.key)
		end
	end
	return keys
end

function Monetization.Init(products: Catalog, dependencies: Deps)
	assert(
		type(products) == "table" and type(products.byProductId) == "table",
		"Monetization.Init: catalog required"
	)
	assert(
		type(dependencies) == "table" and dependencies.DataService ~= nil,
		"Monetization.Init: deps.DataService required"
	)
	assert(
		dependencies.Analytics ~= nil and dependencies.Log ~= nil,
		"Monetization.Init: deps.Analytics and deps.Log required"
	)
	catalog = products
	deps = dependencies
	local unresolved = Monetization.unresolved()
	if #unresolved > 0 then
		dependencies.Log.warn(TAG, "catalog has unpublished entries (id 0)", { keys = unresolved })
	end
	if RunService:IsStudio() and #products.products > 0 then
		dependencies.Log.info(TAG, "Studio: purchases are test-mode receipts")
	end
end

local function bindPlayer(player: Player)
	ownershipCache[player] = ownershipCache[player] or {}
	task.spawn(function()
		-- Profile may still be loading; retry briefly so the pass record is available.
		local d = requireDeps()
		for _ = 1, 100 do
			if player.Parent == nil then
				return
			end
			if d.DataService.get(player) ~= nil then
				break
			end
			task.wait(0.2)
		end
		if player.Parent == nil then
			return
		end
		Monetization.refresh(player)
		fetchPolicy(player)
	end)
end

function Monetization.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	local cat = requireCatalog()

	MarketplaceService.ProcessReceipt = function(receiptInfo: { [string]: any })
		return Monetization.processReceipt(receiptInfo :: any)
	end

	MarketplaceService.PromptGamePassPurchaseFinished:Connect(
		function(player: Player, passId: number, purchased: boolean)
			if not purchased then
				return
			end
			local pass = cat.byPassId[passId]
			if pass == nil then
				d.Log.warn(TAG, "pass purchase for unknown id", { passId = passId })
				return
			end
			onPassPurchased(player, pass)
		end
	)

	Players.PlayerAdded:Connect(bindPlayer)
	for _, player in Players:GetPlayers() do
		bindPlayer(player)
	end
	Players.PlayerRemoving:Connect(function(player: Player)
		ownershipCache[player] = nil
		policyCache[player] = nil
		policyInflight[player] = nil
	end)
	Players.PlayerMembershipChanged:Connect(function(player: Player)
		d.Analytics.custom(
			player,
			"MembershipChanged",
			if Monetization.isPremium(player) then 1 else 0,
			nil
		)
	end)
	d.Log.info(TAG, "started", { passes = #cat.passes, products = #cat.products })
end

-- Tests / hot reload.
function Monetization.reset()
	catalog = nil
	deps = nil
	enabled = true
	started = false
	defaultGrant = nil
	table.clear(ownershipCache)
	table.clear(policyCache)
	table.clear(policyInflight)
	table.clear(inflightReceipts)
	table.clear(unknownReceiptTries)
	table.clear(ownershipListeners)
end

return Monetization
