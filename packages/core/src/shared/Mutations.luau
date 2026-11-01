--!strict
-- Mutations: the one-per-item multiplier layer plus stackable traits. Pure; Lune-testable.
--
-- Natural conveyor odds (research, Oct 2026): Gold 10% ×1.25, Diamond 5% ×1.5, Rainbow 1% ×10,
-- otherwise None ×1. Everything above Rainbow (Lava 6 … Eclipse 14) is event-only: it is
-- registered with `registerEvent` and only becomes rollable while LiveOps sets event odds.
--
-- Income = base × (mutation + Σ traits) × rebirth × pass — see Economy.computeIncome.

local Mutations = {}

export type RGB = { number }

export type Mutation = {
	name: string,
	mult: number,
	-- Natural roll chance in [0, 1]; 0 for event-only tiers.
	chance: number,
	luckAffected: boolean,
	eventOnly: boolean,
	rgb: RGB,
}

export type RNG = Random | (() -> number)

Mutations.NONE = "None"

local NATURAL: { Mutation } = {
	{
		name = "Gold",
		mult = 1.25,
		chance = 0.10,
		luckAffected = true,
		eventOnly = false,
		rgb = { 255, 210, 64 },
	},
	{
		name = "Diamond",
		mult = 1.5,
		chance = 0.05,
		luckAffected = true,
		eventOnly = false,
		rgb = { 115, 230, 255 },
	},
	{
		name = "Rainbow",
		mult = 10,
		chance = 0.01,
		luckAffected = true,
		eventOnly = false,
		rgb = { 255, 85, 220 },
	},
}

-- Event-tier reference ladder from the research. Not registered by default: a game's
-- GameConfig (or LiveOps) calls `Mutations.registerEvent(name, mult)` for the tiers it ships.
Mutations.REFERENCE_EVENT_TIERS = table.freeze({
	Lava = 6,
	Galaxy = 7,
	YinYang = 7.5,
	Radioactive = 8.5,
	Cursed = 9,
	Divine = 10,
	Cyber = 11,
	Disco = 11,
	Phantom = 12,
	Crystal = 13,
	Prismatic = 13,
	Eclipse = 14,
})

local registry: { [string]: Mutation } = {}
local order: { string } = {}
local traits: { [string]: number } = {}
-- Active event odds: name -> chance in [0, 1], set by LiveOps while an event runs.
local eventOdds: { [string]: number } = {}

local function register(entry: Mutation)
	if registry[entry.name] == nil then
		table.insert(order, entry.name)
	end
	registry[entry.name] = entry
end

local function installDefaults()
	registry = {}
	order = {}
	traits = {}
	eventOdds = {}
	register({
		name = Mutations.NONE,
		mult = 1,
		chance = 0,
		luckAffected = false,
		eventOnly = false,
		rgb = { 245, 245, 245 },
	})
	for _, entry in NATURAL do
		register(table.clone(entry))
	end
end

installDefaults()

local function uniform(rng: RNG?): number
	if rng == nil then
		return math.random()
	end
	if typeof(rng) == "Random" then
		return (rng :: Random):NextNumber()
	end
	return (rng :: () -> number)()
end

local function normalizeLuck(luck: number?): number
	if luck == nil or luck ~= luck or luck < 1 then
		return 1
	end
	return luck
end

-- Register (or re-tune) an event-only mutation tier. Not rollable until LiveOps sets odds.
function Mutations.registerEvent(name: string, mult: number, rgb: RGB?)
	assert(type(name) == "string" and #name > 0, "Mutations.registerEvent: name required")
	assert(type(mult) == "number" and mult > 0, "Mutations.registerEvent: mult must be > 0")
	register({
		name = name,
		mult = mult,
		chance = 0,
		luckAffected = true,
		eventOnly = true,
		rgb = rgb or { 255, 120, 60 },
	})
end

function Mutations.registerEvents(tiers: { [string]: number })
	for name, mult in tiers do
		Mutations.registerEvent(name, mult)
	end
end

-- Re-tune a natural tier (GameConfig override). chance in [0, 1].
function Mutations.setNatural(name: string, mult: number, chance: number, rgb: RGB?)
	assert(name ~= Mutations.NONE, "Mutations.setNatural: None is implicit")
	local existing = registry[name]
	register({
		name = name,
		mult = mult,
		chance = math.clamp(chance, 0, 1),
		luckAffected = true,
		eventOnly = false,
		rgb = rgb or (if existing then existing.rgb else { 255, 255, 255 }),
	})
end

-- Stackable trait multipliers (e.g. Rain 2.5, Snow 3, Fire 5). Names resolve in stackTraits.
function Mutations.registerTrait(name: string, mult: number)
	assert(type(mult) == "number" and mult >= 0, "Mutations.registerTrait: mult must be >= 0")
	traits[name] = mult
end

function Mutations.traitMultiplier(name: string): number
	return traits[name] or 0
end

-- Σ of trait multipliers. Accepts trait names (looked up; unknown = 0) or raw numbers.
function Mutations.stackTraits(list: { string | number }?): number
	if list == nil then
		return 0
	end
	local total = 0
	for _, item in list do
		if type(item) == "number" then
			if item == item then
				total += item
			end
		elseif type(item) == "string" then
			total += traits[item] or 0
		end
	end
	return total
end

function Mutations.multiplier(name: string?): number
	if name == nil then
		return 1
	end
	local entry = registry[name]
	return if entry then entry.mult else 1
end

-- mutation + Σ traits, the parenthesised factor in Economy.computeIncome.
function Mutations.totalMultiplier(mutation: string?, traitList: { string | number }?): number
	return Mutations.multiplier(mutation) + Mutations.stackTraits(traitList)
end

function Mutations.get(name: string): Mutation?
	return registry[name]
end

function Mutations.isKnown(name: string): boolean
	return registry[name] ~= nil
end

function Mutations.isEventOnly(name: string): boolean
	local entry = registry[name]
	return entry ~= nil and entry.eventOnly
end

-- Registered names in registration order (None first, naturals, then events).
function Mutations.names(): { string }
	return table.clone(order)
end

function Mutations.events(): { string }
	local list = {}
	for _, name in order do
		if registry[name].eventOnly then
			table.insert(list, name)
		end
	end
	return list
end

-- LiveOps hooks: while an event runs, `name` rolls at `chance` (0..1). Works for event-only
-- tiers (making them rollable) and naturals (overriding their chance).
function Mutations.setEventOdds(name: string, chance: number)
	assert(registry[name] ~= nil, `Mutations.setEventOdds: unknown mutation {name}`)
	eventOdds[name] = math.clamp(chance, 0, 1)
end

function Mutations.clearEventOdds(name: string?)
	if name == nil then
		eventOdds = {}
	else
		eventOdds[name] = nil
	end
end

function Mutations.activeEventOdds(): { [string]: number }
	return table.clone(eventOdds)
end

-- Build the {name -> chance} table for a roll. Luck (>= 1) scales luckAffected tiers; the
-- None remainder absorbs the rest. If the boosted sum exceeds 1 the table is normalized so
-- extreme luck never produces negative None odds.
local function buildOdds(luck: number, includeEvents: boolean): ({ string }, { number })
	local names: { string } = {}
	local chances: { number } = {}
	local sum = 0
	for _, name in order do
		local entry = registry[name]
		if name == Mutations.NONE then
			continue
		end
		local chance = entry.chance
		if includeEvents and eventOdds[name] ~= nil then
			chance = eventOdds[name]
		elseif entry.eventOnly then
			continue
		end
		if entry.luckAffected then
			chance *= luck
		end
		if chance > 0 then
			table.insert(names, name)
			table.insert(chances, chance)
			sum += chance
		end
	end
	if sum > 1 then
		for i, chance in chances do
			chances[i] = chance / sum
		end
		sum = 1
	end
	table.insert(names, Mutations.NONE)
	table.insert(chances, 1 - sum)
	return names, chances
end

local function pick(names: { string }, chances: { number }, rng: RNG?): string
	local target = uniform(rng)
	local cumulative = 0
	for i, chance in chances do
		cumulative += chance
		if target < cumulative then
			return names[i]
		end
	end
	return names[#names]
end

-- Natural conveyor roll: Gold/Diamond/Rainbow/None only, ignoring any live event odds.
function Mutations.rollNatural(rng: RNG?, luck: number?): string
	local names, chances = buildOdds(normalizeLuck(luck), false)
	return pick(names, chances, rng)
end

-- Live roll: natural odds plus whatever LiveOps has switched on via setEventOdds.
function Mutations.roll(rng: RNG?, luck: number?): string
	local names, chances = buildOdds(normalizeLuck(luck), true)
	return pick(names, chances, rng)
end

-- {name -> probability} for odds UI. includeEvents defaults to true.
function Mutations.oddsTable(luck: number?, includeEvents: boolean?): { [string]: number }
	local names, chances = buildOdds(normalizeLuck(luck), includeEvents ~= false)
	local odds: { [string]: number } = {}
	for i, name in names do
		odds[name] = chances[i]
	end
	return odds
end

-- Color3 for a mutation (Roblox only; never called in Lune).
function Mutations.color(name: string): Color3
	local entry = registry[name]
	if entry == nil then
		return Color3.fromRGB(255, 255, 255)
	end
	return Color3.fromRGB(entry.rgb[1], entry.rgb[2], entry.rgb[3])
end

-- Restore defaults (tests, hot reload). Drops registered events, traits and live odds.
function Mutations.reset()
	installDefaults()
end

return Mutations
