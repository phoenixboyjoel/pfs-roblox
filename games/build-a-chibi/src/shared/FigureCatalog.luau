--!strict
-- FigureCatalog: item definitions for finished figures, derived from GameConfig parts through
-- FigureRules. A figure's key (`fig:<head>+<body>+<legs>`) is the only thing stored; its name,
-- income, price, rarity and tier are computed here, so retuning Roster or GameConfig changes
-- every existing figure and a client can never supply a value. Shared: the server's GameState
-- and the client HUD both resolve through it.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Rarity = require(ReplicatedStorage.PFS.Shared.Rarity)

local GameConfig = require(script.Parent.GameConfig)
local FigureRules = require(script.Parent.FigureRules)

local FigureCatalog = {}

export type Item = GameConfig.Item

export type Parts = { Head: Item, Body: Item, Legs: Item }

-- Only successful resolutions are cached (at most characters^3 entries), so a stream of junk
-- keys cannot grow the table.
local cache: { [string]: Item } = {}

-- The belt part for `character` in `slot`, or nil.
function FigureCatalog.part(character: string, slot: string): Item?
	local def = GameConfig.itemByKey[FigureRules.partKey(character, slot)]
	if def == nil or def.slot ~= slot then
		return nil
	end
	return def
end

-- True when `key` is a belt part (mounts on the mannequin instead of a plot slot).
function FigureCatalog.isPart(key: string): boolean
	local def = GameConfig.itemByKey[key]
	return def ~= nil and def.slot ~= nil
end

-- The three part definitions behind a figure key, or nil when the key is malformed or names a
-- character that is no longer in the roster.
function FigureCatalog.parts(key: string): Parts?
	local headChar, bodyChar, legsChar = FigureRules.decode(key)
	if headChar == nil or bodyChar == nil or legsChar == nil then
		return nil
	end
	local head = FigureCatalog.part(headChar, "Head")
	local body = FigureCatalog.part(bodyChar, "Body")
	local legs = FigureCatalog.part(legsChar, "Legs")
	if head == nil or body == nil or legs == nil then
		return nil
	end
	return { Head = head, Body = body, Legs = legs }
end

local function info(def: Item): FigureRules.PartInfo
	return {
		character = def.character or "",
		fragment = def.fragment or def.name,
		rarity = def.rarity,
		rarityRank = Rarity.rank(def.rarity),
		income = def.income,
		price = def.price,
	}
end

-- The derived definition of a finished figure, or nil.
function FigureCatalog.resolve(key: string): Item?
	local cached = cache[key]
	if cached ~= nil then
		return cached
	end
	local parts = FigureCatalog.parts(key)
	if parts == nil then
		return nil
	end
	local score = FigureRules.score(
		info(parts.Head),
		info(parts.Body),
		info(parts.Legs),
		GameConfig.figure.multipliers
	)
	local def: Item = {
		key = key,
		name = score.name,
		rarity = score.rarity,
		income = score.income,
		price = score.price,
		weight = 0,
		luckAffected = false,
		shape = "figure",
		rgb = parts.Body.rgb,
		tier = score.tier,
	}
	cache[key] = def
	return def
end

-- Any item this game knows: a belt part, or a finished figure.
function FigureCatalog.itemDef(key: string): Item?
	return GameConfig.itemByKey[key] or FigureCatalog.resolve(key)
end

-- Figure key for three part keys (one per slot), or nil if any is not a part of that slot.
function FigureCatalog.figureKey(headKey: string, bodyKey: string, legsKey: string): string?
	local head = GameConfig.itemByKey[headKey]
	local body = GameConfig.itemByKey[bodyKey]
	local legs = GameConfig.itemByKey[legsKey]
	if head == nil or body == nil or legs == nil then
		return nil
	end
	if head.slot ~= "Head" or body.slot ~= "Body" or legs.slot ~= "Legs" then
		return nil
	end
	if head.character == nil or body.character == nil or legs.character == nil then
		return nil
	end
	return FigureRules.encode(head.character, body.character, legs.character)
end

return FigureCatalog
