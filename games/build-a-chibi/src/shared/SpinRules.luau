--!strict
-- SpinRules: the pure half of the daily spin wheel. Which slice a roll lands on, the odds shown
-- to the player, when the next free spin is due, and the angle the wheel stops at. No Roblox
-- services, so the server, the client and the Lune spec all use the same numbers.
--
-- The wheel maths (slice i sits (i - 1) * 360 / count degrees clockwise from the top; the stop
-- angle; the fast-start, slow-stop ease) is ported from BloxBase's free Spin Wheel template,
-- whose terms allow customising and publishing it (assets/LICENSES.md). The server rolls with
-- `pick`; the template's menu draws its odds list and stop angle with its own copies of the same
-- maths, fed the same weights by SpinWheelConfig. `odds`, `stopAngle`, `sliceAt` and `ease` here
-- are that maths in testable form: the spec proves a large sample of picks matches the odds.

local SpinRules = {}

export type Prize = {
	-- Relative chance: bigger is more common. Weights need not add up to anything.
	weight: number,
	coins: number,
	-- Which icon the wheel shows, and whether a win is announced. Not used by the rules.
	art: string?,
	jackpot: boolean?,
}

export type State = {
	-- Unix seconds when the next free spin becomes available (0 = available now).
	freeAt: number,
	-- Banked spins (none are sold in this build; kept so a later grant has somewhere to go).
	spins: number,
}

function SpinRules.totalWeight(prizes: { Prize }): number
	local total = 0
	for _, prize in prizes do
		total += prize.weight
	end
	return total
end

-- The slice a uniform roll in [0, 1) lands on.
function SpinRules.pick(prizes: { Prize }, roll: number): number
	local remaining = math.clamp(roll, 0, 1) * SpinRules.totalWeight(prizes)
	for index, prize in prizes do
		remaining -= prize.weight
		if remaining < 0 then
			return index
		end
	end
	return #prizes
end

-- Each slice's chance as a percentage. The list sums to 100.
function SpinRules.odds(prizes: { Prize }): { number }
	local total = SpinRules.totalWeight(prizes)
	local out = table.create(#prizes)
	for index, prize in prizes do
		out[index] = if total > 0 then prize.weight / total * 100 else 0
	end
	return out
end

-- "12%" for whole numbers and anything at or above 10, "0.5%" below that.
function SpinRules.percentText(percent: number): string
	if percent >= 10 or math.abs(percent - math.round(percent)) < 0.05 then
		return `{math.round(percent)}%`
	end
	return string.format("%.1f%%", percent)
end

-- What a spin would use right now: the free one first, then a banked one, else nothing.
function SpinRules.available(state: State, now: number): "free" | "banked" | nil
	if now >= state.freeAt then
		return "free"
	elseif state.spins > 0 then
		return "banked"
	end
	return nil
end

function SpinRules.nextFreeAt(now: number, freeSpinHours: number): number
	return now + math.floor(freeSpinHours * 3600)
end

-- Where the wheel should stop so slice `index` is under the pointer. `offset` (-0.5 to 0.5)
-- moves the stop a little inside the slice so it does not always land dead centre.
function SpinRules.stopAngle(
	from: number,
	index: number,
	count: number,
	turns: number,
	offset: number?
): number
	local slice = 360 / count
	local target = -(index - 1) * slice + (offset or 0) * slice * 0.7
	return from + 360 * turns + ((target - from) % 360)
end

-- The slice under the pointer when the wheel is turned to `angle`.
function SpinRules.sliceAt(angle: number, count: number): number
	local slice = 360 / count
	return (math.round(-angle / slice) % count) + 1
end

-- Fast start, slow stop. t in [0, 1].
function SpinRules.ease(t: number): number
	return 1 - (1 - math.clamp(t, 0, 1)) ^ 4
end

-- "3h 12m", "12m 05s", "now".
function SpinRules.timeText(seconds: number): string
	local s = math.max(0, math.floor(seconds))
	if s <= 0 then
		return "now"
	elseif s >= 3600 then
		return string.format("%dh %02dm", s // 3600, (s % 3600) // 60)
	end
	return string.format("%dm %02ds", s // 60, s % 60)
end

-- Problems with a prize table, for BuildHealth. Empty means usable.
function SpinRules.validate(prizes: { Prize }, slices: number): { string }
	local problems = {}
	if #prizes ~= slices then
		table.insert(problems, `the wheel has {slices} slices but {#prizes} prizes`)
	end
	for index, prize in prizes do
		if not (prize.weight > 0) or prize.weight == math.huge then
			table.insert(problems, `prize {index} has weight {prize.weight}`)
		end
		if not (prize.coins > 0) or prize.coins ~= math.floor(prize.coins) then
			table.insert(problems, `prize {index} pays {prize.coins}`)
		end
	end
	return problems
end

return SpinRules
