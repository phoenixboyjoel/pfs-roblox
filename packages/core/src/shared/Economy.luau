--!strict
-- Economy: pure income / rebirth / currency math shared by client and server.
-- No Roblox globals; Lune-testable. The server owns every number that reaches a profile.
--
-- Income model (Steal-a-Brainrot family, see docs/ARCHITECTURE.md §5):
--   income = base * (mutationMult + sum(traitMults)) * rebirthMult * passMult
-- One mutation per item, many stackable traits, then the permanent rebirth multiplier,
-- then the pass multiplier (2x Cash, VIP). Everything is clamped to CAP.

local Economy = {}

-- Hard ceiling for any stored currency or income value. Doubles stay exact well past
-- 2^53 only in magnitude, not precision, so display goes through Format.abbrev.
Economy.CAP = 1e30

export type Config = {
	-- rebirthMultiplier(n) = 1 + rebirthMultPerLevel * n unless rebirthMultTable overrides.
	rebirthMultPerLevel: number,
	-- Optional hand-tuned multiplier ladder: rebirthMultTable[n + 1] is the multiplier at
	-- n rebirths. Beyond the table the per-level slope continues from the last entry.
	rebirthMultTable: { number }?,
	-- rebirthCost(n) = rebirthBaseCost * rebirthGrowth ^ n unless costTable overrides.
	rebirthBaseCost: number,
	rebirthGrowth: number,
	-- Optional hand-tuned cost ladder: costTable[n + 1] is the price of the (n + 1)th
	-- rebirth. Beyond the table the geometric growth continues from the last entry.
	costTable: { number }?,
	-- Fraction of live income earned while offline (0..1).
	offlineEfficiency: number,
}

export type ConfigPatch = {
	rebirthMultPerLevel: number?,
	rebirthMultTable: { number }?,
	rebirthBaseCost: number?,
	rebirthGrowth: number?,
	costTable: { number }?,
	offlineEfficiency: number?,
}

local DEFAULTS: Config = {
	rebirthMultPerLevel = 0.5,
	rebirthMultTable = nil,
	rebirthBaseCost = 500_000,
	rebirthGrowth = 2.75,
	costTable = nil,
	offlineEfficiency = 0.5,
}

-- Reference ladder from the research (Steal a Brainrot R1..R19 cash requirements, Oct 2026).
-- Not the default; pass it as `costTable` from a game's GameConfig if the prototype wants
-- the exact genre pacing. Values in cash units.
Economy.REFERENCE_LADDER = table.freeze({
	500_000,
	1_500_000,
	12_500_000,
	35_000_000,
	100_000_000,
	350_000_000,
	1e9,
	5e9,
	12.5e9,
	125e9,
	800e9,
	3.5e12,
	14e12,
	40e12,
	100e12,
	1e15,
	2e15,
	10e15,
	30e15,
})

local config: Config = table.clone(DEFAULTS)

local function isFiniteNumber(n: any): boolean
	return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

-- Clamp any currency-like value into [0, CAP]. NaN, infinities and non-numbers become 0.
function Economy.clampCurrency(n: any): number
	if not isFiniteNumber(n) then
		if n == math.huge then
			return Economy.CAP
		end
		return 0
	end
	local value = n :: number
	if value < 0 then
		return 0
	end
	if value > Economy.CAP then
		return Economy.CAP
	end
	return value
end

-- Replace parts of the economy config (game GameConfig calls this once at boot on both
-- client and server so UI previews match server math).
function Economy.configure(patch: ConfigPatch)
	if patch.rebirthMultPerLevel ~= nil then
		config.rebirthMultPerLevel = patch.rebirthMultPerLevel
	end
	if patch.rebirthMultTable ~= nil then
		config.rebirthMultTable = table.clone(patch.rebirthMultTable)
	end
	if patch.rebirthBaseCost ~= nil then
		config.rebirthBaseCost = patch.rebirthBaseCost
	end
	if patch.rebirthGrowth ~= nil then
		config.rebirthGrowth = patch.rebirthGrowth
	end
	if patch.costTable ~= nil then
		config.costTable = table.clone(patch.costTable)
	end
	if patch.offlineEfficiency ~= nil then
		config.offlineEfficiency = math.clamp(patch.offlineEfficiency, 0, 1)
	end
end

-- Restore defaults (tests and hot-reload).
function Economy.reset()
	config = table.clone(DEFAULTS)
end

function Economy.getConfig(): Config
	return table.clone(config)
end

-- Sum of stackable trait multipliers. nil-safe; non-numbers are ignored.
function Economy.sumTraits(traitMults: { number }?): number
	if traitMults == nil then
		return 0
	end
	local total = 0
	for _, mult in traitMults do
		if isFiniteNumber(mult) then
			total += mult
		end
	end
	return total
end

-- income/sec for one placed item.
--   base          the item's base income/sec
--   mutationMult  the single mutation multiplier (1 when unmutated)
--   traitMults    stackable trait multipliers, summed and added to the mutation
--   rebirthMult   permanent multiplier from Economy.rebirthMultiplier(n)
--   passMult      gamepass multiplier (2x Cash, VIP) — 1 when none owned
function Economy.computeIncome(
	base: number,
	mutationMult: number,
	traitMults: { number }?,
	rebirthMult: number?,
	passMult: number?
): number
	local mutation = if isFiniteNumber(mutationMult) then mutationMult else 1
	local rebirth = if rebirthMult ~= nil and isFiniteNumber(rebirthMult) then rebirthMult else 1
	local pass = if passMult ~= nil and isFiniteNumber(passMult) then passMult else 1
	local income = base * (mutation + Economy.sumTraits(traitMults)) * rebirth * pass
	return Economy.clampCurrency(income)
end

-- Permanent multiplier at n rebirths. Default 1 + 0.5n (R1 = 1.5x, R10 = 6x).
function Economy.rebirthMultiplier(n: number): number
	local rebirths = math.max(0, math.floor(n))
	local ladder = config.rebirthMultTable
	if ladder ~= nil and #ladder > 0 then
		if rebirths + 1 <= #ladder then
			return ladder[rebirths + 1]
		end
		local overflow = rebirths - (#ladder - 1)
		return ladder[#ladder] + config.rebirthMultPerLevel * overflow
	end
	return 1 + config.rebirthMultPerLevel * rebirths
end

-- Cash required to perform the next rebirth when the player currently has n rebirths.
-- Geometric by default (500K, 1.375M, 3.78M, ...); a costTable gives hand-tuned ladders.
function Economy.rebirthCost(n: number): number
	local rebirths = math.max(0, math.floor(n))
	local ladder = config.costTable
	if ladder ~= nil and #ladder > 0 then
		if rebirths + 1 <= #ladder then
			return Economy.clampCurrency(ladder[rebirths + 1])
		end
		local overflow = rebirths + 1 - #ladder
		return Economy.clampCurrency(ladder[#ladder] * config.rebirthGrowth ^ overflow)
	end
	return Economy.clampCurrency(config.rebirthBaseCost * config.rebirthGrowth ^ rebirths)
end

-- Largest integer a double represents exactly; OrderedDataStore writes are clamped to it.
Economy.MAX_ORDERED = 2 ^ 53 - 1

-- Value for an OrderedDataStore write: scale, floor, clamp to [0, 2^53 - 1]. NaN -> 0,
-- +inf / anything past the cap -> MAX_ORDERED (review P2-4: 1e30 cash failed UpdateAsync forever).
function Economy.orderedValue(value: number, scale: number?): number
	local v = value * (scale or 1)
	if v ~= v then
		return 0
	end
	return math.clamp(math.floor(v), 0, Economy.MAX_ORDERED)
end

function Economy.canAfford(balance: number, cost: number): boolean
	if not isFiniteNumber(balance) or not isFiniteNumber(cost) then
		return false
	end
	return balance >= cost
end

-- Cash earned while away. Capped at capHours of accrual and paid at `efficiency`
-- (default from config, 0.5) of live income so returning beats idling.
function Economy.offlineAccrual(
	incomePerSec: number,
	secondsAway: number,
	capHours: number,
	efficiency: number?
): number
	if not isFiniteNumber(incomePerSec) or not isFiniteNumber(secondsAway) then
		return 0
	end
	local eff = if efficiency ~= nil then math.clamp(efficiency, 0, 1) else config.offlineEfficiency
	local capSeconds = math.max(0, capHours) * 3600
	local seconds = math.clamp(secondsAway, 0, capSeconds)
	return Economy.clampCurrency(incomePerSec * seconds * eff)
end

-- Convenience for shop math: price after a fractional discount (GroupPerk.discount).
function Economy.discounted(price: number, discount: number?): number
	local d = if discount ~= nil and isFiniteNumber(discount) then math.clamp(discount, 0, 1) else 0
	return Economy.clampCurrency(math.floor(price * (1 - d)))
end

return Economy
