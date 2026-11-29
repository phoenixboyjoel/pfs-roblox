--!strict
-- FigureRevealController: the payoff beat. On `Assembly_Event`
--   "mounted"   (own)      a short tint on the part that just went onto the mannequin;
--   "completed" (anyone)   a tier-colored tint and particle burst on the figure at its pedestal;
--   "completed" (own)      plus a banner: tier, figure name, income.
-- Photosensitivity rules (ARCHITECTURE §4): MAX_FLASHES_PER_SECOND = 2, never white, never
-- full-screen. Reduced motion keeps the banner (without the pop) and the sound, and drops the
-- particles and the fading tint.

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.PFS.Shared
local Trove = require(Shared.Trove)
local Format = require(Shared.Format)
local ClientNet = require(ReplicatedStorage.PFS.Client.ClientNet)
local Theme = require(ReplicatedStorage.PFS.UI.Theme)
local Responsive = require(ReplicatedStorage.PFS.UI.Responsive)

local GameConfig = require(ReplicatedStorage.Game.Shared.GameConfig)

local FigureRevealController = {}

-- VFX budget (ARCHITECTURE §4 requires this declaration in every VFX module).
local MAX_FLASHES_PER_SECOND = 2
local PARTICLES: { [string]: number } = { Perfect = 30, Duo = 12, Mashup = 5 }
local BANNER_SECONDS = 2.6

-- TODO(joel): placeholder copy for the banner's tier line.
local TIER_TEXT: { [string]: string } = { Perfect = "PERFECT!", Duo = "DUO!", Mashup = "MASHUP!" }

local trove = Trove.new()
local flashTimes: { number } = {}
local banner: Frame? = nil
local bannerScale: UIScale? = nil
local tierLabel: TextLabel? = nil
local nameLabel: TextLabel? = nil
local incomeLabel: TextLabel? = nil
local bannerToken = 0

local function tierColor(tier: string): Color3
	if tier == "Perfect" then
		return Theme.palette.warning
	elseif tier == "Duo" then
		-- A clear blue, not silver: a near-white tint is too close to a white flash.
		return Color3.fromRGB(120, 180, 240)
	end
	return Theme.palette.accent
end

local function flashAllowed(): boolean
	local now = os.clock()
	while #flashTimes > 0 and now - flashTimes[1] > 1 do
		table.remove(flashTimes, 1)
	end
	if #flashTimes >= MAX_FLASHES_PER_SECOND then
		return false
	end
	table.insert(flashTimes, now)
	return true
end

local function burst(position: Vector3, color: Color3, count: number)
	if Theme.reducedMotion() then
		return
	end
	local attachment = Instance.new("Attachment")
	attachment.WorldPosition = position
	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	emitter.Color = ColorSequence.new(color)
	emitter.LightEmission = 0.5
	emitter.Size =
		NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.7), NumberSequenceKeypoint.new(1, 0) })
	emitter.Transparency =
		NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.2), NumberSequenceKeypoint.new(1, 1) })
	emitter.Lifetime = NumberRange.new(0.6, 1)
	emitter.Speed = NumberRange.new(7, 12)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Rate = 0
	emitter.Enabled = false
	emitter.Parent = attachment
	attachment.Parent = Workspace.Terrain
	emitter:Emit(count)
	task.delay(1.4, function()
		attachment:Destroy()
	end)
end

local function tint(model: Model, color: Color3, seconds: number)
	local h = Instance.new("Highlight")
	h.FillColor = color
	h.OutlineColor = color
	h.FillTransparency = if Theme.reducedMotion() then 0.75 else 0.45
	h.OutlineTransparency = 0
	h.DepthMode = Enum.HighlightDepthMode.Occluded
	h.Adornee = model
	h.Parent = model
	if not Theme.reducedMotion() then
		Theme.tween(h, TweenInfo.new(seconds, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			FillTransparency = 1,
			OutlineTransparency = 1,
		})
	end
	task.delay(seconds, function()
		h:Destroy()
	end)
end

local function plotOf(plotIndex: number): Instance?
	local plots = Workspace:FindFirstChild("Plots")
	return if plots then plots:FindFirstChild(`Plot{plotIndex}`) else nil
end

-- The finished figure on pedestal `plotSlot`; it can arrive a frame after the event.
local function findFigure(plotIndex: number, plotSlot: number): Model?
	local plot = plotOf(plotIndex)
	local slots = if plot then plot:FindFirstChild("Slots") else nil
	local pad = if slots then slots:FindFirstChild(`Slot{plotSlot}`) else nil
	if pad == nil then
		return nil
	end
	for _ = 1, 10 do
		local model = pad:FindFirstChildOfClass("Model")
		if model then
			return model
		end
		task.wait(0.05)
	end
	return nil
end

local function findMounted(plotIndex: number, slot: string): Model?
	local plot = plotOf(plotIndex)
	local mannequin = if plot then plot:FindFirstChild("Mannequin") else nil
	local parts = if mannequin then mannequin:FindFirstChild("Parts") else nil
	if parts == nil then
		return nil
	end
	for _ = 1, 10 do
		for _, child in parts:GetChildren() do
			if child:IsA("Model") and child:GetAttribute("MannequinSlot") == slot then
				return child
			end
		end
		task.wait(0.05)
	end
	return nil
end

local function showBanner(tier: string, name: string, income: number, mult: number)
	local frame, scale = banner, bannerScale
	local tierText, nameText, incomeText = tierLabel, nameLabel, incomeLabel
	if frame == nil or scale == nil or tierText == nil or nameText == nil or incomeText == nil then
		return
	end
	bannerToken += 1
	local token = bannerToken
	local color = tierColor(tier)
	tierText.Text = if mult > 1
		then `{TIER_TEXT[tier] or string.upper(tier)} x{mult}`
		else (TIER_TEXT[tier] or string.upper(tier))
	tierText.TextColor3 = color
	nameText.Text = name
	incomeText.Text = `+{Format.abbrev(income)}/s {GameConfig.theme.currencyName}`
	frame.Visible = true
	if Theme.reducedMotion() then
		scale.Scale = 1
	else
		scale.Scale = 0.7
		Theme.tween(scale, Theme.tweens.pop, { Scale = 1 })
	end
	task.delay(BANNER_SECONDS, function()
		-- A newer banner owns the frame now; leave it alone.
		if bannerToken == token and frame.Parent ~= nil then
			frame.Visible = false
		end
	end)
end

local function onEvent(payload: any)
	if typeof(payload) ~= "table" or typeof(payload.kind) ~= "string" then
		return
	end
	local plotIndex = if typeof(payload.plotIndex) == "number" then payload.plotIndex else 0
	local own = payload.userId == Players.LocalPlayer.UserId
	local rarity = if typeof(payload.rarity) == "string" then payload.rarity else "Common"

	if payload.kind == "mounted" then
		if own and typeof(payload.slot) == "string" then
			local slot: string = payload.slot
			task.spawn(function()
				local model = findMounted(plotIndex, slot)
				if model and flashAllowed() then
					tint(model, Theme.rarityColor(rarity), 0.7)
				end
			end)
		end
		return
	end
	if payload.kind ~= "completed" then
		return
	end

	local tier = if typeof(payload.tier) == "string" then payload.tier else "Mashup"
	local color = tierColor(tier)
	local plotSlot = if typeof(payload.plotSlot) == "number" then payload.plotSlot else 0
	if plotSlot > 0 then
		task.spawn(function()
			local model = findFigure(plotIndex, plotSlot)
			if model == nil then
				return
			end
			if flashAllowed() then
				tint(model, color, if tier == "Perfect" then 2.4 else 1.2)
			end
			burst(model:GetPivot().Position + Vector3.new(0, 2, 0), color, PARTICLES[tier] or 5)
		end)
	end
	if own then
		Theme.playSound(if tier == "Perfect" then "reveal_legendary" else "reveal_rare")
		showBanner(
			tier,
			if typeof(payload.name) == "string" then payload.name else "",
			if typeof(payload.income) == "number" then payload.income else 0,
			if typeof(payload.mult) == "number" then payload.mult else 1
		)
	end
end

local function build()
	local screen = Theme.screenGui("PFS_FigureReveal", "panels")
	local frame = Instance.new("Frame")
	frame.Name = "Banner"
	frame.AnchorPoint = Vector2.new(0.5, 0)
	-- Below the mannequin panel (top left) on every screen, and never wider than a phone.
	frame.Position = UDim2.fromScale(0.5, 0.36)
	frame.Size = UDim2.fromScale(0.9, 0)
	frame.AutomaticSize = Enum.AutomaticSize.Y
	local widthLimit = Instance.new("UISizeConstraint")
	widthLimit.MaxSize = Vector2.new(Responsive.scale(380), math.huge)
	widthLimit.Parent = frame
	frame.ClipsDescendants = true
	frame.Visible = false
	frame.ZIndex = Theme.layers.panels
	Theme.apply(frame, { radius = "lg", raised = true, stroke = Theme.palette.strokeStrong })
	Theme.padding(frame, "md")

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Vertical
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, Theme.spacing.xs)
	layout.Parent = frame

	local function line(order: number, size: number, font: Font, color: Color3): TextLabel
		local label = Theme.label("", size, font, color)
		label.LayoutOrder = order
		label.Size = UDim2.new(1, 0, 0, size + 8)
		label.AutomaticSize = Enum.AutomaticSize.None
		label.TextXAlignment = Enum.TextXAlignment.Center
		label.ZIndex = Theme.layers.panels + 1
		label.Parent = frame
		return label
	end
	tierLabel = line(1, Responsive.textSize("xl"), Theme.fonts.display, Theme.palette.warning)
	local name = line(2, Responsive.textSize("lg"), Theme.fonts.bodyBold, Theme.palette.text)
	-- Figure names run to three words ("Floating Astronaut Bramble"): shrink to fit rather than
	-- truncate, down to the body-text floor.
	name.TextScaled = true
	name.TextTruncate = Enum.TextTruncate.None
	local nameLimit = Instance.new("UITextSizeConstraint")
	nameLimit.MaxTextSize = Responsive.textSize("lg")
	nameLimit.MinTextSize = Responsive.textSize("xs")
	nameLimit.Parent = name
	nameLabel = name
	incomeLabel = line(3, Responsive.textSize("md"), Theme.fonts.body, Theme.palette.currency)

	local scale = Instance.new("UIScale")
	scale.Parent = frame
	bannerScale = scale
	banner = frame
	frame.Parent = screen
	screen.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	trove:Add(screen)
end

function FigureRevealController.Init()
	build()
end

function FigureRevealController.Start()
	trove:Add(ClientNet.event("Assembly_Event"):OnClientEvent(onEvent))
end

return FigureRevealController
