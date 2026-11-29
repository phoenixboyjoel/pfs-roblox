--!strict
-- FlingService: the differentiator (brief.md revision 4a). Buy an egg at the Launch Pad, aim
-- across the valley, fling. The egg flies a fixed distance and sweeps up the warmth motes on
-- its line (capped luck); the critter it hatches goes straight to the flinger's burrow by the
-- keep-your-best rule.
--
-- Server authority: the client sends ONE intent, `Fling(eggIndex, aim)`. The server owns the
-- mote field and computes the line, the motes swept, the luck, the roll and the "1 in N".
-- The roll is decided at the sale; the flight only shows it. `Fling_Result` tells clients what
-- to animate.
--
-- Nothing paid for is lost and nothing can be re-rolled: there is no refund, and a flinger who
-- leaves mid-flight has the hatch banked into their save by the same rule.

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.PFS.Shared
local Economy = require(Shared.Economy)
local Rarity = require(Shared.Rarity)
local Mutations = require(Shared.Mutations)
local FlingMath = require(Shared.FlingMath)
local Appointment = require(Shared.Appointment)
local Format = require(Shared.Format)
local AnalyticsEvents = require(Shared.AnalyticsEvents)
local Products = require(Shared.Products)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)
local Remotes = require(ReplicatedStorage.Game.Shared.Remotes)
local GameState = require(script.Parent.GameState)
local IncomeService = require(script.Parent.IncomeService)
local SpawnService = require(script.Parent.SpawnService)
local Mark = require(script.Parent.Mark)

local FlingService = {}

export type Deps = {
	Log: typeof(require(Shared.Log)),
	DataService: typeof(require(ServerScriptService.PFS.Server.DataService)),
	Analytics: typeof(require(ServerScriptService.PFS.Server.Analytics)),
	AntiExploit: typeof(require(ServerScriptService.PFS.Server.AntiExploit)),
	Monetization: typeof(require(ServerScriptService.PFS.Server.Monetization)),
	LiveOps: typeof(require(ServerScriptService.PFS.Server.LiveOps)),
	GroupPerk: typeof(require(ServerScriptService.PFS.Server.GroupPerk)),
}

-- A sold egg whose hatch has not been placed yet.
type Pending = {
	item: GameState.OwnedItem,
	price: number,
}

local TAG = "Fling"
-- The valley leaves the plaza between plot 1 (0 degrees) and plot 2 (60 degrees).
local LANE_ANGLE = math.pi / 6
-- Past the plaza slab (60 x 60, top at 0.5) so the pads sit on the baseplate.
local PAD_RADIUS = 40
local LANE_FLOOR_FROM = 90
local LANE_FLOOR_MARGIN = 24
local GROUND_Y = 0
local MOTE_HEIGHT = 5
local MOTE_FROM = 0.2
local EGG_SPACING = 7
local PAD_COLOR = Color3.fromRGB(70, 60, 52)
local MOTE_COLOR = Color3.fromRGB(255, 201, 77)
local ZONE_COLORS = {
	Color3.fromRGB(122, 150, 82),
	Color3.fromRGB(150, 138, 92),
	Color3.fromRGB(104, 128, 120),
}

local CFG = GameConfig.fling
-- Fixed range: min and max are the same, so FlingMath.landing ignores charge.
local LANE: FlingMath.Lane = {
	minRange = CFG.range,
	maxRange = CFG.range,
	halfWidth = CFG.halfWidth,
	sweepRadius = CFG.sweepRadius,
}
local LUCK: FlingMath.Luck = {
	base = CFG.luckBase,
	perMote = CFG.luckPerMote,
	cap = CFG.luckCap,
}

local LANE_DIR = Vector3.new(math.cos(LANE_ANGLE), 0, math.sin(LANE_ANGLE))
local LANE_RIGHT = Vector3.new(-math.sin(LANE_ANGLE), 0, math.cos(LANE_ANGLE))
local PAD_ORIGIN = LANE_DIR * PAD_RADIUS

local deps: Deps? = nil
local started = false
local rng = Random.new()
local valley: Folder? = nil
local motes: { FlingMath.Mote } = {}
local moteParts: { Part } = {}
local pending: { [Player]: Pending } = {}
-- UserIds holding the Golden charge (a flag, never a count; set only on an appointment tick).
local goldenReady: { [number]: boolean } = {}

local function requireDeps(): Deps
	assert(deps, "FlingService.Init must run before use")
	return deps :: Deps
end

local function uniform(): number
	return rng:NextNumber()
end

-- Lane coordinates (distance along, lateral across) -> world position at `height`.
local function laneToWorld(distance: number, lateral: number, height: number): Vector3
	local flat = PAD_ORIGIN + LANE_DIR * distance + LANE_RIGHT * lateral
	return Vector3.new(flat.X, GROUND_Y + height, flat.Z)
end

local function eggPadPosition(index: number): Vector3
	local offset = (index - (#GameConfig.eggs + 1) / 2) * EGG_SPACING
	return laneToWorld(0, offset, 0)
end

local function anchored(name: string, size: Vector3, cframe: CFrame, color: Color3): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Material = Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	return p
end

local function itemLabel(item: GameState.OwnedItem): string
	local def = GameState.itemDef(item.key)
	local name = if def then def.name else item.key
	return if item.mutation ~= Mutations.NONE then `{item.mutation} {name}` else name
end

-- World build ---------------------------------------------------------------------------------

local function buildEggPad(index: number, egg: GameConfig.Egg, parent: Instance)
	local position = eggPadPosition(index)
	local pad = anchored(
		`EggPad{index}`,
		Vector3.new(5, 0.8, 5),
		CFrame.new(position + Vector3.new(0, 0.4, 0)),
		PAD_COLOR
	)
	pad.Material = Enum.Material.Slate
	pad:SetAttribute("EggIndex", index)

	local shell = Instance.new("Part")
	shell.Name = "Egg"
	shell.Shape = Enum.PartType.Ball
	shell.Size = Vector3.new(2.6, 3.2, 2.6)
	shell.Anchored = true
	shell.CanCollide = false
	shell.CanTouch = false
	shell.Material = Enum.Material.SmoothPlastic
	shell.Color = Color3.fromRGB(egg.rgb[1], egg.rgb[2], egg.rgb[3])
	shell.CFrame = CFrame.new(position + Vector3.new(0, 2.6, 0))
	shell.Parent = pad

	-- The server does not act on this prompt's Triggered: the client hears it, reads its own
	-- camera for the aim, and sends the `Fling` intent, which is validated like any remote.
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "FlingPrompt"
	prompt.ActionText = "Fling"
	prompt.ObjectText = `{egg.name} • {Format.abbrev(egg.price)}`
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.GamepadKeyCode = Enum.KeyCode.ButtonX
	prompt.HoldDuration = 0.25
	prompt.MaxActivationDistance = CFG.padDistance - 6
	prompt.RequiresLineOfSight = false
	prompt.Style = Enum.ProximityPromptStyle.Default
	prompt:SetAttribute("EggIndex", index)
	prompt.Parent = shell

	pad.Parent = parent
end

local function buildSign(parent: Instance)
	local post = anchored(
		"Sign",
		Vector3.new(1.2, 9, 1.2),
		-- Off to the side of the three egg pads, so it never hides one.
		CFrame.new(laneToWorld(-2, -(EGG_SPACING * 1.5 + 6), 4.5)),
		Color3.fromRGB(60, 50, 44)
	)
	post.Material = Enum.Material.Wood
	local gui = Instance.new("BillboardGui")
	gui.Name = "AppointmentGui"
	gui.Size = UDim2.fromOffset(260, 56)
	gui.StudsOffsetWorldSpace = Vector3.new(0, 6.5, 0)
	gui.MaxDistance = 180
	gui.LightInfluence = 0
	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(1, 0, 0, 28)
	title.Text = `{GameConfig.theme.appointmentName} in`
	title.TextSize = 18
	title.TextScaled = false
	title.FontFace = Font.fromEnum(Enum.Font.GothamBold)
	title.TextColor3 = Color3.fromRGB(255, 244, 222)
	title.TextStrokeTransparency = 0.5
	title.Parent = gui
	local timer = Instance.new("TextLabel")
	timer.Name = "Timer"
	timer.BackgroundTransparency = 1
	timer.Position = UDim2.fromOffset(0, 28)
	timer.Size = UDim2.new(1, 0, 0, 28)
	timer.Text = "--:--"
	timer.TextSize = 24
	timer.TextScaled = false
	timer.FontFace = Font.fromEnum(Enum.Font.FredokaOne)
	timer.TextColor3 = MOTE_COLOR
	timer.TextStrokeTransparency = 0.4
	timer.Parent = gui
	gui.Parent = post
	post.Parent = parent
end

-- Three floor zones along the valley so it reads as distance bands. Greybox only: silhouettes,
-- palette and Lighting are brief.md TODOs. Nothing happens to a player who walks out here.
local function buildLane(parent: Instance)
	-- Ground under the whole valley: it runs past the baseplate's edge, and without this the
	-- far zones hang over the void (first playtest). Top just below the baseplate's.
	local groundFrom = 40
	local groundTo = CFG.range + LANE_FLOOR_MARGIN + 60
	local groundCentre = laneToWorld((groundFrom + groundTo) / 2, 0, -1.05)
	local ground = anchored(
		"Ground",
		Vector3.new(CFG.halfWidth * 2 + 160, 2, groundTo - groundFrom),
		CFrame.lookAt(groundCentre, groundCentre + LANE_DIR),
		Color3.fromRGB(110, 140, 72)
	)
	ground.Material = Enum.Material.Grass
	ground.Parent = parent
	local to = CFG.range + LANE_FLOOR_MARGIN
	local zoneLength = (to - LANE_FLOOR_FROM) / #ZONE_COLORS
	local width = CFG.halfWidth * 2 + 16
	for index, color in ZONE_COLORS do
		local centre = laneToWorld(LANE_FLOOR_FROM + zoneLength * (index - 0.5), 0, -0.45)
		local floor = anchored(
			`Zone{index}`,
			Vector3.new(width, 1, zoneLength),
			CFrame.lookAt(centre, centre + LANE_DIR),
			color
		)
		floor.Material = Enum.Material.Grass
		floor.Parent = parent
	end
end

local function placeMotePart(index: number)
	local mote = motes[index]
	local ball = moteParts[index]
	if mote and ball then
		ball.CFrame = CFrame.new(laneToWorld(mote.distance, mote.lateral, MOTE_HEIGHT))
	end
end

local function buildMotes(parent: Instance)
	motes = FlingMath.layout(CFG.moteCount, LANE, uniform, MOTE_FROM, 1, true)
	moteParts = {}
	for index in motes do
		local ball = Instance.new("Part")
		ball.Name = `Mote{index}`
		ball.Shape = Enum.PartType.Ball
		ball.Size = Vector3.new(2, 2, 2)
		ball.Anchored = true
		ball.CanCollide = false
		ball.CanTouch = false
		ball.CanQuery = false
		ball.CastShadow = false
		ball.Material = Enum.Material.Neon
		ball.Color = MOTE_COLOR
		ball.Transparency = 0.15
		moteParts[index] = ball
		placeMotePart(index)
		ball.Parent = parent
	end
end

local function buildWorld()
	local existing = Workspace:FindFirstChild("Valley")
	if existing then
		existing:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = "Valley"
	-- Clients read the lane's frame from here to draw the aim line and the flight (never to
	-- decide anything).
	folder:SetAttribute("PadOrigin", Vector3.new(PAD_ORIGIN.X, GROUND_Y, PAD_ORIGIN.Z))
	folder:SetAttribute("LaneDirection", LANE_DIR)
	local padFolder = Instance.new("Folder")
	padFolder.Name = "LaunchPad"
	for index, egg in GameConfig.eggs do
		buildEggPad(index, egg, padFolder)
	end
	buildSign(padFolder)
	padFolder.Parent = folder
	buildLane(folder)
	local moteParent = Instance.new("Folder")
	moteParent.Name = "Motes"
	buildMotes(moteParent)
	moteParent.Parent = folder
	folder.Parent = Workspace
	valley = folder
end

-- Placement -----------------------------------------------------------------------------------

-- In-update: keep-your-best, plus the consolation when the hatch beats nothing. Returns the
-- placement and the cash credited.
local function settleInData(
	data: GameState.Profile,
	player: Player,
	record: Pending
): (IncomeService.BestPlacement, number)
	local placement = IncomeService.placeBestInData(data, player, record.item, nil)
	local consolation = 0
	if placement.kind == "none" then
		consolation = math.floor(record.price * math.clamp(CFG.consolationFraction, 0, 0.99))
		data.Cash = Economy.clampCurrency((data.Cash or 0) + consolation)
	end
	return placement, consolation
end

local function settle(player: Player, record: Pending)
	local d = requireDeps()
	local placement: IncomeService.BestPlacement? = nil
	local consolation = 0
	-- The consolation is credited inside the update, past addCash; tell the currency watch.
	if record.price * CFG.consolationFraction > 1000 then
		d.AntiExploit.expectCurrencyJump(player, 3)
	end
	local saved = d.DataService.update(player, function(raw)
		placement, consolation = settleInData(raw :: GameState.Profile, player, record)
	end)
	local rt = GameState.runtime(player)
	if rt then
		rt.eggInFlight = false
	end
	if not saved or placement == nil then
		d.Log.error(TAG, "hatch could not be settled", {
			userId = player.UserId,
			key = record.item.key,
			price = record.price,
		})
		return
	end
	local placed = placement :: IncomeService.BestPlacement
	local label = itemLabel(record.item)
	IncomeService.afterPlacedBest(player, record.item, placed)
	if consolation > 0 then
		d.Analytics.economy(
			player,
			"Source",
			AnalyticsEvents.Currency.Cash,
			consolation,
			IncomeService.cash(player),
			AnalyticsEvents.Transaction.Gameplay,
			AnalyticsEvents.Sku.ItemBuy,
			nil
		)
	end
	if placed.kind == "slot" then
		Remotes.Toast:FireClient(player, {
			text = `{label} joined your {GameConfig.theme.baseNoun}!`,
			kind = "rarity",
			seconds = 3,
			sound = "place",
		})
	elseif placed.kind == "swap" then
		local old = if placed.displaced then itemLabel(placed.displaced) else "a weaker one"
		Remotes.Toast:FireClient(player, {
			text = if placed.displacedTo == "pocket"
				then `{label} took a slot. {old} moved to your pocket.`
				else `{label} took a slot. {old} was released.`,
			kind = "rarity",
			seconds = 4,
			sound = "place",
		})
	else
		local amount = `{Format.abbrev(consolation)} {GameConfig.theme.currencyName}`
		Remotes.Toast:FireClient(player, {
			text = `{label} couldn't beat your {GameConfig.theme.baseNoun}. Released for {amount}.`,
			kind = "info",
			seconds = 4,
			sound = "coin",
		})
	end
	Mark.ok("hatch", `{record.item.key} {placed.kind}`)
end

-- The fling -----------------------------------------------------------------------------------

local function refuse(player: Player, text: string, kind: string)
	Remotes.Toast:FireClient(player, { text = text, kind = kind, seconds = 3, sound = "error" })
end

-- Everything a paid egg does, with no yield anywhere: the line, the motes on it, the luck, the
-- roll, the pending record and the broadcast. Runs right after a successful spend.
local function launch(
	player: Player,
	eggIndex: number,
	egg: GameConfig.Egg,
	aim: number,
	price: number,
	pool: { FlingMath.PoolEntry<GameConfig.Item> }
)
	local d = requireDeps()
	-- Swept motes are consumed NOW (two flingers can never count the same mote) and each is
	-- replaced at a new spot.
	local landing = FlingMath.landing(1, aim, LANE)
	local swept = FlingMath.swept(landing, motes, LANE)
	local sweptPositions: { Vector3 } = {}
	for _, index in swept do
		local mote = motes[index]
		table.insert(sweptPositions, laneToWorld(mote.distance, mote.lateral, MOTE_HEIGHT))
		motes[index] = FlingMath.mote(LANE, uniform, MOTE_FROM, 1, true)
		placeMotePart(index)
	end

	-- Luck: capped fling luck, doubled once by a Golden charge, times pass/group/live-ops luck,
	-- with a ceiling on the product.
	local golden = goldenReady[player.UserId] == true
	goldenReady[player.UserId] = nil
	local grant = Products.combineGrants(GameConfig.products, d.Monetization.ownedKeys(player))
	local perkLuck = (grant.luckMult or 1) * d.GroupPerk.luck(player) * d.LiveOps.luck()
	local luck = FlingMath.luck(#swept, LUCK)
	if golden then
		luck *= CFG.goldenLuckMult
	end
	luck = math.clamp(luck * math.max(1, perkLuck), 1, CFG.luckHardCap)

	local picked = Rarity.roll(pool, luck, rng)
	local pickedIndex = table.find(pool, picked) or 1
	-- Fling luck is for rarity only: mutations roll at their normal odds (brief.md, Luck).
	local mutation = Mutations.roll(rng, 1)
	local mutationOdds = Mutations.oddsTable(1, true)[mutation] or 1
	local probability = FlingMath.probability(pool, pickedIndex, luck) * mutationOdds
	local def = picked.item
	local record: Pending = { item = GameState.newOwnedItem(def.key, mutation), price = price }
	pending[player] = record

	-- The egg is drawn along the same line the sweep used: from the lane's centre at the pad.
	Remotes.Fling_Result:FireAllClients({
		ownerUserId = player.UserId,
		eggKey = egg.key,
		from = laneToWorld(0, 0, 3),
		to = laneToWorld(landing.distance, landing.lateral, 1.8),
		seconds = CFG.flightSeconds,
		motes = sweptPositions,
		luck = luck,
		golden = golden,
		key = def.key,
		name = def.name,
		rarity = def.rarity,
		mutation = mutation,
		oneIn = Rarity.oneIn(probability),
	})
	d.Log.info(TAG, "flung", {
		userId = player.UserId,
		egg = egg.key,
		eggIndex = eggIndex,
		motes = #swept,
		luck = luck,
		golden = golden,
		key = def.key,
		mutation = mutation,
	})

	task.delay(CFG.flightSeconds, function()
		-- Already settled by the leave hook.
		if pending[player] ~= record then
			return
		end
		if player.Parent == nil then
			-- The leave hook owns a leaver's record; never drop it from here.
			return
		end
		pending[player] = nil
		settle(player, record)
	end)
end

-- `skipPadCheck` is the admin regression drive only (`/pfs fling`); everything else about the
-- fling is the real path. Returns nil on success or the reason it was refused.
local function fling(player: Player, eggIndex: number, aim: number, skipPadCheck: boolean): string?
	local d = requireDeps()
	local egg = GameConfig.eggs[eggIndex]
	local rt = GameState.runtime(player)
	if egg == nil or rt == nil or not d.DataService.isLoaded(player) then
		return "not ready"
	end
	if rt.eggInFlight then
		refuse(player, "Wait for your egg to land first.", "warning")
		return "egg already in flight"
	end
	if
		not skipPadCheck
		and not d.AntiExploit.wasNear(player, eggPadPosition(eggIndex), CFG.padDistance + 6)
	then
		d.AntiExploit.flag(player, "fling:distance", 5)
		return "not at the pad"
	end
	-- The fling's own pool (never SpawnService.rollItem: that multiplies live-ops luck again,
	-- sends luck to mutations and uses the catalog's static flags). Checked BEFORE the sale:
	-- a mis-set band refuses the egg rather than charging for it.
	local pool = FlingMath.pool(
		GameConfig.items,
		Rarity.rank(egg.minRarity),
		Rarity.rank(egg.maxRarity),
		Rarity.rank
	)
	if #pool == 0 then
		d.Log.error(TAG, "egg band has no items", { egg = egg.key })
		refuse(player, `{egg.name} is not available right now.`, "warning")
		return "egg has no items"
	end
	local price = math.floor(egg.price * (1 - d.GroupPerk.discount(player)))
	-- In flight BEFORE the yield in spend: a second Fling in the same frame is ignored, and a
	-- rebirth cannot slip in between the sale and the hatch.
	rt.eggInFlight = true
	if not IncomeService.spend(player, price, AnalyticsEvents.Sku.ItemBuy) then
		rt.eggInFlight = false
		refuse(player, `Need {Format.abbrev(price)} {GameConfig.theme.currencyName}`, "danger")
		return "cannot afford"
	end
	-- Paid. `launch` has no yields, so the pending record exists before anything else can run.
	-- If it throws, the egg is refunded and the flag cleared: a paid egg is never eaten and
	-- the player is never stuck "in flight".
	local okLaunch, err = pcall(function()
		launch(player, eggIndex, egg, aim, price, pool)
	end)
	if not okLaunch then
		pending[player] = nil
		rt.eggInFlight = false
		IncomeService.addCash(player, price, AnalyticsEvents.Sku.ItemBuy)
		d.Log.error(TAG, "launch failed; egg refunded", { egg = egg.key, err = tostring(err) })
		IncomeService.pushState(player)
		return "launch failed"
	end
	d.DataService.update(player, function(raw)
		(raw :: GameState.Profile).Stats.purchases += 1
	end)
	if not rt.firedFunnel.purchase then
		rt.firedFunnel.purchase = true
		d.Analytics.funnel(player, AnalyticsEvents.FunnelStep.FirstPurchase, "FirstPurchase")
		Mark.ok("purchase", `{egg.key} {Format.abbrev(IncomeService.cash(player))}`)
	end
	local landed = pending[player]
	if landed ~= nil then
		local def = GameState.itemDef(landed.item.key)
		if def and Rarity.rank(def.rarity) >= Rarity.rank("Mythic") then
			for _, other in Players:GetPlayers() do
				d.Analytics.custom(
					other,
					AnalyticsEvents.Custom.SecretRolled,
					1,
					{ key = landed.item.key }
				)
			end
		end
	end
	IncomeService.pushState(player)
	return nil
end

-- DataService.beforeRelease: runs inside the leaver's release, before EndSession. A hatch
-- still in the air is banked into this save by the same rule (no render: they are leaving).
local function onBeforeRelease(player: Player)
	local d = requireDeps()
	local record = pending[player]
	goldenReady[player.UserId] = nil
	if record == nil then
		return
	end
	pending[player] = nil
	local saved = d.DataService.update(player, function(raw)
		settleInData(raw :: GameState.Profile, player, record)
	end)
	if saved then
		Mark.ok("leavebank", record.item.key)
	else
		d.Log.error(TAG, "leave bank failed", { userId = player.UserId, key = record.item.key })
	end
end

-- Appointment tick: every player PRESENT gets the charge. It is a flag, so it cannot stack,
-- and it is never granted on join, so rejoining cannot farm it.
function FlingService.goldenNow()
	for _, player in Players:GetPlayers() do
		goldenReady[player.UserId] = true
	end
end

-- Admin regression drive: the real fling for `player`, minus the at-the-pad check. Returns a
-- line for the admin console.
function FlingService.adminFling(player: Player, eggKey: string?): string
	local index = 1
	if eggKey ~= nil then
		local found: number? = nil
		for i, egg in GameConfig.eggs do
			if egg.key == eggKey then
				found = i
			end
		end
		if found == nil then
			return `fling: unknown egg {eggKey}`
		end
		index = found
	end
	local refused = fling(player, index, 0, true)
	return if refused then `fling refused: {refused}` else `flung {GameConfig.eggs[index].key}`
end

-- Lifecycle -----------------------------------------------------------------------------------

function FlingService.Init(dependencies: Deps)
	deps = dependencies
	buildWorld()
	SpawnService.onRestock(FlingService.goldenNow)
	IncomeService.addStateProvider(function(player, state)
		state.goldenReady = goldenReady[player.UserId] == true
		local rt = GameState.runtime(player)
		state.eggInFlight = rt ~= nil and rt.eggInFlight
	end)
end

function FlingService.Start()
	if started then
		return
	end
	started = true
	local d = requireDeps()
	Remotes.Fling:OnServerEvent(function(player: Player, eggIndex: number, aim: number)
		fling(player, eggIndex, aim, false)
	end)
	d.DataService.beforeRelease(function(player: Player)
		onBeforeRelease(player)
	end)
	Players.PlayerRemoving:Connect(function(player: Player)
		-- `pending` is NOT touched here: the leave hook (DataService.beforeRelease) banks it,
		-- and the order of PlayerRemoving handlers is not guaranteed. A leaver whose profile
		-- never loaded cannot have bought an egg.
		goldenReady[player.UserId] = nil
	end)
	task.spawn(function()
		while true do
			task.wait(1)
			local folder = valley
			local pad = if folder then folder:FindFirstChild("LaunchPad") else nil
			local sign = if pad then pad:FindFirstChild("Sign") else nil
			local gui = if sign then sign:FindFirstChild("AppointmentGui") else nil
			local timer = if gui then gui:FindFirstChild("Timer") else nil
			if timer and timer:IsA("TextLabel") then
				timer.Text = Format.clock(Appointment.remainingUntil(SpawnService.restockEndsAt()))
			end
		end
	end)
	d.Log.info(TAG, "started", { eggs = #GameConfig.eggs, motes = #motes })
end

return FlingService
