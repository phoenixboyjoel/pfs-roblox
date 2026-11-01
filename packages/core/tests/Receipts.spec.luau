--!strict
local Harness = require("./_harness")
local Receipts = require("../src/shared/Receipts")

return Harness.suite({
	{
		name = "status none / pending / granted / legacy",
		fn = function()
			local ledger: { [string]: any } = {
				a = { at = 1, granted = false },
				b = { at = 2, granted = true },
				c = 3,
			}
			Harness.eq(Receipts.status(ledger, "a"), "pending")
			Harness.eq(Receipts.status(ledger, "b"), "granted")
			Harness.eq(Receipts.status(ledger, "c"), "granted")
			Harness.eq(Receipts.status(ledger, "zz"), "none")
			Harness.eq(Receipts.status(nil, "a"), "none")
			Harness.eq(Receipts.isGranted(ledger, "a"), false)
		end,
	},
	{
		name = "mark keeps the original stamp",
		fn = function()
			local ledger: { [string]: any } = {}
			Receipts.mark(ledger, "x", false, 100)
			Harness.eq(Receipts.status(ledger, "x"), "pending")
			Receipts.mark(ledger, "x", true, 200)
			Harness.eq(ledger.x.at, 100)
			Harness.eq(Receipts.status(ledger, "x"), "granted")
		end,
	},
	{
		name = "prune keeps max, drops oldest granted before any pending",
		fn = function()
			local ledger: { [string]: any } = {}
			ledger.oldPending = { at = 1, granted = false }
			for i = 1, 10 do
				ledger[`g{i}`] = { at = 100 + i, granted = true }
			end
			ledger.legacy = 50
			Receipts.prune(ledger, 5)
			local count = 0
			for _ in ledger do
				count += 1
			end
			Harness.eq(count, 5)
			Harness.ok(ledger.oldPending ~= nil, "pending survives")
			Harness.eq(ledger.legacy, nil)
			Harness.ok(ledger.g10 ~= nil, "newest granted survives")
			Harness.eq(ledger.g1, nil)
		end,
	},
	{
		name = "prune is a no-op under the cap",
		fn = function()
			local ledger: { [string]: any } = { a = 1, b = { at = 2, granted = false } }
			Receipts.prune(ledger, 500)
			Harness.ok(ledger.a ~= nil and ledger.b ~= nil)
		end,
	},
	{
		name = "unknown product ids are retried unless explicitly retired",
		fn = function()
			Harness.eq(Receipts.unknownProductDecision(123, nil), "retry")
			Harness.eq(Receipts.unknownProductDecision(123, {}), "retry")
			Harness.eq(Receipts.unknownProductDecision(123, { 456 }), "retry")
			Harness.eq(Receipts.unknownProductDecision(123, { 456, 123 }), "acknowledge")
			-- Ids typed as strings in config still match.
			Harness.eq(Receipts.unknownProductDecision(123, { "123" }), "acknowledge")
		end,
	},
})
