--!strict
-- Types: the small set of shared export types that cross module boundaries. Game-specific
-- shapes live in the game's own modules; this file only holds what core itself needs to agree
-- on between client, server and tests. Pure (no Roblox dependency).

local Types = {}

-- Everything DataService puts on every profile regardless of game. Game templates extend this
-- shape; `Meta`, `Receipts` and `RedeemedCodes` are reserved keys.
export type ProfileMeta = {
	version: number, -- schema version; migrations run while version < latest
	createdAt: number, -- os.time() of first load
	lastSeen: number, -- os.time() of the most recent load or release
	loads: number, -- session count, for analytics bucketing
}

export type PlayerProfileData = {
	Meta: ProfileMeta,
	-- purchaseId -> { at = os.time(), granted = bool } (legacy entries: a bare os.time()).
	-- See shared/Receipts.luau for the contract; dedup for ProcessReceipt.
	Receipts: { [string]: any },
	RedeemedCodes: { [string]: number }, -- normalized code -> os.time()
	[string]: any, -- game-specific fields from the template
}

-- A data migration. Runs once per profile in ascending `version` order when
-- `Meta.version < version`; must be idempotent and must not yield.
export type Migration = {
	version: number,
	up: (data: PlayerProfileData) -> (),
}

export type ProductKind = "pass" | "product"

-- Monetization catalog entry (shape agreed with server/Monetization).
export type Product = {
	id: number, -- Roblox asset/product id; 0 = placeholder (BuildHealth warns)
	key: string, -- stable in-code key, e.g. "vip", "cash_small"
	kind: ProductKind,
	name: string?, -- display name override; defaults to Roblox product info
	price: number?, -- Robux, informational (Roblox is the source of truth)
}

-- Promo code definition consumed by server/CodesService.
export type CodeDefinition = {
	code: string, -- raw form; normalized on Init
	reward: any, -- opaque, interpreted by the game's applyReward
	maxUses: number?, -- global cap across all players; nil = unlimited
	expiresAt: number?, -- unix seconds; nil = never
}

export type CodeRedeemStatus = "ok" | "invalid" | "used" | "expired" | "exhausted" | "ratelimited"

export type DeviceClass = "phone" | "tablet" | "desktop" | "console"

-- Rate-limit shape shared by Net and every service that defines a budget.
export type Rate = { count: number, perSeconds: number }

return Types
