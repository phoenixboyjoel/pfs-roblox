--!strict
-- Monetization: the one ProcessReceipt for the place, gamepass ownership cache, policy gates.
--
-- Dependencies arrive through `deps` so this module never requires DataService/Analytics at
-- load time (unit-testable, load-order-proof). Contract (docs/ARCHITECTURE.md §5):
--   * PurchaseGranted is returned ONLY after the product's grant succeeded AND the profile
--     was persisted through `deps.DataService.update` (ProfileStore keeps it in memory and
--     autosaves; `save` is attempted when exposed). Anything else -> NotProcessedYet.
--   * Receipt dedup via `deps.DataService.recordReceipt(player, purchaseId)` which returns
--     false when the id was already recorded (profile.Data.Receipts, pruned at 500).
--   * Gamepass ownership: one `UserOwnsGamePassAsync` per player per pass per session, cached,
--     refreshed on PromptGamePassPurchaseFinished and recorded in profile.Data.Passes.
--   * PolicyService paid-random gate fails CLOSED (restricted) when the API errors.

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local PolicyService = game:GetService("PolicyService")
local RunService = game:GetService("RunService")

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
	-- Called as onPurchase(player, product, receipt?); return true only once fully applied.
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

local function alreadyRecorded(player: Player, purchaseId: string): boolean
	local receipts = receiptsOf(player)
	return receipts ~= nil and receipts[purchaseId] ~= nil
end

-- Record the receipt in the profile. Returns true when it was freshly recorded, false when
-- it was already there or the profile is missing. DataService.recordReceipt returns TRUE for
-- "already recorded" (its contract), so the result is inverted here.
local function record(player: Player, purchaseId: string): boolean
	local d = requireDeps()
	if d.DataService.recordReceipt ~= nil then
		local recordFn = d.DataService.recordReceipt :: (Player, string) -> boolean
		local okRecord, already = pcall(recordFn, player, purchaseId)
		if not okRecord then
			d.Log.error(TAG, "recordReceipt failed", { err = tostring(already) })
			return false
		end
		if already == true then
			return false
		end
		-- recordReceipt also returns false when the profile is missing; confirm it landed.
		return alreadyRecorded(player, purchaseId)
	end
	local fresh = false
	local okUpdate = pcall(d.DataService.update, player, function(data: any)
		if type(data) ~= "table" then
			return
		end
		if type(data.Receipts) ~= "table" then
			data.Receipts = {}
		end
		if data.Receipts[purchaseId] ~= nil then
			return
		end
		data.Receipts[purchaseId] = os.time()
		fresh = true
	end)
	return okUpdate and fresh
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
			data.Receipts[purchaseId] = nil
		end
	end)
end

-- Persist the profile so the grant survives a crash. Forces a ProfileStore save and, when
-- DataService can report it, waits (bounded) until the receipt id is in LastSavedData.
local function persist(player: Player, purchaseId: string): boolean
	local d = requireDeps()
	-- A no-op update marks the profile touched; ProfileStore keeps it in memory + autosaves.
	local okUpdate = pcall(d.DataService.update, player, function() end)
	if not okUpdate then
		return false
	end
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
	return true
end

local function grantProduct(player: Player, product: Product, receipt: ReceiptInfo): boolean
	local d = requireDeps()
	if product.paidRandom and not Monetization.canShowPaidRandom(player) then
		-- Server-side enforcement regardless of how the prompt was reached.
		d.Analytics.custom(player, "PaidRandomBlocked", 1, { key = product.key })
		d.Log.warn(
			TAG,
			"paid-random grant blocked by policy",
			{ key = product.key, userId = player.UserId }
		)
		return false
	end
	-- Product hooks are typed (player, product) in Products; the receipt is passed as a third
	-- argument so ad-reward hooks (RewardedVideo.grantFor) can verify the purchase channel.
	local fn: GrantFn? = if product.onPurchase ~= nil
		then product.onPurchase :: any
		else defaultGrant
	if fn == nil then
		d.Log.error(TAG, "no grant handler for product", { key = product.key })
		return false
	end
	local okGrant, granted = pcall(fn, player, product, receipt)
	if not okGrant then
		d.Log.error(TAG, "product grant errored", { key = product.key, err = tostring(granted) })
		return false
	end
	return granted == true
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
	local player = Players:GetPlayerByUserId(receipt.PlayerId)
	if player == nil then
		-- Roblox retries when the player rejoins.
		return NotYet
	end
	local profile = d.DataService.get(player)
	if profile == nil then
		return NotYet
	end
	local key = receiptKey(receipt)
	if inflightReceipts[key] then
		return NotYet
	end
	local product = cat.byProductId[receipt.ProductId]
	if product == nil then
		d.Log.warn(TAG, "receipt for unknown product id", { productId = receipt.ProductId })
		return NotYet
	end

	inflightReceipts[key] = true
	local okFlow, decision = pcall(function(): Enum.ProductPurchaseDecision
		if alreadyRecorded(player, key) then
			-- Granted earlier; confirm once persisted.
			d.Analytics.custom(player, "ReceiptDuplicate", 1, { key = product.key })
			return if persist(player, key) then Granted else NotYet
		end
		-- Pre-mark so a concurrent retry sees "already processed"; roll back on failure.
		if not record(player, key) then
			return if persist(player, key) then Granted else NotYet
		end
		local granted = grantProduct(player, product, receipt)
		if not granted or player.Parent == nil then
			unrecord(player, key)
			d.Analytics.custom(player, "ProductGrantFailed", 1, { key = product.key })
			return NotYet
		end
		if not persist(player, key) then
			-- Grant lives in memory and the receipt is marked; Roblox retries and the
			-- duplicate branch confirms once a save succeeds.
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
	table.clear(ownershipListeners)
end

return Monetization
