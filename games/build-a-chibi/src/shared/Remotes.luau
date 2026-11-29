--!strict
-- Remotes: the ONE place every remote in this game is defined. Required by the server
-- Bootstrap (creates the instances before players join) and by the client Bootstrap via
-- `ClientNet.load` (so controllers can `ClientNet.event("Buy")`). Every client -> server event
-- carries a Schema per argument and a per-player rate; server -> client pushes have an empty
-- schema (clients never fire them; a client that does is rate-limited and ignored).
--
-- Core defines a few remotes itself (Admin_Command, Leaderboard_<name>, LiveOps_State, PFSNonce).
-- They are re-declared here with identical shapes so the client side knows them too; Net
-- returns the existing definition when the server registers the same name again.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Net = require(Shared.Net)
local Schema = require(Shared.Schema)
local Codes = require(Shared.Codes)

local GameConfig = require(script.Parent.GameConfig)

local Remotes = {}

local MAX_SLOTS = GameConfig.plot.maxSlots
local BELT = GameConfig.spawn.beltPositions
local SERVER_SIZE = GameConfig.game.serverSize

Remotes.names = {
	"Buy",
	"Place",
	"Steal",
	"Deliver",
	"Rebirth",
	"Lock",
	"Assembly_Discard",
	"Assembly_Event",
	"Spin_Request",
	"Spin_Notify",
	"Shop_Prompt",
	"Code_Redeem",
	"Admin_Command",
	"HUD_State",
	"Spawn_Reveal",
	"Toast",
	"Leaderboard_Cash",
	"LiveOps_State",
}

-- client -> server intents ---------------------------------------------------------------

-- Buy the item sitting at belt position `index`.
Remotes.Buy = Net.defineEvent("Buy", { Schema.integer({ min = 1, max = BELT }) }, {
	rate = { count = 6, perSeconds = 5 },
})

-- Place pocket item `pocketIndex` into own slot `slot` (0 = first free).
Remotes.Place = Net.defineEvent("Place", {
	Schema.integer({ min = 1, max = 64 }),
	Schema.integer({ min = 0, max = MAX_SLOTS }),
}, { rate = { count = 6, perSeconds = 5 } })

-- Pick up the item in plot `plotIndex` slot `slot` (same validation as the ProximityPrompt path).
Remotes.Steal = Net.defineEvent("Steal", {
	Schema.integer({ min = 1, max = SERVER_SIZE }),
	Schema.integer({ min = 1, max = MAX_SLOTS }),
}, { rate = { count = 4, perSeconds = 5 } })

-- Deliver the carried item into own slot `slot` (0 = first free).
Remotes.Deliver = Net.defineEvent("Deliver", { Schema.integer({ min = 0, max = MAX_SLOTS }) }, {
	rate = { count = 4, perSeconds = 5 },
})

Remotes.Rebirth = Net.defineEvent("Rebirth", {}, { rate = { count = 2, perSeconds = 5 } })

Remotes.Lock = Net.defineEvent("Lock", {}, { rate = { count = 3, perSeconds = 5 } })

-- Take the part off own mannequin slot ("Head" | "Body" | "Legs") for a partial refund.
Remotes.Assembly_Discard = Net.defineEvent("Assembly_Discard", {
	Schema.enum({ "Head", "Body", "Legs" }),
}, { rate = { count = 3, perSeconds = 5 } })

-- Spin the daily wheel. The server decides everything; the reply says which slice to stop on.
Remotes.Spin_Request = Net.defineFunction(
	"Spin_Request",
	{},
	Schema.table({
		ok = Schema.boolean(),
		index = Schema.optional(Schema.integer({ min = 1, max = 16 })),
		seconds = Schema.optional(Schema.number({ min = 0, max = 30 })),
		reason = Schema.optional(Schema.string({ max = 120 })),
	}),
	{ rate = { count = 3, perSeconds = 5 }, timeout = 10 }
)

-- Server push: one line of text for the wheel's own toast.
Remotes.Spin_Notify = Net.defineEvent("Spin_Notify", {}, { rate = { count = 1, perSeconds = 60 } })

-- Ask the server to prompt a Robux purchase for catalog key.
Remotes.Shop_Prompt = Net.defineEvent("Shop_Prompt", {
	Schema.string({ max = 32, pattern = "^[%a_][%w_]*$" }),
}, { rate = { count = 3, perSeconds = 5 } })

-- Redeem a promo code; returns one of the CodeRedeemStatus strings.
Remotes.Code_Redeem = Net.defineFunction(
	"Code_Redeem",
	{ Schema.string({ max = Codes.MAX_RAW_LENGTH }) },
	Schema.enum({ "ok", "invalid", "used", "expired", "exhausted", "ratelimited" }),
	{ rate = { count = 6, perSeconds = 60 }, timeout = 10 }
)

-- The `/pfs <cmd>` TextChatCommand forwards its line here (core Admin owns the handler).
Remotes.Admin_Command = Net.defineEvent("Admin_Command", { Schema.string({ max = 200 }) }, {
	rate = { count = 5, perSeconds = 5 },
})

-- server -> client pushes -----------------------------------------------------------------

-- 2 Hz snapshot: { cash, income, lockEndsAt, cooldownEndsAt, rebirths, rebirthCost, slots,
-- slotsUsed, pocket, passes, restockEndsAt, newbieUntil, carrying, plotIndex }.
Remotes.HUD_State = Net.defineEvent("HUD_State", {}, { rate = { count = 1, perSeconds = 60 } })

-- { beltIndex, key, name, rarity, mutation, position } when an item lands on the belt.
Remotes.Spawn_Reveal = Net.defineEvent(
	"Spawn_Reveal",
	{},
	{ rate = { count = 1, perSeconds = 60 } }
)

-- Mannequin activity, to every client (world VFX) with `userId` so the owner also gets the
-- banner: { kind = "mounted" | "completed" | "discarded", userId, plotIndex, slot, key, name,
-- rarity, mutation, mounted, tier?, mult?, income?, plotSlot? }.
Remotes.Assembly_Event = Net.defineEvent(
	"Assembly_Event",
	{},
	{ rate = { count = 1, perSeconds = 60 } }
)

-- { text, kind, seconds } notifications (Admin announce, LiveOps banners, service feedback).
Remotes.Toast = Net.defineEvent("Toast", {}, { rate = { count = 1, perSeconds = 60 } })

-- Core-owned pushes re-declared for the client side.
Remotes.Leaderboard_Cash = Net.defineEvent("Leaderboard_Cash", {}, {
	rate = { count = 1, perSeconds = 60 },
})
Remotes.LiveOps_State = Net.defineEvent(
	"LiveOps_State",
	{},
	{ rate = { count = 1, perSeconds = 60 } }
)

return Remotes
