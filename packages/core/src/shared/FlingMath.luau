--!strict
-- FlingMath: pure maths for throw-to-acquire games (a projectile is flung down a lane, sweeps
-- up pickups that raise a capped luck multiplier, and the landing rolls an item from a band of
-- the rarity ladder). No Roblox types; every rule is Lune-tested
-- (packages/core/tests/FlingMath.spec.luau). The server calls these with its own inputs; the
-- client only ever sends `charge` and `aim`, both clamped here.
--
-- Lane space: `distance` runs along the lane from the launch point, `lateral` across it
-- (negative = left). The projectile's ground track is the straight line from (0, 0) to the
-- landing point, so a pickup is swept when the track passes within `sweepRadius` of it before
-- the projectile lands.

local FlingMath = {}

export type Lane = {
	minRange: number,
	maxRange: number,
	halfWidth: number,
	sweepRadius: number,
}

export type Mote = { distance: number, lateral: number }

export type Landing = { distance: number, lateral: number }

export type Luck = {
	base: number,
	perMote: number,
	cap: number,
}

-- An item-like entry: anything with a `rarity` tier name and a `weight`.
export type Rollable = { rarity: string, weight: number }

-- One entry of a pool built for a single roll. `luckAffected` is decided per pool (the upper
-- part of the band), not copied from the catalog, so luck matters in every egg tier.
export type PoolEntry<T> = { item: T, weight: number, luckAffected: boolean }

local function finite(value: any): boolean
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

-- Clamps a client-supplied scalar into [lo, hi]; non-numbers and NaN become `fallback`.
function FlingMath.clampInput(value: any, lo: number, hi: number, fallback: number): number
	if not finite(value) then
		return fallback
	end
	return math.clamp(value :: number, lo, hi)
end

-- Where a fling lands. `charge` in [0, 1] maps linearly onto [minRange, maxRange]; `aim` in
-- [-1, 1] maps onto the lane's half width at the landing distance.
function FlingMath.landing(charge: any, aim: any, lane: Lane): Landing
	local c = FlingMath.clampInput(charge, 0, 1, 0)
	local a = FlingMath.clampInput(aim, -1, 1, 0)
	return {
		distance = lane.minRange + (lane.maxRange - lane.minRange) * c,
		lateral = a * lane.halfWidth,
	}
end

-- Indices of the motes the ground track sweeps on the way to `landing`.
function FlingMath.swept(landing: Landing, motes: { Mote }, lane: Lane): { number }
	local hit: { number } = {}
	if landing.distance <= 0 then
		return hit
	end
	for index, mote in motes do
		if mote.distance < 0 or mote.distance > landing.distance then
			continue
		end
		local trackLateral = landing.lateral * (mote.distance / landing.distance)
		if math.abs(trackLateral - mote.lateral) <= lane.sweepRadius then
			table.insert(hit, index)
		end
	end
	return hit
end

-- Luck after sweeping `count` motes: base + perMote × count, never above the cap and never
-- below 1 (Rarity.roll treats anything under 1 as 1).
function FlingMath.luck(count: number, luck: Luck): number
	local n = if finite(count) then math.max(0, math.floor(count)) else 0
	local value = luck.base + luck.perMote * n
	return math.clamp(value, 1, math.max(1, luck.cap))
end

-- One mote from a uniform [0, 1) source, along [fromFraction, toFraction] of the lane's range.
-- With `fan`, its lateral is scaled by how far along it sits, so every mote lies inside the
-- fan of ground tracks a fling from the launch point can actually take.
function FlingMath.mote(
	lane: Lane,
	uniform: () -> number,
	fromFraction: number?,
	toFraction: number?,
	fan: boolean?
): Mote
	local from = fromFraction or 0.1
	local to = toFraction or 1
	local along = from + (to - from) * uniform()
	local reach = if fan then along else 1
	return {
		distance = lane.maxRange * along,
		lateral = (uniform() * 2 - 1) * lane.halfWidth * reach,
	}
end

-- Deterministic mote layout: `count` motes from `FlingMath.mote`.
function FlingMath.layout(
	count: number,
	lane: Lane,
	uniform: () -> number,
	fromFraction: number?,
	toFraction: number?,
	fan: boolean?
): { Mote }
	local motes: { Mote } = {}
	for _ = 1, math.max(0, math.floor(count)) do
		table.insert(motes, FlingMath.mote(lane, uniform, fromFraction, toFraction, fan))
	end
	return motes
end

export type Keep = "free" | "swap" | "none"

-- "A base keeps its best": where a newcomer earning `newcomer` goes among slots whose current
-- incomes are `incomes` (a negative entry is an empty slot). First empty slot; otherwise the
-- weakest occupied slot if the newcomer strictly out-earns it; otherwise nowhere.
function FlingMath.keepBest(incomes: { number }, newcomer: number): (Keep, number)
	local weakest = 0
	local weakestIncome = math.huge
	for slot, income in incomes do
		if income < 0 then
			return "free", slot
		end
		if income < weakestIncome then
			weakestIncome = income
			weakest = slot
		end
	end
	if weakest > 0 and finite(newcomer) and newcomer > weakestIncome then
		return "swap", weakest
	end
	return "none", 0
end

-- Builds the pool one egg rolls from: every item whose tier rank is inside
-- [minRank, maxRank], optionally raised to `floorRank` (the guaranteed-floor appointment egg).
-- Entries above the band's lowest tier are luck-affected. `rankOf` is Rarity.rank.
function FlingMath.pool<T>(
	items: { T },
	minRank: number,
	maxRank: number,
	rankOf: (rarity: string) -> number,
	floorRank: number?
): { PoolEntry<T> }
	local low = math.max(minRank, floorRank or minRank)
	if low > maxRank then
		low = maxRank
	end
	local entries: { PoolEntry<T> } = {}
	for _, item in items do
		local rollable = (item :: any) :: Rollable
		local rank = rankOf(rollable.rarity)
		if rank >= low and rank <= maxRank and rollable.weight > 0 then
			table.insert(entries, {
				item = item,
				weight = rollable.weight,
				luckAffected = rank > low,
			})
		end
	end
	return entries
end

-- Probability that `pool` yields the entry at `index` under `luck` (the number behind the
-- "1 in N" shown on a reveal). 0 when the index is out of range or the pool is empty.
function FlingMath.probability<T>(pool: { PoolEntry<T> }, index: number, luck: number): number
	local l = if finite(luck) and luck >= 1 then luck else 1
	local total = 0
	local own = 0
	for i, entry in pool do
		local weight = if entry.luckAffected then entry.weight * l else entry.weight
		total += weight
		if i == index then
			own = weight
		end
	end
	if total <= 0 then
		return 0
	end
	return own / total
end

-- Seconds a fling of `distance` stays in the air: linear between the two ends of the range.
function FlingMath.flightSeconds(
	distance: number,
	lane: Lane,
	minSeconds: number,
	maxSeconds: number
): number
	local span = lane.maxRange - lane.minRange
	local t = if span > 0 then math.clamp((distance - lane.minRange) / span, 0, 1) else 0
	return minSeconds + (maxSeconds - minSeconds) * t
end

return FlingMath
