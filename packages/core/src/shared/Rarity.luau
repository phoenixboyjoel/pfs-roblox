--!strict
-- Rarity: weighted tier rolls with luck scaling. Pure; Lune-testable.
--
-- Any table with `weight: number` (and optionally `luckAffected: boolean`, `name: string`)
-- can be rolled, so item catalogs roll directly without copying into tier entries.
-- `Color3` is only constructed inside `Rarity.color`, never at load time.

local Rarity = {}

export type RGB = { number }

export type Tier = {
	name: string,
	weight: number,
	luckAffected: boolean,
	rgb: RGB,
	-- 1 = Common … 7 = Secret. Higher is rarer.
	rank: number,
}

-- Random object (Roblox) or any `() -> number` returning a uniform value in [0, 1).
export type RNG = Random | (() -> number)

export type Odds = { name: string, weight: number, probability: number }

-- Default 7-tier ladder (weights sum to 100). Luck only touches Rare and above so a
-- 2x luck pass visibly doubles the rare-tier weights without changing the floor.
Rarity.tiers = table.freeze({
	table.freeze({
		name = "Common",
		weight = 55,
		luckAffected = false,
		rgb = { 200, 205, 212 },
		rank = 1,
	}),
	table.freeze({
		name = "Uncommon",
		weight = 25,
		luckAffected = false,
		rgb = { 118, 214, 120 },
		rank = 2,
	}),
	table.freeze({
		name = "Rare",
		weight = 12,
		luckAffected = true,
		rgb = { 76, 160, 255 },
		rank = 3,
	}),
	table.freeze({
		name = "Epic",
		weight = 5,
		luckAffected = true,
		rgb = { 178, 92, 255 },
		rank = 4,
	}),
	table.freeze({
		name = "Legendary",
		weight = 2,
		luckAffected = true,
		rgb = { 255, 180, 40 },
		rank = 5,
	}),
	table.freeze({
		name = "Mythic",
		weight = 0.8,
		luckAffected = true,
		rgb = { 255, 72, 120 },
		rank = 6,
	}),
	table.freeze({
		name = "Secret",
		weight = 0.2,
		luckAffected = true,
		rgb = { 34, 34, 44 },
		rank = 7,
	}),
} :: { Tier })

local tierByName: { [string]: Tier } = {}
for _, tier in Rarity.tiers do
	tierByName[tier.name] = tier
end

local function uniform(rng: RNG?): number
	if rng == nil then
		return math.random()
	end
	if typeof(rng) == "Random" then
		return (rng :: Random):NextNumber()
	end
	return (rng :: () -> number)()
end

local function entryWeight(entry: any, luck: number): number
	local weight = entry.weight
	if type(weight) ~= "number" or weight ~= weight or weight < 0 then
		return 0
	end
	if entry.luckAffected == true then
		return weight * luck
	end
	return weight
end

local function normalizeLuck(luck: number?): number
	if luck == nil or luck ~= luck or luck < 1 then
		return 1
	end
	return luck
end

function Rarity.byName(name: string): Tier?
	return tierByName[name]
end

-- Rank of a tier name (1 = Common). Unknown names rank 0.
function Rarity.rank(name: string): number
	local tier = tierByName[name]
	return if tier then tier.rank else 0
end

function Rarity.isAtLeast(name: string, minimum: string): boolean
	return Rarity.rank(name) >= Rarity.rank(minimum)
end

-- Total effective weight of a list under `luck`.
function Rarity.totalWeight<T>(entries: { T }, luck: number?): number
	local l = normalizeLuck(luck)
	local total = 0
	for _, entry in entries do
		total += entryWeight(entry, l)
	end
	return total
end

-- Pick one entry. Entries flagged `luckAffected` have their weight multiplied by `luck`
-- (>= 1), then everything is normalized. Deterministic when `rng` is supplied.
function Rarity.roll<T>(entries: { T }, luck: number?, rng: RNG?): T
	local count = #entries
	if count == 0 then
		error("Rarity.roll: entries is empty", 2)
	end
	local l = normalizeLuck(luck)
	local total = Rarity.totalWeight(entries, l)
	if total <= 0 then
		-- All weights zero: fall back to uniform so a mis-tuned table never errors live.
		local index = math.floor(uniform(rng) * count) + 1
		return entries[math.clamp(index, 1, count)]
	end
	local target = uniform(rng) * total
	local cumulative = 0
	for _, entry in entries do
		cumulative += entryWeight(entry, l)
		if target < cumulative then
			return entry
		end
	end
	-- Floating-point tail: return the last entry with non-zero weight.
	for i = count, 1, -1 do
		if entryWeight(entries[i], l) > 0 then
			return entries[i]
		end
	end
	return entries[count]
end

function Rarity.rollMany<T>(entries: { T }, count: number, luck: number?, rng: RNG?): { T }
	local results = table.create(math.max(0, count))
	for _ = 1, count do
		table.insert(results, Rarity.roll(entries, luck, rng))
	end
	return results
end

-- { name -> probability in [0, 1] } under `luck`, for odds UI. Entries without a `name`
-- are keyed by their index.
function Rarity.oddsTable<T>(entries: { T }, luck: number?): { [string]: number }
	local l = normalizeLuck(luck)
	local total = Rarity.totalWeight(entries, l)
	local odds: { [string]: number } = {}
	for index, entry in entries do
		local name = (entry :: any).name
		local key = if type(name) == "string" then name else tostring(index)
		odds[key] = if total > 0 then entryWeight(entry, l) / total else 0
	end
	return odds
end

-- Ordered odds list (same order as `entries`) for odds panels.
function Rarity.odds<T>(entries: { T }, luck: number?): { Odds }
	local l = normalizeLuck(luck)
	local total = Rarity.totalWeight(entries, l)
	local list: { Odds } = {}
	for index, entry in entries do
		local name = (entry :: any).name
		local weight = entryWeight(entry, l)
		table.insert(list, {
			name = if type(name) == "string" then name else tostring(index),
			weight = weight,
			probability = if total > 0 then weight / total else 0,
		})
	end
	return list
end

-- Entries whose tier rank is at least `minimum` (for "Mythic Lucky Block"-style products
-- that guarantee a floor). Entries are matched by their `rarity` or `name` field.
function Rarity.filterMin<T>(entries: { T }, minimum: string): { T }
	local floor = Rarity.rank(minimum)
	local out: { T } = {}
	for _, entry in entries do
		local e = entry :: any
		local tierName = if type(e.rarity) == "string" then e.rarity else e.name
		if type(tierName) == "string" and Rarity.rank(tierName) >= floor then
			table.insert(out, entry)
		end
	end
	return out
end

-- "1 in N" text for reveal UI (probability 0 -> "1 in ∞" avoided; returns "0").
function Rarity.oneIn(probability: number): string
	if probability <= 0 then
		return "0"
	end
	local n = 1 / probability
	if n < 10 then
		return string.format("1 in %.1f", n)
	end
	return string.format("1 in %d", math.floor(n + 0.5))
end

-- Color3 for a tier name or any table carrying `rgb`. Roblox-only (not called in Lune).
function Rarity.color(tierOrName: string | { rgb: RGB }): Color3
	local rgb: RGB? = nil
	if type(tierOrName) == "string" then
		local tier = tierByName[tierOrName]
		rgb = if tier then tier.rgb else nil
	else
		rgb = (tierOrName :: { rgb: RGB }).rgb
	end
	if rgb == nil then
		return Color3.fromRGB(255, 255, 255)
	end
	return Color3.fromRGB(rgb[1], rgb[2], rgb[3])
end

-- Seeded RNG function for tests and deterministic previews (Park–Miller minimal standard).
function Rarity.seededRng(seed: number): () -> number
	local state = math.max(1, math.floor(seed)) % 2147483647
	if state == 0 then
		state = 1
	end
	return function(): number
		state = (state * 48271) % 2147483647
		return (state - 1) / 2147483646
	end
end

return Rarity
