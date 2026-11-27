--!strict
-- FigureRules: the pure rules of figure assembly. No requires and no Roblox APIs, so the same
-- file runs under Lune (games/build-a-chibi/tests/FigureRules.spec.luau) and in the place.
--
-- A figure is three parts, one per slot (Head, Body, Legs). Each part belongs to a character.
-- Any combination is valid:
--   Perfect  all three parts from one character
--   Duo      exactly two parts share a character
--   Mashup   three different characters
-- A finished figure is stored as an ordinary owned item whose key encodes the three character
-- keys, `fig:<head>+<body>+<legs>`; its value is always derived from the parts, never stored.

local FigureRules = {}

export type Tier = "Perfect" | "Duo" | "Mashup"

export type Multipliers = { Perfect: number, Duo: number, Mashup: number }

-- What scoring needs to know about one part.
export type PartInfo = {
	character: string,
	fragment: string, -- this part's word in the figure name
	rarity: string,
	rarityRank: number,
	income: number,
	price: number,
}

export type Score = {
	tier: Tier,
	name: string,
	income: number,
	price: number,
	rarity: string,
	multiplier: number,
}

-- The character fields the roster validator reads.
export type RosterEntry = {
	key: string,
	first: string, -- Head fragment
	title: string, -- Body fragment
	gait: string, -- Legs fragment
	theme: string,
	rarity: string,
	[string]: any,
}

FigureRules.SLOTS = table.freeze({ "Head", "Body", "Legs" })
FigureRules.PREFIX = "fig:"
FigureRules.SEPARATOR = "+"

local KEY_PATTERN = "^%l[%l%d_]*$"

function FigureRules.isCharacterKey(key: string): boolean
	return string.match(key, KEY_PATTERN) ~= nil
end

-- Key of the belt part for `character` in `slot` ("mochi", "Head" -> "mochi_head").
function FigureRules.partKey(character: string, slot: string): string
	return `{character}_{string.lower(slot)}`
end

function FigureRules.encode(head: string, body: string, legs: string): string
	local sep = FigureRules.SEPARATOR
	return `{FigureRules.PREFIX}{head}{sep}{body}{sep}{legs}`
end

function FigureRules.isFigureKey(key: string): boolean
	return string.sub(key, 1, #FigureRules.PREFIX) == FigureRules.PREFIX
end

-- Character keys of the head, body and legs, or nil when `key` is not a well-formed figure key.
function FigureRules.decode(key: string): (string?, string?, string?)
	if not FigureRules.isFigureKey(key) then
		return nil, nil, nil
	end
	local rest = string.sub(key, #FigureRules.PREFIX + 1)
	local parts = string.split(rest, FigureRules.SEPARATOR)
	if #parts ~= 3 then
		return nil, nil, nil
	end
	for _, part in parts do
		if not FigureRules.isCharacterKey(part) then
			return nil, nil, nil
		end
	end
	return parts[1], parts[2], parts[3]
end

function FigureRules.tier(head: string, body: string, legs: string): Tier
	if head == body and body == legs then
		return "Perfect"
	end
	if head == body or body == legs or head == legs then
		return "Duo"
	end
	return "Mashup"
end

-- "<legs word> <body word> <head word>", e.g. "Stompy Chef Echo".
function FigureRules.name(headFragment: string, bodyFragment: string, legsFragment: string): string
	return `{legsFragment} {bodyFragment} {headFragment}`
end

function FigureRules.score(
	head: PartInfo,
	body: PartInfo,
	legs: PartInfo,
	multipliers: Multipliers
): Score
	local tier: Tier = FigureRules.tier(head.character, body.character, legs.character)
	local multiplier = multipliers[tier]
	local best = head
	for _, part in { body, legs } do
		if part.rarityRank > best.rarityRank then
			best = part
		end
	end
	return {
		tier = tier,
		name = FigureRules.name(head.fragment, body.fragment, legs.fragment),
		income = (head.income + body.income + legs.income) * multiplier,
		price = head.price + body.price + legs.price,
		rarity = best.rarity,
		multiplier = multiplier,
	}
end

-- The mutation a finished figure keeps: the mutation of its most valuable part (by base price).
-- When several parts tie for most valuable, the strongest of their mutations. A mutation
-- multiplies the whole figure's income, so it must be paid for on the expensive part: a cheap
-- Rainbow part bolted onto two top-tier parts does not make a Rainbow figure.
-- `multiplierOf` is core Mutations.multiplier in the place.
function FigureRules.figureMutation(
	parts: { { price: number, mutation: string } },
	multiplierOf: (string) -> number
): string
	local topPrice = -math.huge
	for _, part in parts do
		if part.price > topPrice then
			topPrice = part.price
		end
	end
	local best: string? = nil
	local bestMult = -math.huge
	for _, part in parts do
		if part.price == topPrice then
			local mult = multiplierOf(part.mutation)
			if mult > bestMult then
				best = part.mutation
				bestMult = mult
			end
		end
	end
	return best or "None"
end

-- Slots (in SLOTS order) the workbench still needs.
function FigureRules.missingSlots(workbench: { [string]: any }): { string }
	local missing = {}
	for _, slot in FigureRules.SLOTS do
		if workbench[slot] == nil then
			table.insert(missing, slot)
		end
	end
	return missing
end

function FigureRules.isComplete(workbench: { [string]: any }): boolean
	return #FigureRules.missingSlots(workbench) == 0
end

function FigureRules.mountedCount(workbench: { [string]: any }): number
	return #FigureRules.SLOTS - #FigureRules.missingSlots(workbench)
end

-- First denylisted word in `text`, or nil. Whole words, case-insensitive, and a plain plural
-- counts ("kiss" also catches "kisses"). The list itself is passed in: it lives in a server-only
-- module (services/NameDenylist) so its words are never replicated to a client.
function FigureRules.deniedWord(text: string, denylist: { string }): string?
	local denied: { [string]: boolean } = {}
	for _, word in denylist do
		denied[string.lower(word)] = true
	end
	for word in string.gmatch(string.lower(text), "%a+") do
		if denied[word] then
			return word
		end
		for _, suffix in { "es", "s" } do
			if #word > #suffix and string.sub(word, -#suffix) == suffix then
				local stem = string.sub(word, 1, #word - #suffix)
				if denied[stem] then
					return stem
				end
			end
		end
	end
	return nil
end

-- Problems with a roster, as plain sentences. Empty means the roster is safe to ship: unique
-- well-formed keys, non-empty fragments, no fragment shared by two characters in the same slot
-- (two figures would get the same name), and no denylisted word in any fragment.
function FigureRules.validateRoster(roster: { RosterEntry }, denylist: { string }): { string }
	local issues: { string } = {}
	local seenKey: { [string]: boolean } = {}
	local seenFragment: { [string]: { [string]: string } } = { first = {}, title = {}, gait = {} }
	for index, entry in roster do
		local key = entry.key
		if type(key) ~= "string" or not FigureRules.isCharacterKey(key) then
			table.insert(issues, `character {index}: key must match lower_snake_case`)
			continue
		end
		if seenKey[key] then
			table.insert(issues, `character "{key}": duplicate key`)
		end
		seenKey[key] = true
		for _, field in { "first", "title", "gait" } do
			local value = (entry :: any)[field]
			if type(value) ~= "string" or value == "" then
				table.insert(issues, `character "{key}": {field} is empty`)
				continue
			end
			local lowered = string.lower(value)
			local owner = seenFragment[field][lowered]
			if owner ~= nil then
				table.insert(
					issues,
					`character "{key}": {field} "{value}" already used by "{owner}"`
				)
			end
			seenFragment[field][lowered] = key
			local denied = FigureRules.deniedWord(value, denylist)
			if denied ~= nil then
				table.insert(issues, `character "{key}": {field} "{value}" contains "{denied}"`)
			end
		end
		if type(entry.theme) ~= "string" or entry.theme == "" then
			table.insert(issues, `character "{key}": theme is empty`)
		end
		if type(entry.rarity) ~= "string" or entry.rarity == "" then
			table.insert(issues, `character "{key}": rarity is empty`)
		end
	end
	return issues
end

return FigureRules
