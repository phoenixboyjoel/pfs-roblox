--!strict
-- Receipts: pure helpers for the profile receipt ledger (`Data.Receipts`), shared by
-- DataService and Monetization and Lune-tested.
--
-- Entry shape (2026-11 contract): `Receipts[purchaseId] = { at = os.time(), granted = bool }`.
-- `granted = false` means "recorded, effect not confirmed" and the next ProcessReceipt call for
-- that id RE-RUNS the grant; only `granted = true` confirms. The record and the effect are
-- written in the same DataService.update, so a save can never contain one without the other.
-- Legacy entries (a bare os.time() number, written before this contract) are treated as
-- granted: under the old flow the number was written immediately before the grant, and
-- re-granting every historical purchase on load would be far worse than the old risk.

local Receipts = {}

export type Entry = { at: number, granted: boolean }
export type Ledger = { [string]: any }
export type Status = "none" | "pending" | "granted"

Receipts.MAX = 500

function Receipts.status(ledger: Ledger?, id: string): Status
	if type(ledger) ~= "table" then
		return "none"
	end
	local entry = ledger[id]
	if entry == nil then
		return "none"
	end
	if type(entry) == "number" then
		return "granted"
	end
	if type(entry) == "table" and entry.granted == true then
		return "granted"
	end
	return "pending"
end

function Receipts.isGranted(ledger: Ledger?, id: string): boolean
	return Receipts.status(ledger, id) == "granted"
end

local function stampOf(entry: any): number
	if type(entry) == "number" then
		return entry
	end
	if type(entry) == "table" and type(entry.at) == "number" then
		return entry.at
	end
	return 0
end

-- Drops the oldest entries until at most `max` (default MAX) remain. Pending entries are only
-- dropped after every granted one is gone, so a grant that is waiting for its retry is never
-- the one that gets pruned.
function Receipts.prune(ledger: Ledger, max: number?)
	local limit = max or Receipts.MAX
	local entries = {}
	for id, entry in ledger do
		table.insert(entries, {
			id = id,
			at = stampOf(entry),
			pending = Receipts.status(ledger, id) == "pending",
		})
	end
	if #entries <= limit then
		return
	end
	table.sort(entries, function(a, b)
		if a.pending ~= b.pending then
			return not a.pending -- granted first (pruned first)
		end
		if a.at ~= b.at then
			return a.at < b.at
		end
		return a.id < b.id
	end)
	for index = 1, #entries - limit do
		ledger[entries[index].id] = nil
	end
end

-- Decision for a receipt whose product id is not in the catalog (verification 2026-11-01,
-- P0-3 P2): "acknowledge" only when the id is on the game's explicit `retiredProductIds`
-- list; otherwise "retry" (NotProcessedYet) forever, because the id may belong to a newer
-- build or a mistyped catalog entry and acknowledging would lose a real purchase.
export type UnknownDecision = "acknowledge" | "retry"

function Receipts.unknownProductDecision(productId: number, retired: { any }?): UnknownDecision
	if type(retired) == "table" then
		for _, id in retired do
			if tonumber(id) == productId then
				return "acknowledge"
			end
		end
	end
	return "retry"
end

-- Writes `{ at, granted }` for `id` (keeps the original `at` when re-marking) and prunes.
function Receipts.mark(ledger: Ledger, id: string, granted: boolean, now: number): Entry
	local existing = ledger[id]
	local at = if existing ~= nil then stampOf(existing) else now
	if at == 0 then
		at = now
	end
	local entry: Entry = { at = at, granted = granted }
	ledger[id] = entry
	Receipts.prune(ledger)
	return entry
end

return Receipts
