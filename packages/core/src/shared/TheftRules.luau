--!strict
-- TheftRules: pure anti-grief math for steal-genre games (newbie currency grab, per-pair
-- cooldown, underdog shield). Games pass their config numbers in; no Roblox dependency, so
-- every rule is Lune-tested (packages/core/tests/TheftRules.spec.luau).

local TheftRules = {}

-- Flat, capped currency grab used while the victim has the newbie aura: floor(cash * fraction)
-- but never more than `maxTake` (a non-compounding ceiling so repeated grabs cannot drain a
-- newbie geometrically). Never negative, never NaN.
function TheftRules.newbieTake(cash: number, fraction: number, maxTake: number): number
	if cash ~= cash or cash <= 0 or fraction ~= fraction or fraction <= 0 then
		return 0
	end
	local take = math.floor(cash * math.min(fraction, 1))
	if maxTake == maxTake and maxTake >= 0 then
		take = math.min(take, math.floor(maxTake))
	end
	return math.max(0, take)
end

-- Seconds left on a cooldown that started at `lastAt` (0/nil = never). 0 when ready.
function TheftRules.cooldownLeft(lastAt: number?, now: number, cooldown: number): number
	if lastAt == nil or lastAt <= 0 then
		return 0
	end
	return math.max(0, lastAt + cooldown - now)
end

-- Median of a list of numbers (copy is sorted; input untouched). 0 for an empty list.
function TheftRules.median(values: { number }): number
	local n = #values
	if n == 0 then
		return 0
	end
	local sorted = table.clone(values)
	table.sort(sorted)
	if n % 2 == 1 then
		return sorted[(n + 1) // 2]
	end
	return (sorted[n // 2] + sorted[n // 2 + 1]) / 2
end

-- Underdog shield: the victim is protected when their net worth is below `ratio` × the server
-- median of `worths` (every loaded online player, victim included) and at least `minPlayers`
-- (default 2) are online.
function TheftRules.isUnderdog(
	victimWorth: number,
	worths: { number },
	ratio: number,
	minPlayers: number?
): boolean
	if #worths < (minPlayers or 2) then
		return false
	end
	return victimWorth < ratio * TheftRules.median(worths)
end

-- Number of entries in `log` newer than `now - window` (the 24 h theft cap uses this).
function TheftRules.recentCount(log: { number }, now: number, window: number): number
	local n = 0
	for _, at in log do
		if at > now - window then
			n += 1
		end
	end
	return n
end

return TheftRules
