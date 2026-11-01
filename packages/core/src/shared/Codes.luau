--!strict
-- Codes (shared half): promo-code string normalization and format validation. The server half
-- (server/CodesService) does the actual redemption. Pure so the client can pre-validate input
-- and Lune can test it.
--
-- Canonical form: uppercase A-Z and 0-9 only, 3..24 chars, with whitespace, dashes and
-- underscores stripped (so "sum-mer 2026" and "SUMMER2026" are the same code).

local Codes = {}

Codes.MIN_LENGTH = 3
Codes.MAX_LENGTH = 24
-- Raw input longer than this is rejected before normalization so a hostile client cannot make
-- the server gsub a megabyte.
Codes.MAX_RAW_LENGTH = 64

-- Uppercases and strips separators. Returns "" for non-strings or oversized input.
function Codes.normalize(raw: any): string
	if typeof(raw) ~= "string" then
		return ""
	end
	local s = raw :: string
	if #s > Codes.MAX_RAW_LENGTH then
		return ""
	end
	s = string.upper(s)
	s = string.gsub(s, "[%s%-_]+", "")
	return s
end

-- True when `code` is already canonical (as produced by normalize) and within length bounds.
function Codes.isValidFormat(code: any): boolean
	if typeof(code) ~= "string" then
		return false
	end
	local s = code :: string
	if #s < Codes.MIN_LENGTH or #s > Codes.MAX_LENGTH then
		return false
	end
	return string.find(s, "^[A-Z0-9]+$") ~= nil
end

-- normalize + isValidFormat in one step. Returns the canonical code or nil.
function Codes.canonical(raw: any): string?
	local s = Codes.normalize(raw)
	if Codes.isValidFormat(s) then
		return s
	end
	return nil
end

return Codes
