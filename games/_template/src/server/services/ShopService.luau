--!strict
-- ShopService: wires the GameConfig product catalog into core Monetization. Pass grants
-- (cashMult / lockBonus) are read live by IncomeService and LockService from Products.combineGrants
-- so nothing needs to happen on grant except the Speed Coil tool and a re-render. Dev product
-- effects (cash packs, lucky roll, rebirth skip, ad reward) are applied here through the
-- product `onPurchase` hooks installed at Init. `Shop_Prompt` -> Monetization.prompt.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Products = require(Shared.Products)
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Format = require(Shared.Format)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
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
	RewardedVideo: typeof(require(ServerScriptService.PFS.Server.RewardedVideo)),
}

local TAG = "Shop"
local SPEED_COIL_SPEED = 24
local AD_PLACEMENT = "shop_free_cash"

local deps: Deps? = nil
local started = false

local function requireDeps(): Deps
	assert(deps, "ShopService.Init must run before use")
	return deps :: Deps
end

-- Speed Coil: a plain WalkSpeed bump applied on every spawn while the pass is owned. Uses a
-- Humanoid attribute rather than a Tool so it stacks cleanly with the carry slowdown.
local function applySpeedCoil(player: Player)
	local d = requireDeps()
	if not d.Monetization.owns(player, "speedCoil") then
		return
	end
	local character = player.Character
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
	if humanoid then
		humanoid.WalkSpeed = SPEED_COIL_SPEED
		humanoid:SetAttribute("SpeedCoil", true)
		-- TheftService restores to this after a carry instead of the StarterPlayer default.
		humanoid:SetAttribute("BaseWalkSpeed", SPEED_COIL_SPEED)
	end
end

local function grantCash(player: Player, product: Products.Product): boolean
	local amount = product.effect.cash or 0
	if amount <= 0 then
		return false
	end
	-- Scale cash packs by rebirth so the pack stays relevant late (research: genre practice).
	local profile = requireDeps().DataService.get(player)
	local rebirths = if profile then (profile.Data :: any).Rebirths or 0 else 0
	local scaled = math.floor(amount * (1 + 0.5 * rebirths))
	IncomeService.addCash(player, scaled, product.key, AnalyticsEvents.Transaction.IAP)
	Remotes.Toast:FireClient(player, {
		text = `+{Format.abbrev(scaled)} {GameConfig.theme.currencyName}!`,
		kind = "success",
		seconds = 3,
		sound = "coin",
	})
	IncomeService.pushState(player)
	return true
end

local function installHooks()
	local catalog = GameConfig.products
	for _, product in catalog.products do
		local effect = product.effect
		if product.adReward then
			-- RewardedVideo.grantFor verifies the receipt channel before paying.
			product.onPurchase = requireDeps().RewardedVideo.grantFor(
				AD_PLACEMENT,
				function(player: Player): boolean
					return grantCash(player, product)
				end
			)
		elseif effect.cash ~= nil then
			product.onPurchase = function(player: Player, p: Products.Product): boolean
				return grantCash(player, p)
			end
		elseif effect.luckyBlock ~= nil then
			product.onPurchase = function(player: Player, p: Products.Product): boolean
				local item = SpawnService.luckyRoll(
					player,
					(p.effect.luckyBlock :: { minRarity: string }).minRarity
				)
				Remotes.Toast:FireClient(player, {
					text = `Lucky Roll: {item.mutation ~= "None" and item.mutation .. " " or ""}{item.key}!`,
					kind = "rarity",
					seconds = 4,
				})
				return true
			end
		elseif effect.rebirthSkip ~= nil then
			product.onPurchase = function(player: Player, p: Products.Product): boolean
				return RebirthService.grantFree(player, p.effect.rebirthSkip or 1)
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
