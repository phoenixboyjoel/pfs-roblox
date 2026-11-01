--!strict
-- CodesService: promo-code redemption. The game supplies the code table and an `applyReward`
-- callback; this module owns validation, per-player dedup (profile `RedeemedCodes`), the global
-- use cap (OrderedDataStore `IncrementAsync`), expiry, and the 5-attempts-per-minute limiter.
--
--   CodesService.Init({
--     { code = "LAUNCH", reward = { cash = 500 } },
--     { code = "WEEK1", reward = { luck = 2 }, maxUses = 1000, expiresAt = 1764000000 },
--   }, function(data, player, reward, code) data.Cash += reward.cash; return true end,
--      function(player, reward, code) --[[toast / re-render]] end)
--   CodesService.Start()
--   -- then wire a Net function: return CodesService.redeem(player, raw)
--
-- Order of checks: ratelimit -> format/known -> expired -> already used -> global cap (DataStore)
-- -> ONE DataService.update that re-checks "already used", applies the reward to `data` and
-- stamps RedeemedCodes (review P1-11) -> afterReward -> save. The cap increment happens before
-- the reward so two servers cannot both hand out the last use; any failure (reward refused,
-- profile released, update failed) decrements it back and returns "invalid" (or "used").
--
-- `applyReward(data, player, reward, code) -> boolean` runs INSIDE the update: it must not
-- yield or call DataService. `afterReward(player, reward, code)` (optional) runs after commit.

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Log = require(Shared.Log)
local Codes = require(Shared.Codes)
local Config = require(Shared.Config)
local RateLimiter = require(Shared.RateLimiter)
local Types = require(Shared.Types)
local Net = require(Shared.Net)
local Schema = require(Shared.Schema)

local DataService = require(script.Parent.DataService)
local Analytics = require(script.Parent.Analytics)

local CodesService = {}

local TAG = "Codes"
local ATTEMPT_WINDOW_SECONDS = 60

export type CodeDefinition = Types.CodeDefinition
export type Status = Types.CodeRedeemStatus
export type ApplyReward = (data: any, player: Player, reward: any, code: string) -> boolean
export type AfterReward = (player: Player, reward: any, code: string) -> ()

type Entry = {
	code: string, -- canonical
	reward: any,
	maxUses: number?,
	expiresAt: number?,
}

local codes: { [string]: Entry } = {}
local applyReward: ApplyReward? = nil
local afterReward: AfterReward? = nil
local limiter = RateLimiter.new(5, ATTEMPT_WINDOW_SECONDS)
local countStore: OrderedDataStore? = nil
local inFlight: { [Player]: boolean } = {}
local started = false

local function getCountStore(): OrderedDataStore?
	if countStore then
		return countStore
	end
	local ok, store: any = pcall(function()
		return DataStoreService:GetOrderedDataStore(
			Config.getString("codes.storeName", "CodeRedeemCounts_v1")
		)
	end)
	if ok then
		countStore = store
		return store
	end
	Log.warn(TAG, "GetOrderedDataStore failed", { err = tostring(store) })
	return nil
end

-- Atomically claims one global use. Returns ok, newCount. Fails open (true) when the
-- DataStore is unreachable: a free reward for a few players beats a dead feature.
local function claimGlobalUse(entry: Entry): (boolean, number?)
	local store = getCountStore()
	if not store then
		return true, nil
	end
	if entry.maxUses == nil then
		-- Uncapped: count for analytics without blocking the redeem on a DataStore round trip.
		task.spawn(function()
			pcall(function()
				store:IncrementAsync(entry.code, 1)
			end)
		end)
		return true, nil
	end
	local ok, count: any = pcall(function(): number
		local newCount = store:IncrementAsync(entry.code, 1)
		return newCount
	end)
	if not ok then
		Log.warn(
			TAG,
			"IncrementAsync failed; allowing",
			{ code = entry.code, err = tostring(count) }
		)
		return true, nil
	end
	if typeof(count) == "number" and count > entry.maxUses then
		task.spawn(function()
			pcall(function()
				store:IncrementAsync(entry.code, -1)
			end)
		end)
		return false, count
	end
	return true, count
end

local function releaseGlobalUse(entry: Entry)
	local store = getCountStore()
	if not store then
		return
	end
	task.spawn(function()
		pcall(function()
			store:IncrementAsync(entry.code, -1)
		end)
	end)
end

-- `definitions` entries: { code, reward, maxUses?, expiresAt? }. Codes are normalized with
-- Codes.normalize; duplicates after normalization are an error (two codes that differ only in
-- dashes would collide at redeem time).
function CodesService.Init(definitions: { CodeDefinition }, apply: ApplyReward, after: AfterReward?)
	assert(typeof(definitions) == "table", "CodesService.Init: definitions table required")
	assert(typeof(apply) == "function", "CodesService.Init: applyReward function required")
	applyReward = apply
	afterReward = after
	codes = {}
	for index, def in definitions do
		local canonical = Codes.canonical(def.code)
		if not canonical then
			error(
				`CodesService.Init: definitions[{index}].code "{tostring(def.code)}" is not a valid code`
			)
		end
		if codes[canonical] then
			error(`CodesService.Init: duplicate code "{canonical}" after normalization`)
		end
		codes[canonical] = {
			code = canonical,
			reward = def.reward,
			maxUses = def.maxUses,
			expiresAt = def.expiresAt,
		}
	end
	limiter =
		RateLimiter.new(Config.getNumber("codes.attemptsPerMinute", 5), ATTEMPT_WINDOW_SECONDS)
end

function CodesService.Start()
	if started then
		return
	end
	started = true
	Players.PlayerRemoving:Connect(function(player)
		limiter:reset(player.UserId)
		inFlight[player] = nil
	end)
	local count = 0
	for _ in codes do
		count += 1
	end
	Log.info(TAG, "started", { codes = count })
end

-- Yields (DataStore). Returns the status plus the canonical code when known.
function CodesService.redeem(player: Player, raw: any): (Status, string?)
	if not limiter:allow(player.UserId) then
		return "ratelimited", nil
	end
	local canonical = Codes.canonical(raw)
	if not canonical then
		return "invalid", nil
	end
	local entry = codes[canonical]
	if not entry then
		Analytics.custom(player, "code_invalid", 1)
		return "invalid", canonical
	end
	if entry.expiresAt ~= nil and os.time() > entry.expiresAt then
		return "expired", canonical
	end
	local profile = DataService.get(player)
	if not profile then
		return "invalid", canonical
	end
	if profile.Data.RedeemedCodes[canonical] ~= nil then
		return "used", canonical
	end
	if inFlight[player] then
		-- A second redeem while the first awaits the DataStore; treat as spam.
		return "ratelimited", canonical
	end
	inFlight[player] = true

	local status: Status = "ok"
	local ok, err: any = pcall(function()
		local claimed = claimGlobalUse(entry)
		if not claimed then
			status = "exhausted"
			return
		end
		if player.Parent == nil or DataService.get(player) ~= profile then
			releaseGlobalUse(entry)
			status = "invalid"
			return
		end
		local apply = applyReward
		local granted = false
		local raced = false
		if apply then
			-- Reward and stamp in ONE update: a save holds both or neither.
			DataService.update(player, function(data)
				if data.RedeemedCodes[canonical] ~= nil then
					raced = true
					return
				end
				local applyOk, result: any = pcall(apply, data, player, entry.reward, canonical)
				if applyOk and result == true then
					data.RedeemedCodes[canonical] = os.time()
					granted = true
				elseif not applyOk then
					Log.error(
						TAG,
						"applyReward threw",
						{ code = canonical, err = tostring(result) }
					)
				end
			end)
		end
		if not granted then
			releaseGlobalUse(entry)
			status = if raced then "used" else "invalid"
			return
		end
		local after = afterReward
		if after then
			local afterOk, afterErr: any = pcall(after, player, entry.reward, canonical)
			if not afterOk then
				Log.error(TAG, "afterReward threw", { code = canonical, err = tostring(afterErr) })
			end
		end
		DataService.save(player)
		Analytics.custom(player, "code_redeemed", 1, { code = canonical })
		Log.info(TAG, "redeemed", { userId = player.UserId, code = canonical })
	end)
	inFlight[player] = nil
	if not ok then
		Log.error(
			TAG,
			"redeem error",
			{ userId = player.UserId, code = canonical, err = tostring(err) }
		)
		return "invalid", canonical
	end
	return status, canonical
end

-- Defines the standard `RedeemCode` RemoteFunction (client sends raw string, receives status).
-- Call from the game's Bootstrap when you want the default wiring instead of your own.
function CodesService.defineRemote(): Net.Function
	local fn = Net.defineFunction(
		"RedeemCode",
		{ Schema.string({ max = Codes.MAX_RAW_LENGTH }) },
		Schema.enum({ "ok", "invalid", "used", "expired", "exhausted", "ratelimited" }),
		{ rate = { count = 6, perSeconds = 60 } }
	)
	if RunService:IsServer() then
		fn:OnServerInvoke(function(player: Player, raw: string): Status
			local status: Status = CodesService.redeem(player, raw)
			return status
		end)
	end
	return fn
end

-- Read-only view for Admin `!codes` and BuildHealth.
function CodesService.list(): { Entry }
	local out = {}
	for _, entry in codes do
		table.insert(out, table.clone(entry))
	end
	table.sort(out, function(a: Entry, b: Entry)
		return a.code < b.code
	end)
	return out
end

function CodesService.has(code: string): boolean
	local canonical = Codes.canonical(code)
	return canonical ~= nil and codes[canonical] ~= nil
end

return CodesService
