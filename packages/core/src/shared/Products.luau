--!strict
-- Products: the shared product catalog schema. A game's GameConfig calls `Products.define`
-- once; the server hands the result to `Monetization.Init`, the client reads it for the
-- shop UI. Pure; Lune-testable. Validation errors at define time so a typo never ships.
--
-- `id = 0` is allowed (unpublished placeholder) and reported by `Products.unresolved` so
-- BuildHealth can flag a build that still has placeholders.

local Products = {}

export type PassGrant = {
	-- Multiplies all cash income (2x Cash = 2).
	cashMult: number?,
	-- Multiplies luck on rarity/mutation rolls.
	luckMult: number?,
	-- VIP bundle flag (chat tag, cosmetic aura, shop access); game decides what VIP means.
	vip: boolean?,
	-- Extra base-lock seconds (research: VIP = +10s).
	lockBonusSeconds: number?,
	-- Chat tag text; no URLs or social handles (ARCHITECTURE §4).
	chatTag: string?,
	-- Extra plot slots.
	extraSlots: number?,
	-- Offline accrual cap override in hours.
	offlineCapHours: number?,
}

export type ProductEffect = {
	-- Flat cash. Games may scale by rebirth in `onPurchase`.
	cash: number?,
	-- Number of luck-boosted rolls granted.
	luckRolls: number?,
	-- Number of rebirths granted without paying the cash cost.
	rebirthSkip: number?,
	-- Personal luck boost: multiplier for `seconds`.
	luckBoost: { mult: number, seconds: number }?,
	-- Server-wide luck boost: multiplier for `seconds`.
	serverLuck: { mult: number, seconds: number }?,
	-- Guaranteed-minimum-rarity item (paid random: gated by PolicyService).
	luckyBlock: { minRarity: string }?,
	-- Starts a named LiveOps event for `seconds`.
	event: { name: string, seconds: number }?,
}

export type Pass = {
	key: string,
	id: number,
	name: string,
	priceHint: number,
	kind: "pass",
	grant: PassGrant,
	-- Optional hook; Monetization also records ownership in the profile.
	onGrant: ((player: Player, pass: Pass) -> ())?,
}

export type Product = {
	key: string,
	id: number,
	name: string,
	priceHint: number,
	kind: "product",
	effect: ProductEffect,
	-- True for random-outcome products: Monetization refuses the grant (and the shop hides
	-- the product) when PolicyService says ArePaidRandomItemsRestricted.
	paidRandom: boolean?,
	-- True for the developer product used as a rewarded-video reward. Receipts for it arrive
	-- through ProcessReceipt with ProductPurchaseChannel.AdReward.
	adReward: boolean?,
	-- PREFERRED grant hook (receipt contract 2026-11): applies the effect to `data` INSIDE the
	-- DataService.update that also stamps `Receipts[id] = { at, granted = true }`, so the save
	-- can never hold one without the other. Must not yield and must not call DataService
	-- (the update mutex is not re-entrant). Validate first, mutate last; return true only when
	-- the effect was applied. Re-runnable: a retry with granted == false runs it again.
	applyGrant: ((data: any, player: Player, product: Product, receipt: any?) -> boolean)?,
	-- Runs after the grant update committed (render, toasts, analytics). Errors are logged.
	afterGrant: ((player: Player, product: Product, receipt: any?) -> ())?,
	-- LEGACY grant hook (yields allowed, not atomic with the receipt): Monetization records the
	-- receipt pending, calls this, then marks it granted in a second update. Prefer applyGrant.
	onPurchase: ((player: Player, product: Product, receipt: any?) -> boolean)?,
}

export type Entry = Pass | Product

export type Catalog = {
	passes: { Pass },
	products: { Product },
	byKey: { [string]: Entry },
	byPassId: { [number]: Pass },
	byProductId: { [number]: Product },
}

export type Definition = {
	passes: { Pass }?,
	products: { Product }?,
}

-- Observed Robux price points in the steal genre (Oct 2026) for `priceHint` defaults.
-- Launch cheap and raise once retention is proven.
Products.REFERENCE_PRICES = table.freeze({
	doubleCash = 299,
	vip = 399,
	utility = 499,
	cashSmall = 49,
	cashMedium = 329,
	cashLarge = 659,
	cashMega = 1249,
	serverLuck = 249,
	luckyBlockMythic = 49,
	luckyBlockSecret = 2999,
	rebirthSkip = 99,
})

local GRANT_NUMBER_FIELDS =
	table.freeze({ "cashMult", "luckMult", "lockBonusSeconds", "extraSlots", "offlineCapHours" })
local EFFECT_NUMBER_FIELDS = table.freeze({ "cash", "luckRolls", "rebirthSkip" })
local KEY_PATTERN = "^[%a_][%w_]*$"

local function fail(path: string, message: string)
	error(`Products.define: {path}: {message}`, 3)
end

local function checkNumber(path: string, value: any, min: number?)
	if type(value) ~= "number" or value ~= value then
		fail(path, "must be a number")
	end
	if min ~= nil and value < min then
		fail(path, `must be >= {min}`)
	end
end

local function checkBoost(path: string, value: any)
	if type(value) ~= "table" then
		fail(path, "must be { mult, seconds }")
	end
	checkNumber(`{path}.mult`, value.mult, 1)
	checkNumber(`{path}.seconds`, value.seconds, 1)
end

local function checkCommon(path: string, entry: any, expectedKind: string)
	if type(entry) ~= "table" then
		fail(path, "must be a table")
	end
	if type(entry.key) ~= "string" or not string.match(entry.key, KEY_PATTERN) then
		fail(`{path}.key`, "must be an identifier-like string")
	end
	if type(entry.id) ~= "number" or entry.id ~= math.floor(entry.id) or entry.id < 0 then
		fail(`{path}.id`, "must be a non-negative integer (0 = unpublished)")
	end
	if type(entry.name) ~= "string" or #entry.name == 0 or #entry.name > 50 then
		fail(`{path}.name`, "must be a non-empty string (<= 50 chars)")
	end
	checkNumber(`{path}.priceHint`, entry.priceHint, 0)
	if entry.kind == nil then
		entry.kind = expectedKind
	elseif entry.kind ~= expectedKind then
		fail(`{path}.kind`, `must be "{expectedKind}"`)
	end
end

local function validatePass(path: string, pass: any)
	checkCommon(path, pass, "pass")
	if pass.grant == nil then
		pass.grant = {}
	end
	if type(pass.grant) ~= "table" then
		fail(`{path}.grant`, "must be a table")
	end
	for _, field in GRANT_NUMBER_FIELDS do
		if pass.grant[field] ~= nil then
			checkNumber(`{path}.grant.{field}`, pass.grant[field], 0)
		end
	end
	if pass.grant.vip ~= nil and type(pass.grant.vip) ~= "boolean" then
		fail(`{path}.grant.vip`, "must be a boolean")
	end
	if pass.grant.chatTag ~= nil then
		if type(pass.grant.chatTag) ~= "string" or #pass.grant.chatTag > 12 then
			fail(`{path}.grant.chatTag`, "must be a string (<= 12 chars)")
		end
	end
	if pass.onGrant ~= nil and type(pass.onGrant) ~= "function" then
		fail(`{path}.onGrant`, "must be a function")
	end
end

local function validateProduct(path: string, product: any)
	checkCommon(path, product, "product")
	if product.effect == nil then
		product.effect = {}
	end
	if type(product.effect) ~= "table" then
		fail(`{path}.effect`, "must be a table")
	end
	local effect = product.effect
	for _, field in EFFECT_NUMBER_FIELDS do
		if effect[field] ~= nil then
			checkNumber(`{path}.effect.{field}`, effect[field], 0)
		end
	end
	if effect.luckBoost ~= nil then
		checkBoost(`{path}.effect.luckBoost`, effect.luckBoost)
	end
	if effect.serverLuck ~= nil then
		checkBoost(`{path}.effect.serverLuck`, effect.serverLuck)
	end
	if effect.luckyBlock ~= nil then
		if type(effect.luckyBlock) ~= "table" or type(effect.luckyBlock.minRarity) ~= "string" then
			fail(`{path}.effect.luckyBlock`, "must be { minRarity = string }")
		end
		if product.paidRandom == nil then
			product.paidRandom = true
		end
	end
	if effect.event ~= nil then
		if type(effect.event) ~= "table" or type(effect.event.name) ~= "string" then
			fail(`{path}.effect.event`, "must be { name = string, seconds = number }")
		end
		checkNumber(`{path}.effect.event.seconds`, effect.event.seconds, 1)
	end
	if product.paidRandom ~= nil and type(product.paidRandom) ~= "boolean" then
		fail(`{path}.paidRandom`, "must be a boolean")
	end
	if product.adReward ~= nil and type(product.adReward) ~= "boolean" then
		fail(`{path}.adReward`, "must be a boolean")
	end
	if product.onPurchase ~= nil and type(product.onPurchase) ~= "function" then
		fail(`{path}.onPurchase`, "must be a function")
	end
	if product.applyGrant ~= nil and type(product.applyGrant) ~= "function" then
		fail(`{path}.applyGrant`, "must be a function")
	end
	if product.afterGrant ~= nil and type(product.afterGrant) ~= "function" then
		fail(`{path}.afterGrant`, "must be a function")
	end
	local hasEffect = next(effect) ~= nil or product.onPurchase ~= nil or product.applyGrant ~= nil
	if not hasEffect then
		fail(`{path}.effect`, "product must have at least one effect field or an onPurchase hook")
	end
end

-- Validate and index a catalog definition. Errors describe the offending path.
function Products.define(definition: Definition): Catalog
	if type(definition) ~= "table" then
		error("Products.define: definition must be a table", 2)
	end
	local passes: { Pass } = {}
	local products: { Product } = {}
	local byKey: { [string]: Entry } = {}
	local byPassId: { [number]: Pass } = {}
	local byProductId: { [number]: Product } = {}

	for index, pass in (definition.passes or {}) :: { any } do
		local path = `passes[{index}]`
		validatePass(path, pass)
		if byKey[pass.key] ~= nil then
			fail(`{path}.key`, `duplicate key "{pass.key}"`)
		end
		if pass.id > 0 then
			if byPassId[pass.id] ~= nil then
				fail(`{path}.id`, `duplicate pass id {pass.id}`)
			end
			byPassId[pass.id] = pass
		end
		byKey[pass.key] = pass
		table.insert(passes, pass)
	end

	for index, product in (definition.products or {}) :: { any } do
		local path = `products[{index}]`
		validateProduct(path, product)
		if byKey[product.key] ~= nil then
			fail(`{path}.key`, `duplicate key "{product.key}"`)
		end
		if product.id > 0 then
			if byProductId[product.id] ~= nil then
				fail(`{path}.id`, `duplicate product id {product.id}`)
			end
			byProductId[product.id] = product
		end
		byKey[product.key] = product
		table.insert(products, product)
	end

	return {
		passes = passes,
		products = products,
		byKey = byKey,
		byPassId = byPassId,
		byProductId = byProductId,
	}
end

function Products.byKey(catalog: Catalog, key: string): Entry?
	return catalog.byKey[key]
end

function Products.pass(catalog: Catalog, key: string): Pass?
	local entry = catalog.byKey[key]
	if entry ~= nil and entry.kind == "pass" then
		return entry :: Pass
	end
	return nil
end

function Products.product(catalog: Catalog, key: string): Product?
	local entry = catalog.byKey[key]
	if entry ~= nil and entry.kind == "product" then
		return entry :: Product
	end
	return nil
end

function Products.passById(catalog: Catalog, id: number): Pass?
	return catalog.byPassId[id]
end

function Products.productById(catalog: Catalog, id: number): Product?
	return catalog.byProductId[id]
end

-- Keys of entries still carrying `id = 0`, for BuildHealth. Empty when fully published.
function Products.unresolved(catalog: Catalog): { string }
	local keys: { string } = {}
	for _, pass in catalog.passes do
		if pass.id == 0 then
			table.insert(keys, pass.key)
		end
	end
	for _, product in catalog.products do
		if product.id == 0 then
			table.insert(keys, product.key)
		end
	end
	return keys
end

-- The product flagged `adReward`, if any (RewardedVideo needs exactly one per placement).
function Products.adRewardProducts(catalog: Catalog): { Product }
	local list: { Product } = {}
	for _, product in catalog.products do
		if product.adReward then
			table.insert(list, product)
		end
	end
	return list
end

-- Combined pass grant for a set of owned keys: cashMult and luckMult multiply, seconds and
-- slots add, booleans OR. Pure, so the client can preview "what you'd get".
function Products.combineGrants(catalog: Catalog, ownedKeys: { string }): PassGrant
	local out: PassGrant =
		{ cashMult = 1, luckMult = 1, lockBonusSeconds = 0, extraSlots = 0, vip = false }
	for _, key in ownedKeys do
		local pass = Products.pass(catalog, key)
		if pass == nil then
			continue
		end
		local g = pass.grant
		if g.cashMult then
			out.cashMult = (out.cashMult :: number) * g.cashMult
		end
		if g.luckMult then
			out.luckMult = (out.luckMult :: number) * g.luckMult
		end
		if g.lockBonusSeconds then
			out.lockBonusSeconds = (out.lockBonusSeconds :: number) + g.lockBonusSeconds
		end
		if g.extraSlots then
			out.extraSlots = (out.extraSlots :: number) + g.extraSlots
		end
		if g.vip then
			out.vip = true
		end
		if g.chatTag and out.chatTag == nil then
			out.chatTag = g.chatTag
		end
		if g.offlineCapHours then
			out.offlineCapHours = math.max(out.offlineCapHours or 0, g.offlineCapHours)
		end
	end
	return out
end

-- Plain-data view for replication to the shop UI (no functions).
function Products.toClient(catalog: Catalog): { passes: { any }, products: { any } }
	local passes = {}
	for _, pass in catalog.passes do
		table.insert(passes, {
			key = pass.key,
			id = pass.id,
			name = pass.name,
			priceHint = pass.priceHint,
			kind = "pass",
			grant = table.clone(pass.grant),
		})
	end
	local products = {}
	for _, product in catalog.products do
		table.insert(products, {
			key = product.key,
			id = product.id,
			name = product.name,
			priceHint = product.priceHint,
			kind = "product",
			effect = table.clone(product.effect),
			paidRandom = product.paidRandom == true,
			adReward = product.adReward == true,
		})
	end
	return { passes = passes, products = products }
end

return Products
