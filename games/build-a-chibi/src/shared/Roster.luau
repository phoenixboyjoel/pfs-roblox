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
	look: Look,
}

-- How FigureArt draws a character. Style names are switched on in
-- server/services/FigureArt.luau; an unknown name adds nothing rather than erroring.
--   hair:   none | short | bob | bun | twin | spiky | long | mohawk | tied
--   hat:    none | toque | cap | bandana | headset | aviator | helmet | witch | bubble |
--           glasses | star
--   outfit: plain | apron | jacket | flightjacket | vest | cardigan | chefcoat | hoodie |
--           armor | robe | suit | stage
--   shoes:  plain | sneakers | boots | clogs | loafers | greaves | moonboots
export type Look = {
	skin: { number },
	hair: string,
	hairRgb: { number },
	hat: string,
	outfit: string,
	outfitRgb: { number },
	shoes: string,
	accent: { number },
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
		look = {
			skin = { 255, 224, 196 },
			hair = "bun",
			hairRgb = { 120, 80, 50 },
			hat = "toque",
			outfit = "apron",
			outfitRgb = { 244, 214, 170 },
			shoes = "clogs",
			accent = { 255, 252, 244 },
		},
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
		look = {
			skin = { 240, 200, 160 },
			hair = "short",
			hairRgb = { 60, 50, 45 },
			hat = "cap",
			outfit = "jacket",
			outfitRgb = { 120, 190, 230 },
			shoes = "sneakers",
			accent = { 255, 200, 60 },
		},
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
		look = {
			skin = { 255, 220, 190 },
			hair = "bob",
			hairRgb = { 90, 60, 110 },
			hat = "glasses",
			outfit = "cardigan",
			outfitRgb = { 150, 120, 90 },
			shoes = "loafers",
			accent = { 200, 60, 60 },
		},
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
		look = {
			skin = { 230, 180, 140 },
			hair = "tied",
			hairRgb = { 40, 35, 35 },
			hat = "bandana",
			outfit = "chefcoat",
			outfitRgb = { 230, 120, 80 },
			shoes = "clogs",
			accent = { 220, 60, 50 },
		},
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
		look = {
			skin = { 255, 214, 180 },
			hair = "spiky",
			-- Orange, not cyan: cyan hair with a headset reads as an existing character.
			hairRgb = { 255, 150, 40 },
			hat = "headset",
			outfit = "hoodie",
			outfitRgb = { 110, 220, 150 },
			shoes = "sneakers",
			accent = { 255, 80, 160 },
		},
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
		look = {
			skin = { 200, 150, 110 },
			hair = "short",
			hairRgb = { 240, 240, 245 },
			hat = "aviator",
			outfit = "flightjacket",
			outfitRgb = { 200, 210, 235 },
			shoes = "boots",
			accent = { 250, 120, 60 },
		},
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
		look = {
			skin = { 245, 205, 170 },
			hair = "short",
			hairRgb = { 150, 90, 50 },
			hat = "helmet",
			outfit = "armor",
			outfitRgb = { 120, 150, 110 },
			shoes = "greaves",
			accent = { 200, 50, 50 },
		},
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
		look = {
			skin = { 160, 110, 80 },
			hair = "mohawk",
			hairRgb = { 255, 60, 90 },
			hat = "none",
			outfit = "vest",
			outfitRgb = { 240, 90, 120 },
			shoes = "sneakers",
			accent = { 40, 40, 48 },
		},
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
		look = {
			skin = { 255, 226, 205 },
			hair = "twin",
			hairRgb = { 255, 150, 190 },
			hat = "none",
			outfit = "apron",
			outfitRgb = { 250, 170, 200 },
			shoes = "loafers",
			accent = { 120, 80, 60 },
		},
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
		look = {
			skin = { 235, 200, 175 },
			hair = "long",
			hairRgb = { 255, 120, 40 },
			hat = "witch",
			outfit = "robe",
			outfitRgb = { 170, 90, 200 },
			shoes = "boots",
			accent = { 255, 190, 60 },
		},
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
		look = {
			skin = { 225, 180, 150 },
			hair = "short",
			hairRgb = { 50, 50, 70 },
			hat = "bubble",
			outfit = "suit",
			outfitRgb = { 90, 100, 180 },
			shoes = "moonboots",
			accent = { 255, 120, 40 },
		},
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
		look = {
			skin = { 250, 215, 190 },
			hair = "long",
			hairRgb = { 90, 60, 200 },
			hat = "star",
			outfit = "stage",
			outfitRgb = { 255, 210, 90 },
			shoes = "boots",
			-- Pink trim: gold on a gold jacket did not read.
			accent = { 255, 110, 170 },
		},
	},
} :: { Character }

local byKey: { [string]: Character } = {}
for _, character in Roster.characters do
	byKey[character.key] = character
end
Roster.byKey = byKey

return Roster
