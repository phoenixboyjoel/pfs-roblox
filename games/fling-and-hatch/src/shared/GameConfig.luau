--!strict
-- GameConfig: THE one file a prototype edits. Theme names, items, prices, odds, timers,
-- products, codes. Everything else in games/<slug> reads from here through `Config.get` or by
-- requiring this module directly (client and server both can).
--
-- Rules (docs/ARCHITECTURE.md §4, playbook A-6): original creature names only, no memes with an
-- identifiable creator, no licensed IP, no links or social handles in any string. The roster
-- must survive swapping any single creature.
--
-- All Roblox ids are 0 (unpublished placeholders); BuildHealth flags them as warnings until the
-- Creator Hub ids are pasted in. `Products.define` validates the catalog at load time.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Products = require(Shared.Products)

export type Item = {
	key: string,
	name: string,
	rarity: string, -- Rarity.tiers name
	income: number, -- base income per second
	price: number, -- cash price on the conveyor
	-- Roll weight on the conveyor. Rare+ entries are luck-affected (Rarity.roll).
	weight: number,
	luckAffected: boolean,
	-- Silhouette hint for the procedural placeholder model: "ball" | "block" | "cone" | "tall".
	shape: string,
	-- RGB for the placeholder model body.
	rgb: { number },
}

local GameConfig = {}

GameConfig.game = {
	-- TODO(joel): working title only. The public title is an owner decision (brief.md).
	name = "Fling & Hatch",
	slug = "fling-and-hatch",
	universeId = 0,
	placeId = 0,
	groupId = 0,
	serverSize = 6,
	adminUserIds = { 4744569863 },
}

-- Server size feeds Config.server.size for core; keep both in sync.
GameConfig.server = {
	size = GameConfig.game.serverSize,
}

GameConfig.theme = {
	creatureNoun = "Critter",
	pluralNoun = "Critters",
	currencyName = "Coins",
	currencyIcon = "$",
	spawnerName = "Launch Pad",
	-- The 5-minute appointment (HUD timer label and its toast).
	appointmentName = "Golden Egg",
	baseNoun = "Burrow",
}

-- 12 starter creatures. Weights sum to 100 across tiers roughly like Rarity.tiers so the
-- conveyor shows mostly commons with a visible chance of something shiny.
GameConfig.items = {
	{
		key = "puddle_frog",
		name = "Puddle Frog",
		rarity = "Common",
		income = 1,
		price = 25,
		weight = 18,
		luckAffected = false,
		shape = "ball",
		rgb = { 120, 190, 90 },
	},
	{
		key = "sock_mouse",
		name = "Sock Mouse",
		rarity = "Common",
		income = 2,
		price = 60,
		weight = 16,
		luckAffected = false,
		shape = "block",
		rgb = { 200, 180, 150 },
	},
	{
		key = "button_beetle",
		name = "Button Beetle",
		rarity = "Common",
		income = 3,
		price = 120,
		weight = 14,
		luckAffected = false,
		shape = "ball",
		rgb = { 90, 80, 120 },
	},
	{
		key = "teacup_turtle",
		name = "Teacup Turtle",
		rarity = "Uncommon",
		income = 6,
		price = 350,
		weight = 10,
		luckAffected = false,
		shape = "block",
		rgb = { 80, 150, 130 },
	},
	{
		key = "lantern_moth",
		name = "Lantern Moth",
		rarity = "Uncommon",
		income = 9,
		price = 700,
		weight = 9,
		luckAffected = false,
		shape = "cone",
		rgb = { 240, 200, 90 },
	},
	{
		key = "pocket_goat",
		name = "Pocket Goat",
		rarity = "Uncommon",
		income = 14,
		price = 1400,
		weight = 8,
		luckAffected = false,
		shape = "tall",
		rgb = { 220, 220, 210 },
	},
	{
		key = "velvet_otter",
		name = "Velvet Otter",
		rarity = "Rare",
		income = 30,
		price = 4000,
		weight = 8,
		luckAffected = true,
		shape = "tall",
		rgb = { 140, 90, 60 },
	},
	{
		key = "copper_crab",
		name = "Copper Crab",
		rarity = "Rare",
		income = 48,
		price = 9000,
		weight = 6,
		luckAffected = true,
		shape = "block",
		rgb = { 200, 110, 60 },
	},
	{
		key = "marble_owl",
		name = "Marble Owl",
		rarity = "Epic",
		income = 120,
		price = 30000,
		weight = 5,
		luckAffected = true,
		shape = "cone",
		rgb = { 230, 230, 240 },
	},
	{
		key = "ember_fox",
		name = "Ember Fox",
		rarity = "Epic",
		income = 200,
		price = 65000,
		weight = 3,
		luckAffected = true,
		shape = "tall",
		rgb = { 255, 120, 50 },
	},
	{
		key = "thunder_yak",
		name = "Thunder Yak",
		rarity = "Legendary",
		income = 600,
		price = 250000,
		weight = 2,
		luckAffected = true,
		shape = "block",
		rgb = { 70, 70, 110 },
	},
	{
		key = "glass_whale",
		name = "Glass Whale",
		rarity = "Mythic",
		income = 2500,
		price = 1200000,
		weight = 1,
		luckAffected = true,
		shape = "tall",
		rgb = { 150, 210, 240 },
	},
} :: { Item }

-- The 5-minute appointment. Same second on every server: every player present gets one
-- Golden charge (double luck on their next fling).
GameConfig.spawn = {
	restockSeconds = 300,
}

export type Egg = {
	key: string,
	name: string,
	price: number,
	-- Band of Rarity.tiers this egg hatches from (inclusive tier names). Bands do not overlap.
	minRarity: string,
	maxRarity: string,
	rgb: { number },
}

-- Egg tiers, gated by price only. Each costs what the belt charged for the cheapest item of
-- its band. NOT TUNED (brief.md, Economy).
-- TODO(joel): egg names are placeholders.
GameConfig.eggs = {
	{
		key = "plain",
		name = "Plain Egg",
		price = 25,
		minRarity = "Common",
		maxRarity = "Uncommon",
		rgb = { 236, 226, 204 },
	},
	{
		key = "speckled",
		name = "Speckled Egg",
		price = 4000,
		minRarity = "Rare",
		maxRarity = "Epic",
		rgb = { 132, 188, 196 },
	},
	{
		key = "gilded",
		name = "Gilded Egg",
		price = 250000,
		minRarity = "Legendary",
		maxRarity = "Mythic",
		rgb = { 236, 186, 84 },
	},
} :: { Egg }

GameConfig.fling = {
	-- Every egg flies this far from the Launch Pad (studs). Aim picks the line, not the range.
	range = 220,
	-- Half the valley's width at the landing distance: full left / full right aim.
	-- 40 against a sweep of 3 puts about two motes on an average line and four on a good
	-- one; at 16 against 5 the first playtest swept 9 of 14 on a single throw.
	halfWidth = 40,
	-- A mote is swept when the egg's ground track passes this close to it.
	sweepRadius = 3,
	moteCount = 14,
	-- Luck = luckBase + luckPerMote x motes swept, capped. Rarity roll only; mutations roll
	-- at their normal odds (brief.md, Luck).
	luckBase = 1,
	luckPerMote = 0.25,
	luckCap = 2,
	-- A Golden charge multiplies one fling's luck by this.
	goldenLuckMult = 2,
	-- Pass, group and live-ops luck multiply the fling's luck; the product stops here.
	luckHardCap = 6,
	flightSeconds = 3,
	-- A hatch that cannot beat anything in a full burrow is released for this share of what
	-- its egg cost. Must stay below 1 so it can never be farmed.
	consolationFraction = 0.2,
	padDistance = 14,
}

GameConfig.plot = {
	slots = 6,
	slotsPerRebirth = 1,
	maxSlots = 16,
	-- Items held while the base is full. Bounded so a profile can never outgrow the DataStore
	-- key; an item that does not fit is refunded at `pocketOverflowRefund` of its price.
	pocketMax = 24,
	pocketOverflowRefund = 0.5,
}

GameConfig.lock = {
	baseSeconds = 60,
	perRebirthSeconds = 10,
	-- Used only when the VIP pass grant has no `lockBonusSeconds` of its own (applied once).
	vipBonusSeconds = 10,
	cooldownSeconds = 300,
}

GameConfig.theft = {
	carrySpeedMult = 0.6,
	dropOnHit = true,
	newbieAuraHours = 24,
	-- Newbie aura: thieves take only currency, never items: floor(cash × fraction) capped at
	-- `newbieMaxTake`, at most once per `newbieCooldownSeconds` per (thief, victim) pair, and
	-- every grab counts toward `capPerVictimPer24h` like an item theft.
	newbieCurrencyFraction = 0.05,
	newbieMaxTake = 500,
	newbieCooldownSeconds = 60,
	capPerVictimPer24h = 3,
	-- Underdog shield: a victim whose net worth is below `underdogRatio` × the server median
	-- (needs >= 2 loaded players) cannot be stolen from unless they stole in the last 24 h.
	underdogRatio = 0.25,
	underdogForfeitHours = 24,
	-- Prompt distances in studs.
	pickupDistance = 10,
	deliverDistance = 10,
}

-- Movement ceilings for the server-side speed checks (AntiExploit.watchMovement and the
-- carrier check in TheftService). Keep `baseWalkSpeed` equal to StarterPlayer.CharacterWalkSpeed
-- in default.project.json.
GameConfig.movement = {
	baseWalkSpeed = 16,
	speedCoilWalkSpeed = 24,
	-- Allowed overshoot of the intended speed before a sample window counts as speeding
	-- (everyone's AntiExploit movement watch).
	tolerance = 1.5,
	-- Tighter overshoot for carriers (TheftService): 24 × carrySpeedMult 0.6 × 1.2 = 17.3 studs/s
	-- for a Speed Coil carrier, about a victim's own walk speed (verification P2).
	carrierTolerance = 1.2,
}

GameConfig.economy = {
	startingCash = 50,
	rebirthBase = 500000,
	rebirthGrowth = 2.75,
	rebirthMultStep = 0.5,
	offlineCapHours = 8,
	offlineEfficiency = 0.5,
	-- Stolen items carry this fraction of their value as a cash bounty on delivery (0 = none).
	theftBounty = 0,
}

local passes: { Products.Pass } = {
	{
		key = "x2Cash",
		id = 0,
		name = "x2 Coins",
		priceHint = 299,
		kind = "pass",
		grant = { cashMult = 2 },
	},
	{
		key = "vip",
		id = 0,
		name = "VIP",
		priceHint = 499,
		kind = "pass",
		grant = { vip = true, lockBonusSeconds = 10, chatTag = "VIP", cashMult = 1.25 },
	},
	{
		key = "speedCoil",
		id = 0,
		name = "Speed Coil",
		priceHint = 199,
		kind = "pass",
		grant = {},
	},
}

local products: { Products.Product } = {
	{
		key = "cashSmall",
		id = 0,
		name = "Coin Pouch",
		priceHint = 49,
		kind = "product",
		effect = { cash = 5000 },
	},
	{
		key = "cashMedium",
		id = 0,
		name = "Coin Chest",
		priceHint = 199,
		kind = "product",
		effect = { cash = 30000 },
	},
	{
		key = "cashLarge",
		id = 0,
		name = "Coin Vault",
		priceHint = 799,
		kind = "product",
		effect = { cash = 200000 },
	},
	{
		key = "luckyRoll",
		id = 0,
		name = "Lucky Roll",
		priceHint = 49,
		kind = "product",
		effect = { luckyBlock = { minRarity = "Rare" } },
		paidRandom = true,
	},
	{
		key = "rebirthSkip",
		id = 0,
		name = "Instant Rebirth",
		priceHint = 499,
		kind = "product",
		effect = { rebirthSkip = 1 },
	},
	{
		key = "adReward",
		id = 0,
		name = "Free Coins",
		priceHint = 0,
		kind = "product",
		effect = { cash = 1000 },
		adReward = true,
	},
}

GameConfig.products = Products.define({ passes = passes, products = products })

-- Developer product ids that were deliberately removed from the catalog. A receipt for one of
-- these is acknowledged (with an ERROR log) so it cannot retry forever. Any OTHER id missing
-- from the catalog (version rollout, mistyped id) always gets NotProcessedYet so a real
-- purchase is never lost (verification 2026-11-01, P0-3 P2). Add an id here only after its
-- product is off sale and every live server runs a build without it.
GameConfig.monetization = {
	retiredProductIds = {} :: { number },
}

GameConfig.codes = {
	{ code = "WELCOME", reward = { cash = 1000 }, maxUses = 100000 },
}

GameConfig.group = {
	perk = { luckMult = 1.1, shopDiscount = 0.05 },
}

-- Weekly "admin abuse" window, in UTC (Lua has no time-zone database). US Eastern observes
-- DST: 19:00 UTC is 2 PM EST (early Nov – mid Mar) and 3 PM EDT (mid Mar – early Nov). Move
-- `startHourUtc` to 18 on the second Sunday of March and back to 19 on the first Sunday of
-- November to keep the window at 2 PM ET (the 2026-11-01 change is already applied).
GameConfig.liveOps = {
	adminAbuse = {
		weekdayUtc = 6, -- 0 = Sunday … 6 = Saturday
		startHourUtc = 19,
		durationMinutes = 60,
	},
}

GameConfig.analytics = {
	enabledInStudio = false,
}

-- Keys with id 0 are skipped by Audio (logged once). Fill from assets/ledger.csv rows.
GameConfig.audio = {
	click = { id = 0, volume = 0.5, channel = "ui" },
	open = { id = 0, volume = 0.5, channel = "ui" },
	close = { id = 0, volume = 0.4, channel = "ui" },
	error = { id = 0, volume = 0.5, channel = "ui" },
	notify = { id = 0, volume = 0.5, channel = "ui" },
	coin = { id = 0, volume = 0.5, pitchJitter = 0.08 },
	purchase = { id = 0, volume = 0.6 },
	place = { id = 0, volume = 0.6 },
	reveal_common = { id = 0, volume = 0.5 },
	reveal_rare = { id = 0, volume = 0.7 },
	reveal_legendary = { id = 0, volume = 0.9 },
	lock_on = { id = 0, volume = 0.6 },
	lock_alarm = { id = 0, volume = 0.6 },
	theft_start = { id = 0, volume = 0.7 },
	theft_delivered = { id = 0, volume = 0.8 },
	rebirth = { id = 0, volume = 0.9 },
	restock = { id = 0, volume = 0.6 },
	music_base = { id = 0, volume = 0.35, channel = "music", looped = true },
}

GameConfig.admin = {
	userIds = GameConfig.game.adminUserIds,
}

GameConfig.data = {
	storeName = `{GameConfig.game.slug}_v1`,
}

-- Item lookup by key (built once).
local byKey: { [string]: Item } = {}
for _, item in GameConfig.items do
	byKey[item.key] = item
end
GameConfig.itemByKey = byKey

return GameConfig
