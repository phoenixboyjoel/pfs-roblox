--!strict
local Harness = require("./_harness")
local Rarity = require("../src/shared/Rarity")

local eq, ok, near = Harness.eq, Harness.ok, Harness.near

type Entry = { name: string, weight: number, luckAffected: boolean? }

local function countRolls(
	entries: { Entry },
	n: number,
	luck: number?,
	seed: number
): { [string]: number }
	local rng = Rarity.seededRng(seed)
	local counts: { [string]: number } = {}
	for _ = 1, n do
		local e = Rarity.roll(entries, luck, rng)
		counts[e.name] = (counts[e.name] or 0) + 1
	end
	return counts
end

return Harness.suite({
	{
		name = "default tiers: 7 entries, correct weights, luck only on Rare+",
		fn = function()
			eq(#Rarity.tiers, 7)
			local names = { "Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic", "Secret" }
			local weights = { 55, 25, 12, 5, 2, 0.8, 0.2 }
			for i, tier in Rarity.tiers do
				eq(tier.name, names[i])
				near(tier.weight, weights[i])
				eq(tier.luckAffected, i >= 3, tier.name .. " luckAffected")
				eq(tier.rank, i)
				eq(#tier.rgb, 3)
			end
			near(Rarity.totalWeight(Rarity.tiers), 100)
		end,
	},
	{
		name = "roll is deterministic with a seeded rng function",
		fn = function()
			local a = Rarity.roll(Rarity.tiers, 1, Rarity.seededRng(42))
			local b = Rarity.roll(Rarity.tiers, 1, Rarity.seededRng(42))
			eq(a.name, b.name)
			local seq1, seq2 = {}, {}
			local r1, r2 = Rarity.seededRng(7), Rarity.seededRng(7)
			for _ = 1, 20 do
				table.insert(seq1, Rarity.roll(Rarity.tiers, 1, r1).name)
				table.insert(seq2, Rarity.roll(Rarity.tiers, 1, r2).name)
			end
			eq(table.concat(seq1, ","), table.concat(seq2, ","))
		end,
	},
	{
		name = "roll maps rng values to the cumulative weight bands",
		fn = function()
			local entries: { Entry } = {
				{ name = "A", weight = 50 },
				{ name = "B", weight = 30 },
				{ name = "C", weight = 20 },
			}
			local function fixed(v: number)
				return function()
					return v
				end
			end
			eq(Rarity.roll(entries, 1, fixed(0)).name, "A")
			eq(Rarity.roll(entries, 1, fixed(0.499)).name, "A")
			eq(Rarity.roll(entries, 1, fixed(0.5)).name, "B")
			eq(Rarity.roll(entries, 1, fixed(0.799)).name, "B")
			eq(Rarity.roll(entries, 1, fixed(0.8)).name, "C")
			eq(Rarity.roll(entries, 1, fixed(0.999999)).name, "C")
		end,
	},
	{
		name = "roll frequencies approximate the weights",
		fn = function()
			local counts = countRolls(Rarity.tiers :: any, 20_000, 1, 1234)
			near(counts.Common / 20_000, 0.55, 0.02)
			near(counts.Uncommon / 20_000, 0.25, 0.02)
			near(counts.Rare / 20_000, 0.12, 0.015)
		end,
	},
	{
		name = "luck multiplies luckAffected weights and normalizes",
		fn = function()
			local odds1 = Rarity.oddsTable(Rarity.tiers, 1)
			local odds2 = Rarity.oddsTable(Rarity.tiers, 2)
			-- With 2x luck, luck-affected mass is 20 -> 40, total 80 -> 120
			near(odds1.Rare, 12 / 100)
			near(odds2.Rare, 24 / 120)
			near(odds2.Secret, 0.4 / 120)
			near(odds2.Common, 55 / 120)
			-- Relative odds of a rare vs common double
			near((odds2.Rare / odds2.Common) / (odds1.Rare / odds1.Common), 2)
			-- Probabilities sum to 1
			local sum = 0
			for _, p in odds2 do
				sum += p
			end
			near(sum, 1)
		end,
	},
	{
		name = "luck below 1 or nil is treated as 1",
		fn = function()
			local base = Rarity.oddsTable(Rarity.tiers, 1)
			local low = Rarity.oddsTable(Rarity.tiers, 0.1)
			local none = Rarity.oddsTable(Rarity.tiers, nil)
			near(low.Rare, base.Rare)
			near(none.Rare, base.Rare)
		end,
	},
	{
		name = "luck does not touch entries without luckAffected",
		fn = function()
			local entries: { Entry } = {
				{ name = "A", weight = 10 },
				{ name = "B", weight = 10, luckAffected = false },
			}
			local odds = Rarity.oddsTable(entries, 5)
			near(odds.A, 0.5)
			near(odds.B, 0.5)
		end,
	},
	{
		name = "rollMany returns count entries",
		fn = function()
			local list = Rarity.rollMany(Rarity.tiers, 25, 1, Rarity.seededRng(3))
			eq(#list, 25)
			eq(#Rarity.rollMany(Rarity.tiers, 0), 0)
		end,
	},
	{
		name = "odds returns an ordered list",
		fn = function()
			local list = Rarity.odds(Rarity.tiers, 1)
			eq(#list, 7)
			eq(list[1].name, "Common")
			near(list[1].probability, 0.55)
			eq(list[7].name, "Secret")
		end,
	},
	{
		name = "roll with all-zero weights falls back to uniform instead of erroring",
		fn = function()
			local entries: { Entry } = { { name = "A", weight = 0 }, { name = "B", weight = 0 } }
			local e = Rarity.roll(entries, 1, Rarity.seededRng(9))
			ok(e.name == "A" or e.name == "B")
		end,
	},
	{
		name = "roll on an empty table errors",
		fn = function()
			local success = pcall(function()
				Rarity.roll({} :: { Entry }, 1)
			end)
			ok(not success)
		end,
	},
	{
		name = "rank / isAtLeast / byName / filterMin",
		fn = function()
			eq(Rarity.rank("Common"), 1)
			eq(Rarity.rank("Secret"), 7)
			eq(Rarity.rank("Nope"), 0)
			ok(Rarity.isAtLeast("Mythic", "Epic"))
			ok(not Rarity.isAtLeast("Rare", "Epic"))
			ok(Rarity.byName("Epic") ~= nil)
			local items = {
				{ name = "a", rarity = "Common", weight = 1 },
				{ name = "b", rarity = "Mythic", weight = 1 },
				{ name = "c", rarity = "Secret", weight = 1 },
			}
			local filtered = Rarity.filterMin(items, "Mythic")
			eq(#filtered, 2)
			eq(filtered[1].name, "b")
		end,
	},
	{
		name = "oneIn formatting",
		fn = function()
			eq(Rarity.oneIn(0.002), "1 in 500")
			eq(Rarity.oneIn(0.5), "1 in 2.0")
			eq(Rarity.oneIn(0), "0")
		end,
	},
	{
		name = "seededRng yields values in [0, 1)",
		fn = function()
			local rng = Rarity.seededRng(99)
			for _ = 1, 1000 do
				local v = rng()
				ok(v >= 0 and v < 1)
			end
		end,
	},
})
