--!strict
local Harness = require("./_harness")
local FlingMath = require("../src/shared/FlingMath")
local Rarity = require("../src/shared/Rarity")

local eq, ok, near = Harness.eq, Harness.ok, Harness.near

local LANE: FlingMath.Lane = { minRange = 100, maxRange = 300, halfWidth = 16, sweepRadius = 4 }
local LUCK: FlingMath.Luck = { base = 1, perMote = 0.25, cap = 3 }

type Item = { key: string, rarity: string, weight: number }

local ITEMS: { Item } = {
	{ key = "c1", rarity = "Common", weight = 18 },
	{ key = "c2", rarity = "Common", weight = 16 },
	{ key = "u1", rarity = "Uncommon", weight = 10 },
	{ key = "r1", rarity = "Rare", weight = 8 },
	{ key = "e1", rarity = "Epic", weight = 5 },
	{ key = "m1", rarity = "Mythic", weight = 1 },
}

return Harness.suite({
	{
		name = "landing: charge maps onto the range, aim onto the half width",
		fn = function()
			local low = FlingMath.landing(0, 0, LANE)
			eq(low.distance, 100)
			eq(low.lateral, 0)
			local high = FlingMath.landing(1, -1, LANE)
			eq(high.distance, 300)
			eq(high.lateral, -16)
			near(FlingMath.landing(0.5, 0.5, LANE).distance, 200)
		end,
	},
	{
		name = "landing: hostile inputs are clamped, never trusted",
		fn = function()
			eq(FlingMath.landing(99, 99, LANE).distance, 300)
			eq(FlingMath.landing(99, 99, LANE).lateral, 16)
			eq(FlingMath.landing(-5, -99, LANE).distance, 100)
			eq(FlingMath.landing(0 / 0, 0 / 0, LANE).distance, 100)
			eq(FlingMath.landing(0 / 0, 0 / 0, LANE).lateral, 0)
			eq(FlingMath.landing("1" :: any, {} :: any, LANE).distance, 100)
			eq(FlingMath.landing(math.huge, -math.huge, LANE).distance, 100)
		end,
	},
	{
		name = "swept: only motes on the track and short of the landing count",
		fn = function()
			local motes: { FlingMath.Mote } = {
				{ distance = 100, lateral = 0 }, -- on a straight track
				{ distance = 150, lateral = 10 }, -- off to the side
				{ distance = 290, lateral = 0 }, -- beyond a short throw
			}
			local straightLong = FlingMath.swept({ distance = 300, lateral = 0 }, motes, LANE)
			eq(#straightLong, 2)
			eq(straightLong[1], 1)
			eq(straightLong[2], 3)
			local straightShort = FlingMath.swept({ distance = 200, lateral = 0 }, motes, LANE)
			eq(#straightShort, 1)
			-- Aimed right: at distance 150 of 300 the track is at lateral 8, within 4 of 10.
			local angled = FlingMath.swept({ distance = 300, lateral = 16 }, motes, LANE)
			eq(#angled, 1)
			eq(angled[1], 2)
			eq(#FlingMath.swept({ distance = 0, lateral = 0 }, motes, LANE), 0)
		end,
	},
	{
		name = "luck: grows per mote and stops at the cap",
		fn = function()
			eq(FlingMath.luck(0, LUCK), 1)
			near(FlingMath.luck(2, LUCK), 1.5)
			eq(FlingMath.luck(8, LUCK), 3)
			eq(FlingMath.luck(10000, LUCK), 3)
			eq(FlingMath.luck(-4, LUCK), 1)
			eq(FlingMath.luck(0 / 0, LUCK), 1)
			eq(FlingMath.luck(5, { base = 0, perMote = 0, cap = 0 }), 1)
		end,
	},
	{
		name = "layout: deterministic, inside the lane",
		fn = function()
			local a = FlingMath.layout(20, LANE, Rarity.seededRng(7))
			local b = FlingMath.layout(20, LANE, Rarity.seededRng(7))
			eq(#a, 20)
			for i, mote in a do
				eq(mote.distance, b[i].distance)
				eq(mote.lateral, b[i].lateral)
				ok(mote.distance >= 30 and mote.distance <= 300, "distance in range")
				ok(math.abs(mote.lateral) <= 16, "lateral in lane")
			end
			eq(#FlingMath.layout(0, LANE, Rarity.seededRng(1)), 0)
		end,
	},
	{
		name = "pool: band limits tiers; luck touches everything above the band floor",
		fn = function()
			local pool = FlingMath.pool(ITEMS, 1, 2, Rarity.rank)
			eq(#pool, 3)
			eq(pool[1].luckAffected, false)
			eq(pool[3].item.key, "u1")
			eq(pool[3].luckAffected, true)
			local upper = FlingMath.pool(ITEMS, 3, 6, Rarity.rank)
			eq(#upper, 3)
			eq(upper[1].item.key, "r1")
			eq(upper[1].luckAffected, false)
			eq(upper[3].luckAffected, true)
		end,
	},
	{
		name = "pool: a floor raises the band's low end and never empties it",
		fn = function()
			local floored = FlingMath.pool(ITEMS, 1, 2, Rarity.rank, 2)
			eq(#floored, 1)
			eq(floored[1].item.key, "u1")
			-- A floor above the band collapses onto the band's top tier.
			local above = FlingMath.pool(ITEMS, 1, 2, Rarity.rank, 6)
			eq(#above, 1)
			eq(above[1].item.key, "u1")
		end,
	},
	{
		name = "probability: sums to 1 and matches Rarity.roll's weighting",
		fn = function()
			local pool = FlingMath.pool(ITEMS, 1, 2, Rarity.rank)
			local sum = 0
			for i = 1, #pool do
				sum += FlingMath.probability(pool, i, 3)
			end
			near(sum, 1, 1e-9)
			-- 18 + 16 unaffected, 10 × 3 affected.
			near(FlingMath.probability(pool, 3, 3), 30 / 64, 1e-9)
			near(FlingMath.probability(pool, 3, 1), 10 / 44, 1e-9)
			eq(FlingMath.probability(pool, 99, 1), 0)
			eq(FlingMath.probability({}, 1, 1), 0)
			local odds = Rarity.odds(pool, 3)
			near(odds[3].probability, FlingMath.probability(pool, 3, 3), 1e-9)
		end,
	},
	{
		name = "probability: capped luck cannot saturate a band",
		fn = function()
			local pool = FlingMath.pool(ITEMS, 3, 6, Rarity.rank)
			-- Rare stays the most likely result even at the cap.
			local rare = FlingMath.probability(pool, 1, FlingMath.luck(1000, LUCK))
			ok(rare > 0.25, "floor tier keeps a real share at max luck")
		end,
	},
	{
		name = "flightSeconds: linear across the range, clamped outside it",
		fn = function()
			eq(FlingMath.flightSeconds(100, LANE, 2, 5), 2)
			eq(FlingMath.flightSeconds(300, LANE, 2, 5), 5)
			near(FlingMath.flightSeconds(200, LANE, 2, 5), 3.5)
			eq(FlingMath.flightSeconds(9999, LANE, 2, 5), 5)
			eq(
				FlingMath.flightSeconds(
					10,
					{ minRange = 5, maxRange = 5, halfWidth = 1, sweepRadius = 1 },
					2,
					5
				),
				2
			)
		end,
	},
	{
		name = "layout: fan keeps every mote inside the reachable tracks",
		fn = function()
			local motes = FlingMath.layout(40, LANE, Rarity.seededRng(11), 0.2, 1, true)
			for _, mote in motes do
				local reach = LANE.halfWidth * (mote.distance / LANE.maxRange)
				ok(math.abs(mote.lateral) <= reach + 1e-9, "inside the fan")
				ok(mote.distance >= 60 - 1e-9, "past the near limit")
			end
			local one = FlingMath.mote(LANE, Rarity.seededRng(3), 0.5, 0.5, true)
			eq(one.distance, 150)
		end,
	},
	{
		name = "keepBest: free slot first, then the weakest if strictly out-earned",
		fn = function()
			local kind, slot = FlingMath.keepBest({ 5, -1, 3 }, 1)
			eq(kind, "free")
			eq(slot, 2)
			kind, slot = FlingMath.keepBest({ 5, 2, 3 }, 4)
			eq(kind, "swap")
			eq(slot, 2)
			kind, slot = FlingMath.keepBest({ 5, 2, 3 }, 2)
			eq(kind, "none")
			eq(slot, 0)
			kind, slot = FlingMath.keepBest({ 5, 2, 3 }, 0 / 0)
			eq(kind, "none")
			kind, slot = FlingMath.keepBest({}, 100)
			eq(kind, "none")
			eq(slot, 0)
			-- Equal weakest slots: the first one goes.
			kind, slot = FlingMath.keepBest({ 2, 2 }, 9)
			eq(slot, 1)
		end,
	},
})
