--!strict
-- GameConfig: THE one file a prototype edits. Theme names, items, prices, odds, timers,
-- products, codes. Everything else in games/<slug> reads from here through `Config.get` or by
-- requiring this module directly (client and server both can). The one exception is the
-- character roster, which lives in Roster.luau (pure data) so the Lune spec can check every
-- figure name; this file turns it into belt items.
--
-- Rules (docs/ARCHITECTURE.md §4, playbook A-6 with the owner's exception recorded in
-- docs/decisions/ADR-0003): original characters only, no memes with an identifiable creator, no
-- licensed IP, no romance or flirt wording, no links or social handles in any string. The
-- roster must survive swapping any single character.
--
-- All Roblox ids are 0 (unpublished placeholders); BuildHealth flags them as warnings until the
-- Creator Hub ids are pasted in. `Products.define` validates the catalog at load time.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Products = require(Shared.Products)

local FigureRules = require(script.Parent.FigureRules)
local Roster = require(script.Parent.Roster)

export type Item = {
	key: string,
	name: string,
	rarity: string, -- Rarity.tiers name
	income: number, -- base income per second
	price: number, -- cash price on the conveyor
	-- Roll weight on the conveyor. Rare+ entries are luck-affected (Rarity.roll).
	weight: number,
	luckAffected: boolean,
	-- Silhouette hint for the greybox model: "head" | "body" | "legs" for parts, "figure" for a
	-- finished figure (GameState.buildItemModel).
	shape: string,
	-- RGB for the greybox model.
	rgb: { number },
	-- Parts only: the mannequin slot ("Head" | "Body" | "Legs"), the Roster character and theme
	-- the part belongs to, and its word in the figure name.
	slot: string?,
	character: string?,
	theme: string?,
	fragment: string?,
	-- Finished figures only (FigureCatalog.resolve): "Perfect" | "Duo" | "Mashup".
	tier: string?,
}

local GameConfig = {}

GameConfig.game = {
	-- TODO(joel): working title. The final title is yours (owner gate); see
	-- docs/launch/build-a-chibi/brief.md for candidates.
	name = "Build a Chibi",
	slug = "build-a-chibi",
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

-- TODO(joel): placeholder nouns; every HUD string reads these.
GameConfig.theme = {
	creatureNoun = "Figure",
	pluralNoun = "Figures",
	partNoun = "Part",
	currencyName = "Coins",
	currencyIcon = "$",
	spawnerName = "Parts Line",
	baseNoun = "Workshop",
}

-- The belt roster: every Roster character becomes three parts (Head, Body, Legs). A part is an
-- ordinary belt item with `slot`, `character`, `theme` and `fragment` set; AssemblyService mounts
-- it on the buyer's mannequin instead of a plot slot. Finished figures are not listed here: their
-- definitions are derived from three parts by FigureCatalog.
local PART_SHAPE = { Head = "head", Body = "body", Legs = "legs" }

local function partName(character: Roster.Character, slot: string): string
	-- TODO(joel): part display names are placeholder copy.
	if slot == "Head" then
		return `{character.first} Head`
	elseif slot == "Body" then
		return `{character.title} Outfit`
	end
	return `{character.gait} Legs`
end

local function partFragment(character: Roster.Character, slot: string): string
	if slot == "Head" then
		return character.first
	elseif slot == "Body" then
		return character.title
	end
	return character.gait
end

local items: { Item } = {}
for _, character in Roster.characters do
	for _, slot in FigureRules.SLOTS do
		table.insert(items, {
			key = FigureRules.partKey(character.key, slot),
			name = partName(character, slot),
			rarity = character.rarity,
			income = character.income,
			price = character.price,
			weight = character.weight,
			luckAffected = character.luckAffected,
			shape = PART_SHAPE[slot],
			rgb = character.rgb,
			slot = slot,
			character = character.key,
			theme = character.theme,
			fragment = partFragment(character, slot),
		})
	end
end
GameConfig.items = items

-- Uploaded assets. 0 means "not uploaded": the game then draws that thing without it.
-- chibiKit is the one Model holding every character mesh (scripts/assets/chibi_kit/build_kit.py;
-- row in assets/ledger.csv). It must be owned by whoever owns the experience (your user, or the
-- group it is published under), or InsertService will refuse to load it.
GameConfig.assets = {
	chibiKit = 135806297922225,
}

-- Daily spin wheel. The menu, buttons and wheel art are BloxBase's free Spin Wheel template,
-- mounted from vendor/bloxbase-spinwheel (terms in assets/LICENSES.md); the server side is
-- SpinService. The roll and the "PRIZE CHANCES" list both read `weight` from this table.
-- No spins are sold: a free spin that pays Coins is not a paid random item. Before any Robux
-- spin pack is added, re-read the paid-random-items rules (odds, PolicyService, restricted
-- regions).
-- TODO(joel): every coin amount, every weight and the 24 hours are placeholders.
GameConfig.spin = {
	freeSpinHours = 24,
	spinSeconds = 5,
	extraTurns = 5,
	slices = 8, -- the wheel art has eight
	-- Clockwise from the top. `art` picks the icon: coin | bag | star.
	prizes = {
		{ weight = 30, coins = 50, art = "coin" },
		{ weight = 15, coins = 100, art = "coin" },
		{ weight = 20, coins = 150, art = "coin" },
		{ weight = 12, coins = 250, art = "coin" },
		{ weight = 10, coins = 400, art = "coin" },
		{ weight = 8, coins = 600, art = "bag" },
		{ weight = 4, coins = 1500, art = "bag" },
		{ weight = 1, coins = 5000, art = "star", jackpot = true },
	} :: { { weight: number, coins: number, art: string?, jackpot: boolean? } },
	-- Image ids from the BloxBase template (rows in assets/ledger.csv). Not ours: if one is
	-- taken down the slice shows no icon; the wheel still works.
	art = {
		wheel = 108343190906180,
		pointer = 17368169201,
		button = 17368197534,
		coin = 17368060122,
		bag = 15402870039,
		star = 17368097932,
	},
}

GameConfig.figure = {
	slots = FigureRules.SLOTS,
	multipliers = Roster.multipliers,
	themes = Roster.themes,
	-- Mounted on a new player's mannequin once (AssemblyService, profile Flags.starterKit) so the
	-- first figure needs a single purchase and lands inside the first minute. Its character is
	-- also the belt's floor (SpawnService), so it must be the cheapest in the roster.
	starterKit = { character = Roster.characters[1].key, slots = { "Head", "Body" } },
}

GameConfig.spawn = {
	-- A new item rolls onto the conveyor every N seconds.
	itemPeriodSeconds = 20,
	-- Globally synced restock (Appointment "Restock"): refreshes the belt with a guaranteed
	-- Rare+ every N seconds, same second on every server.
	restockSeconds = 300,
	restockMinRarity = "Rare",
	beltPositions = 8,
	-- Items the belt starts with at boot so the first reward lands inside 60 s. Six, so a fresh
	-- belt carries two of each slot (SpawnService keeps every slot type on the belt).
	initialItems = 6,
}

GameConfig.plot = {
	slots = 6,
	slotsPerRebirth = 1,
	-- 12, not the template's 16: the fourth pedestal row would sit where the mannequin stands.
	maxSlots = 12,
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
	-- Three floor parts (SpawnService keeps one per slot on the belt at the cheapest character's
	-- price), i.e. one whole figure. A rebirth resets cash to this and wipes every pedestal, so
	-- anything lower can leave a player with no income and no way to earn. BuildHealth blocks a
	-- build where this stops being true.
	startingCash = 75,
	rebirthBase = 500000,
	rebirthGrowth = 2.75,
	rebirthMultStep = 0.5,
	offlineCapHours = 8,
	offlineEfficiency = 0.5,
	-- Stolen items carry this fraction of their value as a cash bounty on delivery (0 = none).
	theftBounty = 0,
}

-- TODO(joel): every product `name` and `priceHint` below is the template's placeholder; names
-- and prices are yours to set.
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
	-- No paid lucky roll yet: Roblox requires numeric odds shown before a paid random purchase and
	-- this build has no odds panel. SpawnService.luckyRollInData already grants a whole figure,
	-- so adding the product back later is config only.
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

-- Every id is a free Creator Store upload by Roblox, APMOfficial or ProSoundEffects (Roblox's
-- own sounds and its licensed music and effects partners); rows in assets/ledger.csv. Chosen
-- from names and descriptions, not by ear. TODO(joel): listen and swap any that do not fit.
-- Keys with id 0 are skipped by Audio.
GameConfig.audio = {
	click = { id = 15675032796, volume = 0.5, channel = "ui" }, -- Roblox_UI_Small_Click
	open = { id = 15675024286, volume = 0.5, channel = "ui" }, -- Roblox_UI_Whoosh_01
	close = { id = 15675028888, volume = 0.4, channel = "ui" }, -- Roblox_UI_Whoosh_02
	error = { id = 15675075163, volume = 0.5, channel = "ui" }, -- Roblox_UI_Delete
	notify = { id = 15675085146, volume = 0.5, channel = "ui" }, -- Roblox_UI_Indicator
	coin = { id = 9126073064, volume = 0.5, pitchJitter = 0.08 }, -- Synth Sparkle Tone High Pitch Bell Tone Ding (SFX)
	purchase = { id = 9113728049, volume = 0.6 }, -- Cash Register 2 (SFX)
	place = { id = 15675055424, volume = 0.6 }, -- Roblox_UI_Cute_Pop
	reveal_common = { id = 15675043410, volume = 0.5 }, -- Roblox_UI_Tonal_Stinger
	reveal_rare = { id = 1842368599, volume = 0.7 }, -- Orchestral Effect (f)
	reveal_legendary = { id = 9040233151, volume = 0.9 }, -- Light Fun Orchestral Transition 03
	lock_on = { id = 9116785204, volume = 0.6 }, -- Metal Ratchet Small Ratchet Clicks 13 (SFX)
	lock_alarm = { id = 9113085764, volume = 0.6 }, -- Alarm Buzzer 5 (SFX)
	theft_start = { id = 1847488076, volume = 0.7 }, -- Quirky Mystery E
	theft_delivered = { id = 1840076509, volume = 0.8 }, -- Through the Roof (sting)
	rebirth = { id = 1839997938, volume = 0.9 }, -- Correct Answer 3
	restock = { id = 9114556826, volume = 0.6 }, -- Gas Pump Bell Cu Metallic Dinging Muted 1 (SFX)
	-- The spin wheel's own menu plays these three (SpinWheelConfig hands it the ids).
	spin_tick = { id = 15675059323, volume = 0.3 }, -- Roblox_UI_Bright_Click
	spin_win = { id = 1848287311, volume = 0.6 }, -- The Little Things - Hit
	spin_jackpot = { id = 1846251722, volume = 0.8 }, -- Fortune Fun "Star Prize"
	music_base = { id = 1836957400, volume = 0.35, channel = "music", looped = true }, -- Let Your Fingers Dance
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
