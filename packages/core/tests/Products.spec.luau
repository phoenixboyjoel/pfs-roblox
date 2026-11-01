--!strict
local Harness = require("./_harness")
local Products = require("../src/shared/Products")

local eq, ok, near = Harness.eq, Harness.ok, Harness.near

local function sample(): Products.Catalog
	return Products.define({
		passes = {
			{
				key = "doubleCash",
				id = 1001,
				name = "2x Cash",
				priceHint = 299,
				kind = "pass",
				grant = { cashMult = 2 },
			},
			{
				key = "vip",
				id = 0,
				name = "VIP",
				priceHint = 399,
				kind = "pass",
				grant = {
					cashMult = 1.25,
					luckMult = 1.1,
					vip = true,
					lockBonusSeconds = 10,
					chatTag = "VIP",
				},
			},
		},
		products = {
			{
				key = "cashSmall",
				id = 2001,
				name = "Small Cash Pack",
				priceHint = 49,
				kind = "product",
				effect = { cash = 36_000 },
			},
			{
				key = "luckyBlockMythic",
				id = 0,
				name = "Mythic Lucky Block",
				priceHint = 49,
				kind = "product",
				effect = { luckyBlock = { minRarity = "Mythic" } },
			},
			{
				key = "adCash",
				id = 2003,
				name = "Ad Reward",
				priceHint = 0,
				kind = "product",
				effect = { cash = 500 },
				adReward = true,
			},
		},
	})
end

local function expectError(definition: any, needle: string)
	local success, err = pcall(Products.define, definition)
	ok(not success, "expected define to fail for " .. needle)
	ok(
		string.find(tostring(err), needle, 1, true) ~= nil,
		`error should mention "{needle}", got: {tostring(err)}`
	)
end

return Harness.suite({
	{
		name = "define builds indexes",
		fn = function()
			local catalog = sample()
			eq(#catalog.passes, 2)
			eq(#catalog.products, 3)
			ok(Products.byKey(catalog, "doubleCash") ~= nil)
			ok(Products.pass(catalog, "doubleCash") ~= nil)
			eq(Products.pass(catalog, "cashSmall"), nil, "pass() rejects products")
			ok(Products.product(catalog, "cashSmall") ~= nil)
			eq(Products.product(catalog, "vip"), nil, "product() rejects passes")
			eq(Products.byKey(catalog, "nope"), nil)
			ok(Products.passById(catalog, 1001) ~= nil)
			ok(Products.productById(catalog, 2001) ~= nil)
			eq(Products.passById(catalog, 0), nil, "id 0 is never indexed")
			eq(Products.productById(catalog, 0), nil)
		end,
	},
	{
		name = "kind defaults from the list and luckyBlock implies paidRandom",
		fn = function()
			local catalog = Products.define({
				passes = { { key = "p", id = 1, name = "P", priceHint = 1 } :: any },
				products = {
					{
						key = "lb",
						id = 2,
						name = "LB",
						priceHint = 1,
						effect = { luckyBlock = { minRarity = "Epic" } },
					} :: any,
				},
			})
			eq(catalog.passes[1].kind, "pass")
			eq(catalog.products[1].kind, "product")
			eq(catalog.products[1].paidRandom, true)
		end,
	},
	{
		name = "unresolved lists id = 0 entries",
		fn = function()
			local catalog = sample()
			local keys = Products.unresolved(catalog)
			eq(#keys, 2)
			eq(keys[1], "vip")
			eq(keys[2], "luckyBlockMythic")
			local clean = Products.define({
				passes = {
					{ key = "a", id = 5, name = "A", priceHint = 1, kind = "pass", grant = {} },
				},
			})
			eq(#Products.unresolved(clean), 0)
		end,
	},
	{
		name = "adRewardProducts",
		fn = function()
			local list = Products.adRewardProducts(sample())
			eq(#list, 1)
			eq(list[1].key, "adCash")
		end,
	},
	{
		name = "combineGrants multiplies mults, adds seconds, ORs vip",
		fn = function()
			local catalog = sample()
			local g = Products.combineGrants(catalog, { "doubleCash", "vip", "missing" })
			near(g.cashMult :: number, 2.5)
			near(g.luckMult :: number, 1.1)
			near(g.lockBonusSeconds :: number, 10)
			eq(g.vip, true)
			eq(g.chatTag, "VIP")
			local none = Products.combineGrants(catalog, {})
			near(none.cashMult :: number, 1)
			eq(none.vip, false)
		end,
	},
	{
		name = "toClient strips functions",
		fn = function()
			local catalog = Products.define({
				products = {
					{
						key = "x",
						id = 1,
						name = "X",
						priceHint = 1,
						kind = "product",
						effect = { cash = 1 },
						onPurchase = function()
							return true
						end,
					},
				},
			})
			local view = Products.toClient(catalog)
			eq(#view.products, 1)
			eq((view.products[1] :: any).onPurchase, nil)
			eq(view.products[1].key, "x")
			eq(view.products[1].paidRandom, false)
		end,
	},
	{
		name = "validation: bad keys, ids, names, prices",
		fn = function()
			expectError(
				{ passes = { { key = "", id = 1, name = "A", priceHint = 1 } } },
				"passes[1].key"
			)
			expectError(
				{ passes = { { key = "has space", id = 1, name = "A", priceHint = 1 } } },
				"passes[1].key"
			)
			expectError(
				{ passes = { { key = "a", id = -1, name = "A", priceHint = 1 } } },
				"passes[1].id"
			)
			expectError(
				{ passes = { { key = "a", id = 1.5, name = "A", priceHint = 1 } } },
				"passes[1].id"
			)
			expectError(
				{ passes = { { key = "a", id = 1, name = "", priceHint = 1 } } },
				"passes[1].name"
			)
			expectError(
				{ passes = { { key = "a", id = 1, name = "A", priceHint = -1 } } },
				"passes[1].priceHint"
			)
			expectError(
				{ passes = { { key = "a", id = 1, name = "A", priceHint = 1, kind = "product" } } },
				"passes[1].kind"
			)
			expectError(
				{ products = { { key = "a", id = 1, name = "A", priceHint = 1, kind = "pass" } } },
				"products[1].kind"
			)
		end,
	},
	{
		name = "validation: duplicates",
		fn = function()
			expectError({
				passes = {
					{ key = "a", id = 1, name = "A", priceHint = 1 },
					{ key = "a", id = 2, name = "B", priceHint = 1 },
				},
			}, "duplicate key")
			expectError({
				passes = {
					{ key = "a", id = 7, name = "A", priceHint = 1 },
					{ key = "b", id = 7, name = "B", priceHint = 1 },
				},
			}, "duplicate pass id")
			expectError({
				passes = { { key = "a", id = 1, name = "A", priceHint = 1 } },
				products = {
					{ key = "a", id = 2, name = "B", priceHint = 1, effect = { cash = 1 } },
				},
			}, "duplicate key")
			-- Two id = 0 placeholders are fine
			local catalog = Products.define({
				passes = {
					{ key = "a", id = 0, name = "A", priceHint = 1 },
					{ key = "b", id = 0, name = "B", priceHint = 1 },
				},
			})
			eq(#catalog.passes, 2)
		end,
	},
	{
		name = "validation: grants and effects",
		fn = function()
			expectError({
				passes = {
					{ key = "a", id = 1, name = "A", priceHint = 1, grant = { cashMult = "2" } },
				},
			}, "grant.cashMult")
			expectError({
				passes = {
					{ key = "a", id = 1, name = "A", priceHint = 1, grant = { vip = 1 } },
				},
			}, "grant.vip")
			expectError({
				passes = {
					{
						key = "a",
						id = 1,
						name = "A",
						priceHint = 1,
						grant = { chatTag = "WAYTOOLONGTAGXX" },
					},
				},
			}, "grant.chatTag")
			expectError(
				{ products = { { key = "a", id = 1, name = "A", priceHint = 1, effect = {} } } },
				"products[1].effect"
			)
			expectError({
				products = {
					{ key = "a", id = 1, name = "A", priceHint = 1, effect = { cash = -5 } },
				},
			}, "effect.cash")
			expectError({
				products = {
					{
						key = "a",
						id = 1,
						name = "A",
						priceHint = 1,
						effect = { luckBoost = { mult = 2 } },
					},
				},
			}, "effect.luckBoost.seconds")
			expectError({
				products = {
					{
						key = "a",
						id = 1,
						name = "A",
						priceHint = 1,
						effect = { luckyBlock = {} },
					},
				},
			}, "effect.luckyBlock")
			expectError({
				products = {
					{
						key = "a",
						id = 1,
						name = "A",
						priceHint = 1,
						effect = { event = { name = "X" } },
					},
				},
			}, "effect.event.seconds")
			expectError({
				products = {
					{
						key = "a",
						id = 1,
						name = "A",
						priceHint = 1,
						effect = { cash = 1 },
						onPurchase = 5,
					},
				},
			}, "onPurchase")
			-- onPurchase alone is a valid effect
			local catalog = Products.define({
				products = {
					{
						key = "custom",
						id = 1,
						name = "Custom",
						priceHint = 1,
						onPurchase = function()
							return true
						end,
					} :: any,
				},
			})
			eq(#catalog.products, 1)
		end,
	},
	{
		name = "define rejects non-table input",
		fn = function()
			ok(not pcall(Products.define, "nope" :: any))
		end,
	},
})
