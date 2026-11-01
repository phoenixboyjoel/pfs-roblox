--!strict
-- ChatCommandController: the required `/` path for admin commands. Under TextChatService a
-- message that matches a TextChatCommand never reaches `Player.Chatted` on the server, so this
-- registers `/pfs` (alias `/admin`) and forwards the rest of the line through the
-- `Admin_Command` Net event. The server re-checks admin status on every call; a non-admin
-- firing it is flagged and ignored, so there is nothing to gate here.
--
--   /pfs cash 1000      /pfs give ember_fox Gold      /pfs lock 30      /pfs health
--   /pfs help           /admin announce Restock in 1 minute

local TextChatService = game:GetService("TextChatService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Log = require(Shared.Log)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)

local ChatCommandController = {}

local TAG = "ChatCommand"
local COMMAND_NAME = "PFSAdminCommand"
local MAX_LINE = 200

local trove = Trove.new()

local function stripAlias(text: string): string
	-- "/pfs cash 100" -> "cash 100"; "/admin" -> "".
	local rest = string.match(text, "^/%S+%s*(.*)$") or ""
	return string.sub(rest, 1, MAX_LINE)
end

function ChatCommandController.Init()
	-- Nothing to wire; present for the Init/Start lifecycle.
end

function ChatCommandController.Start()
	local okCommand, err = pcall(function()
		local existing = TextChatService:FindFirstChild(COMMAND_NAME)
		if existing then
			existing:Destroy()
		end
		local command = Instance.new("TextChatCommand")
		command.Name = COMMAND_NAME
		command.PrimaryAlias = "/pfs"
		command.SecondaryAlias = "/admin"
		command.AutocompleteVisible = false
		command.Enabled = true
		trove:Connect(command.Triggered, function(_source: TextSource, text: string)
			local line = stripAlias(text)
			if #line == 0 then
				line = "help"
			end
			ClientNet.event("Admin_Command"):FireServer(line)
		end)
		command.Parent = TextChatService
		trove:Add(command)
	end)
	if not okCommand then
		Log.warn(TAG, "TextChatCommand registration failed", { err = tostring(err) })
	end
end

return ChatCommandController
