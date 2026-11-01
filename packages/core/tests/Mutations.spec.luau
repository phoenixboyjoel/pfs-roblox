--!strict
local Harness = require("./_harness")
local Mutations = require("../src/shared/Mutations")
local Rarity = require("../src/shared/Rarity")

local eq, ok, near = Harness.eq, Harness.ok, Harness.near

local function fixed(v: number)
	return function()
		return v
	end
end

return Harness.suite({
	{
		name = "natural odds: Gold 10% x1.25, Diamond 5% x1.5, Rainbow 1% x10, None x1",
		fn = function()
			Mutations.reset()
			local odds = Mutations.oddsTable(1, false)
			near(odds.Gold, 0.10)
			near(odds.Diamond, 0.05)
			near(odds.Rainbow, 0.01)
			near(odds.None, 0.84)
			near(Mutations.multiplier("Gold"), 1.25)
			near(Mutations.multiplier("Diamond"), 1.5)
			near(Mutations.multiplier("Rainbow"), 10)
			near(Mutations.multiplier("None"), 1)
			near(Mutations.multiplier(nil), 1)
			near(Mutations.multiplier("Unknown"), 1)
		end,
	},
	{
		name = "rollNatural is deterministic and respects bands",
		fn = function()
			Mutations.reset()
			eq(Mutations.rollNatural(fixed(0.0)), "Gold")
			eq(Mutations.rollNatural(fixed(0.099)), "Gold")
			eq(Mutations.rollNatural(fixed(0.10)), "Diamond")
			eq(Mutations.rollNatural(fixed(0.149)), "Diamond")
			-- bands sit at 0.15 / 0.16; probe just inside to avoid float-sum edges
			eq(Mutations.rollNatural(fixed(0.151)), "Rainbow")
			eq(Mutations.rollNatural(fixed(0.159)), "Rainbow")
			eq(Mutations.rollNatural(fixed(0.161)), "None")
			eq(Mutations.rollNatural(fixed(0.999)), "None")
			local a = Mutations.rollNatural(Rarity.seededRng(5))
			local b = Mutations.rollNatural(Rarity.seededRng(5))
			eq(a, b)
		end,
	},
	{
		name = "rollNatural frequencies approximate odds",
		fn = function()
			Mutations.reset()
			local rng = Rarity.seededRng(777)
			local counts: { [string]: number } = {}
			local n = 20_000
			for _ = 1, n do
				local m = Mutations.rollNatural(rng)
				counts[m] = (counts[m] or 0) + 1
			end
			near((counts.Gold or 0) / n, 0.10, 0.01)
			near((counts.Diamond or 0) / n, 0.05, 0.01)
			near((counts.Rainbow or 0) / n, 0.01, 0.005)
			near((counts.None or 0) / n, 0.84, 0.015)
		end,
	},
	{
		name = "luck scales natural odds; None absorbs the remainder",
		fn = function()
			Mutations.reset()
			local odds = Mutations.oddsTable(2, false)
			near(odds.Gold, 0.20)
			near(odds.Diamond, 0.10)
			near(odds.Rainbow, 0.02)
			near(odds.None, 0.68)
			-- extreme luck normalizes instead of going negative
			local extreme = Mutations.oddsTable(100, false)
			ok(extreme.None >= 0)
			local sum = 0
			for _, p in extreme do
				sum += p
			end
			near(sum, 1)
		end,
	},
	{
		name = "event tiers are registered but not rollable until odds are set",
		fn = function()
			Mutations.reset()
			Mutations.registerEvent("Lava", 6)
			Mutations.registerEvent("Eclipse", 14)
			ok(Mutations.isKnown("Lava"))
			ok(Mutations.isEventOnly("Lava"))
			near(Mutations.multiplier("Lava"), 6)
			near(Mutations.multiplier("Eclipse"), 14)
			eq(Mutations.oddsTable(1).Lava, nil)
			eq(Mutations.rollNatural(fixed(0.0)), "Gold")
			-- Live odds
			Mutations.setEventOdds("Lava", 0.5)
			local odds = Mutations.oddsTable(1)
			near(odds.Lava, 0.5)
			near(odds.None, 0.34)
			-- rollNatural ignores events; roll includes them
			eq(Mutations.rollNatural(fixed(0.5)), "None")
			ok(Mutations.roll(fixed(0.2)) == "Lava", "roll with live event odds hits Lava")
			Mutations.clearEventOdds("Lava")
			eq(Mutations.oddsTable(1).Lava, nil)
			local events = Mutations.events()
			eq(#events, 2)
			eq(events[1], "Lava")
		end,
	},
	{
		name = "registerEvent validates input",
		fn = function()
			Mutations.reset()
			ok(not pcall(Mutations.registerEvent, "", 2))
			ok(not pcall(Mutations.registerEvent, "Bad", 0))
			ok(not pcall(Mutations.setEventOdds, "Nope", 0.1))
		end,
	},
	{
		name = "registerEvents from the reference ladder",
		fn = function()
			Mutations.reset()
			Mutations.registerEvents(Mutations.REFERENCE_EVENT_TIERS)
			near(Mutations.multiplier("Galaxy"), 7)
			near(Mutations.multiplier("Prismatic"), 13)
			eq(#Mutations.events(), 12)
		end,
	},
	{
		name = "stackTraits sums numbers and registered names; unknown names are 0",
		fn = function()
			Mutations.reset()
			near(Mutations.stackTraits({ 2.5, 3 }), 5.5)
			near(Mutations.stackTraits(nil), 0)
			near(Mutations.stackTraits({}), 0)
			Mutations.registerTrait("Rain", 2.5)
			Mutations.registerTrait("Fire", 5)
			near(Mutations.stackTraits({ "Rain", "Fire" }), 7.5)
			near(Mutations.stackTraits({ "Rain", "Nope", 1 }), 3.5)
			near(Mutations.traitMultiplier("Fire"), 5)
			-- Research example: Gold 1.25 + 5x trait = 6.25
			near(Mutations.totalMultiplier("Gold", { "Fire" }), 6.25)
			near(Mutations.totalMultiplier(nil, nil), 1)
		end,
	},
	{
		name = "setNatural re-tunes a natural tier",
		fn = function()
			Mutations.reset()
			Mutations.setNatural("Gold", 2, 0.2)
			near(Mutations.multiplier("Gold"), 2)
			near(Mutations.oddsTable(1, false).Gold, 0.2)
			Mutations.reset()
			near(Mutations.multiplier("Gold"), 1.25)
		end,
	},
	{
		name = "names keeps registration order with None first",
		fn = function()
			Mutations.reset()
			local names = Mutations.names()
			eq(names[1], "None")
			eq(names[2], "Gold")
			eq(names[3], "Diamond")
			eq(names[4], "Rainbow")
			eq(#names, 4)
		end,
	},
})
