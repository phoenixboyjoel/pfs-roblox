--!strict
local Harness = require("../../../packages/core/tests/_harness")
local FigureRules = require("../src/shared/FigureRules")
local Roster = require("../src/shared/Roster")
local NameDenylist = require("../src/server/services/NameDenylist")

local eq, ok, near = Harness.eq, Harness.ok, Harness.near

local RANK: { [string]: number } = {
	Common = 1,
	Uncommon = 2,
	Rare = 3,
	Epic = 4,
	Legendary = 5,
	Mythic = 6,
	Secret = 7,
}

local function info(character: Roster.Character, slot: string): FigureRules.PartInfo
	local fragment = if slot == "Head"
		then character.first
		elseif slot == "Body" then character.title
		else character.gait
	return {
		character = character.key,
		fragment = fragment,
		rarity = character.rarity,
		rarityRank = RANK[character.rarity],
		income = character.income,
		price = character.price,
	}
end

local function byKey(key: string): Roster.Character
	for _, character in Roster.characters do
		if character.key == key then
			return character
		end
	end
	error(`no character {key}`)
end

return Harness.suite({
	{
		name = "encode and decode round-trip",
		fn = function()
			local key = FigureRules.encode("mochi", "ember", "pixel")
			eq(key, "fig:mochi+ember+pixel")
			ok(FigureRules.isFigureKey(key))
			local head, body, legs = FigureRules.decode(key)
			eq(head, "mochi")
			eq(body, "ember")
			eq(legs, "pixel")
		end,
	},
	{
		name = "decode rejects anything that is not exactly three character keys",
		fn = function()
			for _, bad in
				{
					"mochi_head",
					"fig:",
					"fig:mochi",
					"fig:mochi+ember",
					"fig:mochi+ember+pixel+echo",
					"fig:Mochi+ember+pixel",
					"fig:mochi++pixel",
					"fig:mochi+em ber+pixel",
					"fig:mochi+ember+pixel;drop",
				}
			do
				local head = FigureRules.decode(bad)
				eq(head, nil, bad)
			end
			ok(not FigureRules.isFigureKey("mochi_head"))
		end,
	},
	{
		name = "partKey lowercases the slot",
		fn = function()
			eq(FigureRules.partKey("mochi", "Head"), "mochi_head")
			eq(FigureRules.partKey("echo", "Legs"), "echo_legs")
		end,
	},
	{
		name = "tier: Perfect, Duo in every pairing, Mashup",
		fn = function()
			eq(FigureRules.tier("a", "a", "a"), "Perfect")
			eq(FigureRules.tier("a", "a", "b"), "Duo")
			eq(FigureRules.tier("a", "b", "a"), "Duo")
			eq(FigureRules.tier("b", "a", "a"), "Duo")
			eq(FigureRules.tier("a", "b", "c"), "Mashup")
		end,
	},
	{
		name = "score: Perfect sums the parts and applies the multiplier",
		fn = function()
			local mochi = byKey("mochi")
			local score = FigureRules.score(
				info(mochi, "Head"),
				info(mochi, "Body"),
				info(mochi, "Legs"),
				Roster.multipliers
			)
			eq(score.tier, "Perfect")
			eq(score.name, "Floury Baker Mochi")
			near(score.income, mochi.income * 3 * Roster.multipliers.Perfect)
			eq(score.price, mochi.price * 3)
			eq(score.rarity, "Common")
		end,
	},
	{
		name = "score: Mashup takes the highest part rarity and no bonus",
		fn = function()
			local mochi, miso, echo = byKey("mochi"), byKey("miso"), byKey("echo")
			local score = FigureRules.score(
				info(echo, "Head"),
				info(miso, "Body"),
				info(mochi, "Legs"),
				Roster.multipliers
			)
			eq(score.tier, "Mashup")
			eq(score.name, "Floury Chef Echo")
			near(score.income, echo.income + miso.income + mochi.income)
			eq(score.price, echo.price + miso.price + mochi.price)
			eq(score.rarity, "Mythic")
		end,
	},
	{
		name = "score: Duo pays more than the same parts would as a Mashup",
		fn = function()
			local mochi, kite = byKey("mochi"), byKey("kite")
			local duo = FigureRules.score(
				info(mochi, "Head"),
				info(mochi, "Body"),
				info(kite, "Legs"),
				Roster.multipliers
			)
			eq(duo.tier, "Duo")
			near(duo.income, (mochi.income * 2 + kite.income) * Roster.multipliers.Duo)
			ok(Roster.multipliers.Perfect > Roster.multipliers.Duo, "Perfect beats Duo")
			ok(Roster.multipliers.Duo > Roster.multipliers.Mashup, "Duo beats Mashup")
		end,
	},
	{
		name = "figureMutation follows the most valuable part, strongest among ties",
		fn = function()
			local mult: { [string]: number } =
				{ None = 1, Gold = 1.25, Diamond = 1.5, Rainbow = 10 }
			local function of(name: string): number
				return mult[name] or 1
			end
			local function parts(list: { { any } }): { { price: number, mutation: string } }
				local out = {}
				for _, entry in list do
					table.insert(out, { price = entry[1], mutation = entry[2] })
				end
				return out
			end
			-- A cheap Rainbow part does not make an expensive figure Rainbow.
			eq(
				FigureRules.figureMutation(
					parts({ { 1200000, "None" }, { 1200000, "None" }, { 25, "Rainbow" } }),
					of
				),
				"None"
			)
			-- The expensive part's mutation carries.
			eq(
				FigureRules.figureMutation(
					parts({ { 25, "Rainbow" }, { 1200000, "Gold" }, { 60, "Diamond" } }),
					of
				),
				"Gold"
			)
			-- A Perfect ties on price, so its strongest mutation wins.
			eq(
				FigureRules.figureMutation(
					parts({ { 25, "None" }, { 25, "Gold" }, { 25, "Rainbow" } }),
					of
				),
				"Rainbow"
			)
			eq(
				FigureRules.figureMutation(
					parts({ { 25, "None" }, { 25, "None" }, { 25, "None" } }),
					of
				),
				"None"
			)
			eq(FigureRules.figureMutation({}, of), "None")
		end,
	},
	{
		name = "workbench: missing slots, count, completion",
		fn = function()
			local bench: { [string]: any } = {}
			eq(#FigureRules.missingSlots(bench), 3)
			ok(not FigureRules.isComplete(bench))
			bench.Body = true
			eq(FigureRules.mountedCount(bench), 1)
			eq(FigureRules.missingSlots(bench)[1], "Head")
			bench.Head = true
			bench.Legs = true
			ok(FigureRules.isComplete(bench))
			eq(FigureRules.mountedCount(bench), 3)
		end,
	},
	{
		name = "deniedWord matches whole words and plain plurals, any case",
		fn = function()
			eq(FigureRules.deniedWord("Spicy Chef Echo", NameDenylist), "spicy")
			eq(FigureRules.deniedWord("LOVE", NameDenylist), "love")
			eq(FigureRules.deniedWord("Stompy Kisses Echo", NameDenylist), "kiss")
			eq(FigureRules.deniedWord("Two Dates", NameDenylist), "date")
			eq(FigureRules.deniedWord("Clover Glove Shot", NameDenylist), nil)
			eq(FigureRules.deniedWord("Update Hotel", NameDenylist), nil)
			eq(FigureRules.deniedWord("Dancing Singer Echo", NameDenylist), nil)
		end,
	},
	{
		name = "roster: 12 characters, valid, 4 themes with 3 each",
		fn = function()
			eq(#Roster.characters, 12)
			local issues = FigureRules.validateRoster(Roster.characters, NameDenylist)
			eq(#issues, 0, table.concat(issues, "; "))
			local perTheme: { [string]: number } = {}
			for _, character in Roster.characters do
				ok(Roster.themes[character.theme] ~= nil, `{character.key} theme`)
				ok(RANK[character.rarity] ~= nil, `{character.key} rarity`)
				ok(character.income > 0 and character.price > 0 and character.weight > 0)
				eq(#character.rgb, 3)
				perTheme[character.theme] = (perTheme[character.theme] or 0) + 1
			end
			local themes = 0
			for _, count in perTheme do
				themes += 1
				eq(count, 3)
			end
			eq(themes, 4)
		end,
	},
	{
		name = "validateRoster reports duplicates, bad keys, shared fragments and denied words",
		fn = function()
			local bad = {
				{
					key = "ok",
					first = "A",
					title = "B",
					gait = "C",
					theme = "t",
					rarity = "Common",
				},
				{
					key = "ok",
					first = "D",
					title = "E",
					gait = "F",
					theme = "t",
					rarity = "Common",
				},
				{
					key = "Bad Key",
					first = "G",
					title = "H",
					gait = "I",
					theme = "t",
					rarity = "Common",
				},
				{
					key = "same",
					first = "A",
					title = "J",
					gait = "K",
					theme = "t",
					rarity = "Common",
				},
				{
					key = "rude",
					first = "L",
					title = "Kiss",
					gait = "M",
					theme = "t",
					rarity = "Common",
				},
				{
					key = "blank",
					first = "",
					title = "N",
					gait = "O",
					theme = "",
					rarity = "Common",
				},
			}
			local issues = FigureRules.validateRoster(bad, NameDenylist)
			local text = table.concat(issues, "\n")
			ok(string.find(text, "duplicate key", 1, true), "duplicate")
			ok(string.find(text, "lower_snake_case", 1, true), "key shape")
			ok(string.find(text, "already used by", 1, true), "shared fragment")
			ok(string.find(text, 'contains "kiss"', 1, true), "denied word")
			ok(string.find(text, "first is empty", 1, true), "empty fragment")
			ok(string.find(text, "theme is empty", 1, true), "empty theme")
		end,
	},
	{
		name = "all 1,728 figure names are unique and clear the denylist",
		fn = function()
			local seen: { [string]: string } = {}
			local count = 0
			for _, head in Roster.characters do
				for _, body in Roster.characters do
					for _, legs in Roster.characters do
						local key = FigureRules.encode(head.key, body.key, legs.key)
						local name = FigureRules.name(head.first, body.title, legs.gait)
						local denied = FigureRules.deniedWord(name, NameDenylist)
						eq(denied, nil, `{key} "{name}"`)
						eq(seen[name], nil, `"{name}" from {key} duplicates`)
						seen[name] = key
						local h, b, l = FigureRules.decode(key)
						ok(h == head.key and b == body.key and l == legs.key, key)
						count += 1
					end
				end
			end
			eq(count, 1728)
		end,
	},
})
