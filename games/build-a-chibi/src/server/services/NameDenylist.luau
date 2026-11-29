--!strict
-- NameDenylist: words that must never appear in a part fragment or a composed figure name.
-- Romance and suggestive terms (Roblox Community Standards, "Romantic and Sexual Content") plus
-- the words this game's Roblox strings avoid by owner decision (docs/decisions/ADR-0003).
--
-- Server-only on purpose. Everything under src/shared replicates to every client, and ADR-0003
-- says these words reach no client, not even as constants in a module nobody renders. The only
-- readers are the `roster` BuildHealth check in Bootstrap and the Lune spec.
--
-- The repo's A-6 IP names are not repeated here: scripts/checks/safety_gate.py already fails
-- the build on them anywhere in the source.

local NameDenylist: { string } = {
	"waifu",
	"husbando",
	"anime",
	"senpai",
	"sexy",
	"hot",
	"spicy",
	"naughty",
	"kiss",
	"kissy",
	"love",
	"lover",
	"crush",
	"date",
	"dating",
	"flirt",
	"flirty",
	"babe",
	"baddie",
	"girlfriend",
	"boyfriend",
	"wife",
	"bride",
	"honey",
	"cutie",
	"thicc",
	"lewd",
}

return NameDenylist
