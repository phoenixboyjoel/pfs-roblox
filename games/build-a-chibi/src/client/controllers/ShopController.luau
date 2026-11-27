--!strict
-- ShopController: the Shop modal built from Products.toClient(GameConfig.products) with
-- UI.ShopGrid. Owned state comes from HUD_State.passes; paid-random products are hidden when
-- PolicyService (queried once, client-side) says they are restricted (the server enforces the
-- same gate on prompt and grant). Buy -> `Shop_Prompt` -> Monetization.prompt on the server.

local Players = game:GetService("Players")
local PolicyService = game:GetService("PolicyService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Products = require(Shared.Products)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)
local UI = require(ReplicatedStorage.PFS.UI.Components)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local HUDController = require(script.Parent.HUDController)

local ShopController = {}

local trove = Trove.new()
local modal: Frame? = nil
local body: ScrollingFrame? = nil
local grid: Frame? = nil
local gridTrove: Trove.Trove? = nil
local owned: { [string]: boolean } = {}
local hidePaidRandom = true -- fail closed until policy says otherwise
local dirty = true

local function rebuild()
	local container = body
	if container == nil then
		return
	end
	if gridTrove then
		gridTrove:Clean()
		gridTrove = nil
	end
	local root, t = UI.ShopGrid.new({
		catalog = Products.toClient(GameConfig.products),
		owned = owned,
		hidePaidRandom = hidePaidRandom,
		currencyName = GameConfig.theme.currencyName,
		layer = "modal",
		onBuy = function(key: string)
			if ClientNet.debounce("shop_" .. key, 1) then
				ClientNet.event("Shop_Prompt"):FireServer(key)
			end
		end,
	})
	gridTrove = t
	grid = root
	root.Parent = container
	dirty = false
end

function ShopController.open()
	if dirty then
		rebuild()
	end
	if modal then
		UI.Modal.open(modal)
	end
end

function ShopController.Init()
	local gui = Theme.screenGui("PFS_Shop", "modal")
	local root, modalTrove, scroller =
		UI.Modal.new({ title = "SHOP", width = 760, height = 520, listGap = "sm" })
	trove:Add(modalTrove)
	modal = root
	body = scroller
	root.Parent = gui
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	trove:Add(gui)
	HUDController.setShopOpener(ShopController.open)
end

function ShopController.Start()
	trove:Add(HUDController.onState(function(state)
		local next: { [string]: boolean } = {}
		for _, key in state.passes do
			next[key] = true
		end
		local changed = false
		for key in next do
			if not owned[key] then
				changed = true
			end
		end
		for key in owned do
			if not next[key] then
				changed = true
			end
		end
		if changed then
			owned = next
			dirty = true
			if grid and modal and modal.Visible then
				rebuild()
			end
		end
	end))
	task.spawn(function()
		local ok, info = pcall(function()
			return PolicyService:GetPolicyInfoForPlayerAsync(Players.LocalPlayer)
		end)
		if ok and typeof(info) == "table" then
			hidePaidRandom = info.ArePaidRandomItemsRestricted == true
			dirty = true
		end
	end)
end

return ShopController
