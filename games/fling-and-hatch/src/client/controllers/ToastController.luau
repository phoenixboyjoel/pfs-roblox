--!strict
-- ToastController: one Toast host on the "toast" layer. Listens to the `Toast` remote (server
-- feedback, Admin announce, LiveOps banners) and exposes `push` for other controllers.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)
local UI = require(ReplicatedStorage.PFS.UI.Components)
local ToastComponent = require(ReplicatedStorage.PFS.UI.Components.Toast)

local ToastController = {}

local trove = Trove.new()
local host: Frame? = nil

export type Message = ToastComponent.Message

function ToastController.push(message: Message)
	if host then
		UI.Toast.push(host, message)
	end
end

function ToastController.Init()
	local gui = Theme.screenGui("PFS_Toasts", "toast")
	local frame, toastTrove = UI.Toast.new({ parent = gui, maxVisible = 3 })
	trove:Add(toastTrove)
	host = frame
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	trove:Add(gui)
end

function ToastController.Start()
	trove:Add(ClientNet.event("Toast"):OnClientEvent(function(payload: any)
		if typeof(payload) ~= "table" or typeof(payload.text) ~= "string" then
			return
		end
		local kind = payload.kind
		local color: Color3? = nil
		if kind == "rarity" and typeof(payload.rarity) == "string" then
			color = Theme.rarityColor(payload.rarity)
		end
		ToastController.push({
			text = payload.text,
			kind = if typeof(kind) == "string" then kind :: any else "info",
			seconds = if typeof(payload.seconds) == "number" then payload.seconds else nil,
			color = color,
			sound = if typeof(payload.sound) == "string" then payload.sound else nil,
		})
	end))
end

return ToastController
