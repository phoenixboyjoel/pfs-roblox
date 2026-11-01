--!strict
-- Format: pure display formatters for HUD, shop and chat. No Roblox dependency.
-- Income values can exceed 2^53, so everything here works on plain doubles and never
-- converts through integer math.

local Format = {}

-- Suffix at index i covers 1000^i. ARCHITECTURE §5 lists K…Dc; the rest only matter if a
-- balance ever climbs past Economy.CAP (1e30 = "No"), which the cap prevents.
local SUFFIXES = {
	"K",
	"M",
	"B",
	"T",
	"Qa",
	"Qi",
	"Sx",
	"Sp",
	"Oc",
	"No",
	"Dc",
	"Ud",
	"Dd",
	"Td",
	"Qad",
	"Qid",
	"Sxd",
	"Spd",
	"Ocd",
	"Nod",
	"Vg",
}

local function isFinite(n: number): boolean
	return n == n and n ~= math.huge and n ~= -math.huge
end

local function trimZeros(s: string): string
	if string.find(s, ".", 1, true) then
		s = string.gsub(s, "0+$", "")
		s = string.gsub(s, "%.$", "")
	end
	return s
end

-- 1234 -> "1.2K", 1500000 -> "1.5M", 999 -> "999". `decimals` defaults to 1 and trailing zeros
-- are trimmed, so 2000 -> "2K". Values that round up to the next suffix roll over cleanly
-- (999950 -> "1M", never "1000K").
function Format.abbrev(n: number, decimals: number?): string
	if not isFinite(n) then
		return if n ~= n then "0" elseif n > 0 then "inf" else "-inf"
	end
	local places = if decimals ~= nil then math.max(0, math.floor(decimals)) else 1
	local sign = if n < 0 then "-" else ""
	local value = math.abs(n)

	if value < 1000 then
		return sign .. tostring(math.floor(value))
	end

	local index = math.floor(math.log(value, 1000))
	index = math.clamp(index, 1, #SUFFIXES)
	local scaled = value / 1000 ^ index
	local scale = 10 ^ places
	-- Floor, not round: never display more than the player actually has.
	local shown = math.floor(scaled * scale + 1e-9) / scale
	if shown >= 1000 and index < #SUFFIXES then
		index += 1
		shown = math.floor(value / 1000 ^ index * scale + 1e-9) / scale
	end
	if index == #SUFFIXES and shown >= 1000 then
		return sign .. string.format("%.2e", value)
	end
	return sign .. trimZeros(string.format(`%.{places}f`, shown)) .. SUFFIXES[index]
end

-- 75 -> "01:15", 3725 -> "1:02:05". Negative and non-finite inputs clamp to "00:00".
function Format.clock(seconds: number): string
	if not isFinite(seconds) or seconds < 0 then
		seconds = 0
	end
	local total = math.floor(seconds)
	local hours = total // 3600
	local minutes = (total % 3600) // 60
	local secs = total % 60
	if hours > 0 then
		return string.format("%d:%02d:%02d", hours, minutes, secs)
	end
	return string.format("%02d:%02d", minutes, secs)
end

-- Human duration for offline-earnings and boost labels: 59 -> "59s", 3725 -> "1h 2m",
-- 90000 -> "1d 1h". Zero and negatives -> "0s".
function Format.duration(seconds: number): string
	if not isFinite(seconds) or seconds <= 0 then
		return "0s"
	end
	local total = math.floor(seconds)
	if total < 60 then
		return `{total}s`
	elseif total < 3600 then
		return `{total // 60}m {total % 60}s`
	elseif total < 86400 then
		return `{total // 3600}h {(total % 3600) // 60}m`
	end
	return `{total // 86400}d {(total % 86400) // 3600}h`
end

-- Fraction in, percent string out: 0.125 -> "13%" / "12.5%" with decimals=1, 1 -> "100%".
-- Rounds half up (C's %f rounds half to even, which reads as a bug on a HUD).
function Format.percent(fraction: number, decimals: number?): string
	if not isFinite(fraction) then
		return "0%"
	end
	local places = if decimals ~= nil then math.max(0, math.floor(decimals)) else 0
	local scale = 10 ^ places
	local rounded = math.floor(fraction * 100 * scale + 0.5) / scale
	return trimZeros(string.format(`%.{places}f`, rounded)) .. "%"
end

-- 1234567 -> "1,234,567". Keeps up to 2 decimals when present (1234.5 -> "1,234.5"). Exact for
-- integers past 2^53 because it formats via %.0f, never via integer conversion.
function Format.commas(n: number): string
	if not isFinite(n) then
		return if n ~= n then "0" elseif n > 0 then "inf" else "-inf"
	end
	local sign = if n < 0 then "-" else ""
	local value = math.abs(n)
	local whole = math.floor(value)
	local fraction = value - whole
	local digits = string.format("%.0f", whole)
	local reversed = string.gsub(string.reverse(digits), "(%d%d%d)", "%1,")
	local out = string.reverse(reversed)
	if string.sub(out, 1, 1) == "," then
		out = string.sub(out, 2)
	end
	if fraction >= 0.005 and whole < 1e15 then
		local decimals = trimZeros(string.format("%.2f", fraction))
		out ..= string.sub(decimals, 2) -- drop the leading "0"
	end
	return sign .. out
end

-- plural(1, "coin") -> "1 coin"; plural(2, "coin") -> "2 coins"; plural(3, "box", "boxes").
-- The count is rendered with commas.
function Format.plural(count: number, singular: string, pluralForm: string?): string
	local word = if count == 1 then singular else (pluralForm or singular .. "s")
	return `{Format.commas(count)} {word}`
end

-- "x2", "x1.5" multiplier badges. Trims trailing zeros.
function Format.multiplier(mult: number): string
	if not isFinite(mult) then
		return "x1"
	end
	return "x" .. trimZeros(string.format("%.2f", mult))
end

return Format
