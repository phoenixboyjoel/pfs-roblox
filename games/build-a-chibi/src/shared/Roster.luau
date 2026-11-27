--!strict
-- Roster: the characters whose parts roll down the belt, and the figure multipliers. Pure data
-- with no requires so the Lune spec can enumerate every figure name. GameConfig turns each
-- character into three belt items (Head, Body, Legs); edit the roster here, everything else in
-- GameConfig.
--
-- A-6 with the owner's exception of 2026-11-27 (docs/decisions/ADR-0003): original characters
-- only, never a licensed or look-alike character. The roster must survive swapping any single
-- character. No romance or flirt wording anywhere (services/NameDenylist is enforced by the spec
-- and by BuildHealth at boot).
--
-- TODO(joel): every `first`, `title`, `gait` and theme name below is placeholder player-facing
-- copy. Replace with your own wording; the spec re-checks all 1,728 composed names.

export type Character = {
	key: string,
	-- Name fragments, one per slot. A figure is named "<gait> <title> <first>".
	first: string, -- Head
	title: string, -- Body
	gait: string, -- Legs
	theme: string, -- Roster.themes key
	rarity: string, -- core Rarity.tiers name; all three parts share it
	-- Per PART. A figure earns the sum of its three parts times the match multiplier and is
	-- worth the sum of their prices.
	income: number,
	price: number,
	weight: number,
	luckAffected: boolean,
	rgb: { number },
}

local Roster = {}

Roster.themes = {
	kitchen = "Kitchen",
	sky = "Sky",
	storybook = "Storybook",
	stage = "Stage",
}

Roster.multipliers = {
	Perfect = 3,
	Duo = 1.5,
	Mashup = 1,
}

Roster.characters = {
	{
		key = "mochi",
		first = "Mochi",
		title = "Baker",
		gait = "Floury",
		theme = "kitchen",
		rarity = "Common",
		income = 1,
		price = 25,
		weight = 18,
		luckAffected = false,
		rgb = { 244, 214, 170 },
	},
	{
		key = "kite",
		first = "Kite",
		title = "Courier",
		gait = "Breezy",
		theme = "sky",
		rarity = "Common",
		income = 2,
		price = 60,
		weight = 16,
		luckAffected = false,
		rgb = { 120, 190, 230 },
	},
	{
		key = "quill",
		first = "Quill",
		title = "Librarian",
		gait = "Tiptoe",
		theme = "storybook",
		rarity = "Common",
		income = 3,
		price = 120,
		weight = 14,
		luckAffected = false,
		rgb = { 150, 120, 90 },
	},
	{
		key = "miso",
		first = "Miso",
		title = "Chef",
		gait = "Peppery",
		theme = "kitchen",
		rarity = "Uncommon",
		income = 6,
		price = 350,
		weight = 10,
		luckAffected = false,
		rgb = { 230, 120, 80 },
	},
	{
		key = "pixel",
		first = "Pixel",
		title = "Gamer",
		gait = "Speedy",
		theme = "stage",
		rarity = "Uncommon",
		income = 9,
		price = 700,
		weight = 9,
		luckAffected = false,
		rgb = { 110, 220, 150 },
	},
	{
		key = "nimbus",
		first = "Nimbus",
		title = "Pilot",
		gait = "Cloudy",
		theme = "sky",
		rarity = "Uncommon",
		income = 14,
		price = 1400,
		weight = 8,
		luckAffected = false,
		rgb = { 200, 210, 235 },
	},
	{
		key = "bramble",
		first = "Bramble",
		title = "Knight",
		gait = "Stompy",
		theme = "storybook",
		rarity = "Rare",
		income = 30,
		price = 4000,
		weight = 8,
		luckAffected = true,
		rgb = { 120, 150, 110 },
	},
	{
		key = "tempo",
		first = "Tempo",
		title = "Drummer",
		gait = "Bouncy",
		theme = "stage",
		rarity = "Rare",
		income = 48,
		price = 9000,
		weight = 6,
		luckAffected = true,
		rgb = { 240, 90, 120 },
	},
	{
		key = "taffy",
		first = "Taffy",
		title = "Barista",
		gait = "Sugary",
		theme = "kitchen",
		rarity = "Epic",
		income = 120,
		price = 30000,
		weight = 5,
		luckAffected = true,
		rgb = { 250, 170, 200 },
	},
	{
		key = "ember",
		first = "Ember",
		title = "Witch",
		gait = "Sparkly",
		theme = "storybook",
		rarity = "Epic",
		income = 200,
		price = 65000,
		weight = 3,
		luckAffected = true,
		rgb = { 170, 90, 200 },
	},
	{
		key = "comet",
		first = "Comet",
		title = "Astronaut",
		gait = "Floating",
		theme = "sky",
		rarity = "Legendary",
		income = 600,
		price = 250000,
		weight = 2,
		luckAffected = true,
		rgb = { 90, 100, 180 },
	},
	{
		key = "echo",
		first = "Echo",
		title = "Singer",
		gait = "Dancing",
		theme = "stage",
		rarity = "Mythic",
		income = 2500,
		price = 1200000,
		weight = 1,
		luckAffected = true,
		rgb = { 255, 210, 90 },
	},
} :: { Character }

return Roster
