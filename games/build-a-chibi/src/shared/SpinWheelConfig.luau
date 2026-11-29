--!strict
-- SpinWheelConfig: GameConfig.spin in the shape BloxBase's Spin Wheel menu reads (its own
-- SpinConfig module now just returns this). One table feeds the wheel face, the "PRIZE CHANCES"
-- list and, through SpinRules, the server's roll.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Format = require(ReplicatedStorage.PFS.Shared.Format)
local GameConfig = require(script.Parent.GameConfig)

local spin = GameConfig.spin
local art = spin.art

local function image(id: number): string
	return `rbxassetid://{id}`
end

local ICONS: { [string]: number } = { coin = art.coin, bag = art.bag, star = art.star }
local CURRENCY = string.upper(GameConfig.theme.currencyName)

-- The menu makes its own Sound objects from these. "" means silent (an id of 0 is a placeholder).
local function sound(key: string): string
	local def = ((GameConfig.audio :: any) :: { [string]: { id: number } })[key]
	return if def and def.id > 0 then image(def.id) else ""
end

local prizes = {}
for index, prize in spin.prizes do
	prizes[index] = {
		label = `{Format.abbrev(prize.coins)} {CURRENCY}`,
		chance = prize.weight,
		icon = image(ICONS[prize.art or "coin"] or art.coin),
		reward = { Coins = prize.coins },
		jackpot = prize.jackpot == true,
	}
end

return {
	FreeSpinHours = spin.freeSpinHours,
	SpinSeconds = spin.spinSeconds,
	ExtraTurns = spin.extraTurns,
	WheelRadius = 7,
	IdleSpeed = 20,
	WheelImage = image(art.wheel),
	PointerIcon = image(art.pointer),
	SpinIcon = image(art.button),
	Prizes = prizes,
	AnnounceJackpot = false, -- SpinService announces it
	-- No spin packs are sold in this build.
	Products = {} :: { { spins: number, productId: number, label: string } },
	-- Ours, from GameConfig.audio; the template's own sound uploads are not used.
	Sounds = {
		Tick = sound("spin_tick"),
		Win = sound("spin_win"),
		Jackpot = sound("spin_jackpot"),
		Error = sound("error"),
	} :: { [string]: string },
	SetProcessReceipt = false,
	SaveData = false,
}
