--!strict
-- ShopService: wires the GameConfig product catalog into core Monetization. Pass grants
-- (cashMult / lockBonus) are read live by IncomeService and LockService from Products.combineGrants
-- so nothing needs to happen on grant except the Speed Coil and a re-render. Dev product effects
-- (cash packs, lucky roll, rebirth skip, ad reward) are installed at Init as `applyGrant` (runs
-- inside the receipt's DataService.update, atomic with the receipt record) + `afterGrant`
-- (render/toast after the commit). `Shop_Prompt` -> Monetization.prompt.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Products = require(Shared.Products)
local Economy = require(Shared.Economy)
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Format = require(Shared.Format)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local GameState = require(script.Parent.GameState)
local IncomeService = require(script.Parent.IncomeService)
local SpawnService = require(script.Parent.SpawnService)
local RebirthService = require(script.Parent.RebirthService)
local Mark = require(script.Parent.Mark)

local ShopService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
	Monetization: typeof(require(ServerScriptService.PFS.Server.Monetization)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
	RewardedVideo: typeof(require(ServerScriptService.PFS.Server.RewardedVideo)),
}

local TAG = "Shop"
local AD_PLACEMENT = "shop_free_cash"

local deps: Deps? = nil
local started = false

local function requireDeps(): Deps
	assert(deps, "ShopService.Init must run before use")
	return deps :: Deps
end

-- Speed Coil: raises the server-owned `BaseWalkSpeed`; GameState.applyWalkSpeed derives the
-- effective speed (× carrySpeedMult while carrying), so the coil can never undo the carry
-- slowdown (review P1-10).
local function applySpeedCoil(player: Player)
	local d = requireDeps()
	if not d.Monetization.owns(player, "speedCoil") then
		return
	end
	local humanoid = GameState.humanoidOf(player)
	if humanoid then
		humanoid:SetAttribute("SpeedCoil", true)
		GameState.setBaseWalkSpeed(player, GameConfig.movement.speedCoilWalkSpeed)
	end
end

-- Cash packs scale by rebirth so the pack stays relevant late (research: genre practice).
local function scaledCash(product: Products.Product, rebirths: number): number
	return math.floor((product.effect.cash or 0) * (1 + 0.5 * rebirths))
end

-- applyGrant half (inside the receipt update; no yields, no DataService calls).
local function applyCash(data: any, player: Player, product: Products.Product): boolean
	if (product.effect.cash or 0) <= 0 then
		return false
	end
	local amount = scaledCash(product, data.Rebirths or 0)
	requireDeps().AntiExploit.expectCurrencyJump(player, 3)
	data.Cash = Economy.clampCurrency((data.Cash or 0) + amount)
	return true
end

-- afterGrant half (after the commit).
local function afterCash(player: Player, product: Products.Product)
	local d = requireDeps()
	local profile = d.DataService.get(player)
	local rebirths = if profile then (profile.Data :: any).Rebirths or 0 else 0
	local amount = scaledCash(product, rebirths)
	d.Analytics.economy(
		player,
		"Source",
		AnalyticsEvents.Currency.Cash,
		amount,
		IncomeService.cash(player),
		AnalyticsEvents.Transaction.IAP,
		product.key,
		nil
	)
	Remotes.Toast:FireClient(player, {
		text = `+{Format.abbrev(amount)} {GameConfig.theme.currencyName}!`,
		kind = "success",
		seconds = 3,
		sound = "coin",
	})
	IncomeService.pushState(player)
end

-- Results of in-update grants, handed to the matching afterGrant (keyed by purchase id).
type RollResult = { item: GameState.OwnedItem, placement: IncomeService.Placement, value: number }
local rollResults: { [string]: RollResult } = {}
local rebirthResults: { [string]: { count: number } } = {}

local function receiptId(receipt: any?): string
	return if receipt ~= nil then tostring(receipt.PurchaseId) else "local"
end

local function installHooks()
	local catalog = GameConfig.products
	for _, product in catalog.products do
		local effect = product.effect
		if product.adReward then
			-- RewardedVideo verifies the receipt channel before paying.
			product.applyGrant = requireDeps().RewardedVideo.applyGrantFor(
				AD_PLACEMENT,
				function(data: any, player: Player): boolean
					return applyCash(data, player, product)
				end
			)
			product.afterGrant = function(player: Player, p: Products.Product)
				afterCash(player, p)
			end
		elseif effect.cash ~= nil then
			product.applyGrant = function(data: any, player: Player, p: Products.Product): boolean
				return applyCash(data, player, p)
			end
			product.afterGrant = function(player: Player, p: Products.Product)
				afterCash(player, p)
			end
		elseif effect.luckyBlock ~= nil then
			product.applyGrant = function(
				data: any,
				player: Player,
				p: Products.Product,
				receipt: any?
			): boolean
				local item, placement, value = SpawnService.luckyRollInData(
					data,
					player,
					(p.effect.luckyBlock :: { minRarity: string }).minRarity
				)
				rollResults[receiptId(receipt)] =
					{ item = item, placement = placement :: IncomeService.Placement, value = value }
				return true
			end
			product.afterGrant = function(player: Player, _p: Products.Product, receipt: any?)
				local id = receiptId(receipt)
				local result = rollResults[id]
				rollResults[id] = nil
				if result == nil then
					return
				end
				IncomeService.afterPlaced(player, result.item, result.placement, result.value)
				local def = GameState.itemDef(result.item.key)
				Remotes.Toast:FireClient(player, {
					text = `Lucky Roll: {if result.item.mutation ~= "None"
						then result.item.mutation .. " "
						else ""}{if def then def.name else result.item.key}!`,
					kind = "rarity",
					seconds = 4,
				})
			end
		elseif effect.rebirthSkip ~= nil then
			product.applyGrant = function(
				data: any,
				player: Player,
				p: Products.Product,
				receipt: any?
			): boolean
				-- Not while an egg is in the air: the rebirth clears the burrow and the hatch
				-- would land in the fresh one (brief.md C3). Returning false leaves the
				-- receipt unprocessed, so it is granted on the retry a few seconds later.
				local flightRt = GameState.runtime(player)
				if flightRt ~= nil and flightRt.eggInFlight then
					return false
				end
				local ok, newCount =
					RebirthService.applyInData(data, p.effect.rebirthSkip or 1, true)
				if ok then
					rebirthResults[receiptId(receipt)] = { count = newCount }
				end
				return ok
			end
			product.afterGrant = function(player: Player, _p: Products.Product, receipt: any?)
				local id = receiptId(receipt)
				local result = rebirthResults[id]
				rebirthResults[id] = nil
				if result ~= nil then
					RebirthService.afterRebirth(player, result.count, 0, true)
				end
			end
		end
	end
end

function ShopService.Init(dependencies: Deps)
	deps = dependencies
	installHooks()
	dependencies.Monetization.Init(GameConfig.products :: any, {
		DataService = dependencies.DataService :: any,
		Analytics = dependencies.Analytics :: any,
		Log = dependencies.Log :: any,
	})
	local adProducts = Products.adRewardProducts(GameConfig.products)
	local placements = {}
	for _, product in adProducts do
		table.insert(placements, { key = AD_PLACEMENT, productId = product.id })
	end
	dependencies.RewardedVideo.Init(placements, {
		DataService = dependencies.DataService :: any,
		Analytics = dependencies.Analytics :: any,
		Log = dependencies.Log :: any,
		Monetization = dependencies.Monetization :: any,
	})
	dependencies.Monetization.onOwnershipChanged(
		function(player: Player, key: string, owned: boolean)
			if owned and key == "speedCoil" then
				applySpeedCoil(player)
			end
		end
	)
end

function ShopService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	d.Monetization.Start()
	d.RewardedVideo.Start()
	Remotes.Shop_Prompt:OnServerEvent(function(player: Player, key: string)
		local entry = Products.byKey(GameConfig.products, key)
		if entry == nil then
			return
		end
		if entry.kind == "product" and (entry :: Products.Product).adReward then
			local result = d.RewardedVideo.show(player, AD_PLACEMENT)
			if result ~= "completed" then
				Remotes.Toast:FireClient(
					player,
					{ text = "No ad available right now.", kind = "info", seconds = 2 }
				)
			end
			return
		end
		if not d.Monetization.prompt(player, key) then
			Remotes.Toast:FireClient(
				player,
				{ text = "Not available yet.", kind = "info", seconds = 2 }
			)
		end
	end)
	local function bindPlayer(player: Player)
		player.CharacterAdded:Connect(function()
			task.defer(applySpeedCoil, player)
		end)
	end
	Players.PlayerAdded:Connect(bindPlayer)
	for _, player in Players:GetPlayers() do
		bindPlayer(player)
	end
	Mark.ok("shop", `{#GameConfig.products.passes} passes {#GameConfig.products.products} products`)
	d.Log.info(TAG, "started")
end

return ShopService
