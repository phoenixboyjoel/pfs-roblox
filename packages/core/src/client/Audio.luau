--!strict
-- Audio: `Audio.play(key, props?)` from the game's AudioConfig. Keys map to asset ids that must
-- have a row in assets/ledger.csv; a missing key logs once and plays nothing, so a half-wired
-- prototype is silent rather than broken.
--
--   Audio.load({ click = { id = 1234, volume = 0.6 }, coin = { id = 5678, pitchJitter = 0.1 } })
--   Audio.play("coin")                         -- 2D, in SoundService
--   Audio.play("coin", { parent = part })      -- 3D, parented to a part
--   Audio.playMusic("theme", 1.5)              -- cross-fades the music channel
--   Audio.setChannelVolume("sfx", 0.5)
--
-- Config keys (Config.get("audio.*")): masterVolume, sfxVolume, musicVolume. Pools Sound
-- instances per key so a rapid-fire SFX (coins) never allocates per play; same-key plays are
-- throttled to `maxPerSecond` (default 12) to keep the mix and the client CPU sane.

local SoundService = game:GetService("SoundService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.PFS.Shared
local Log = require(Shared.Log)
local Config = require(Shared.Config)

local Audio = {}

local TAG = "Audio"
local DEFAULT_MAX_PER_SECOND = 12
local POOL_SIZE = 4

export type Channel = "sfx" | "music" | "ui"

export type SoundDef = {
	id: number | string, -- numeric asset id or full "rbxassetid://..." string
	volume: number?, -- 0..1, default 0.5
	pitch: number?, -- PlaybackSpeed, default 1
	pitchJitter: number?, -- +/- random PlaybackSpeed, default 0
	channel: Channel?, -- default "sfx"
	looped: boolean?,
	maxPerSecond: number?,
	rollOffMax: number?, -- 3D max distance, default 80
}

export type PlayProps = {
	parent: Instance?, -- make the sound 3D by parenting it here
	volume: number?,
	pitch: number?,
	position: Vector3?, -- 3D at a point (creates a temporary attachment)
}

type Pool = { sounds: { Sound }, next: number, lastPlays: { number } }

local defs: { [string]: SoundDef } = {}
local pools: { [string]: Pool } = {}
local channelVolume: { sfx: number, music: number, ui: number } = { sfx = 1, music = 1, ui = 1 }
local masterVolume = 1
local warned: { [string]: boolean } = {}
local music: Sound? = nil
local musicKey: string? = nil
local folder: Folder? = nil

local function assetUrl(id: number | string): string
	if typeof(id) == "number" then
		return `rbxassetid://{id}`
	end
	local s = id :: string
	if string.find(s, "^rbxasset") then
		return s
	end
	return `rbxassetid://{s}`
end

local function getFolder(): Folder
	if folder then
		return folder
	end
	local created = Instance.new("Folder")
	created.Name = "PFSAudio"
	created.Parent = SoundService
	folder = created
	return created
end

local function warnOnce(key: string, message: string)
	if warned[key] then
		return
	end
	warned[key] = true
	Log.warn(TAG, message, { key = key })
end

local function effectiveVolume(def: SoundDef, override: number?): number
	local base = override or def.volume or 0.5
	local channel: Channel = def.channel or "sfx"
	return math.clamp(base * (channelVolume[channel] or 1) * masterVolume, 0, 1)
end

local function buildSound(key: string, def: SoundDef): Sound
	local sound = Instance.new("Sound")
	sound.Name = key
	sound.SoundId = assetUrl(def.id)
	sound.Volume = effectiveVolume(def)
	sound.PlaybackSpeed = def.pitch or 1
	sound.Looped = def.looped == true
	sound.RollOffMaxDistance = def.rollOffMax or 80
	sound.RollOffMode = Enum.RollOffMode.InverseTapered
	return sound
end

local function getPool(key: string, def: SoundDef): Pool
	local existing = pools[key]
	if existing then
		return existing
	end
	local sounds = {}
	for _ = 1, POOL_SIZE do
		local sound = buildSound(key, def)
		sound.Parent = getFolder()
		table.insert(sounds, sound)
	end
	local pool: Pool = { sounds = sounds, next = 1, lastPlays = {} }
	pools[key] = pool
	return pool
end

local function throttled(pool: Pool, maxPerSecond: number): boolean
	local now = os.clock()
	local plays = pool.lastPlays
	while #plays > 0 and now - plays[1] > 1 do
		table.remove(plays, 1)
	end
	if #plays >= maxPerSecond then
		return true
	end
	table.insert(plays, now)
	return false
end

-- Replaces the sound table. Call from the client Bootstrap with the game's AudioConfig.
function Audio.load(config: { [string]: SoundDef })
	defs = {}
	for key, def in config do
		if typeof(def) == "table" and def.id ~= nil then
			defs[key] = def
		else
			Log.warn(TAG, "invalid sound def", { key = key })
		end
	end
	for _, pool in pools do
		for _, sound in pool.sounds do
			sound:Destroy()
		end
	end
	pools = {}
	masterVolume = Config.getNumber("audio.masterVolume", 1)
	channelVolume.sfx = Config.getNumber("audio.sfxVolume", 1)
	channelVolume.ui = Config.getNumber("audio.sfxVolume", 1)
	channelVolume.music = Config.getNumber("audio.musicVolume", 0.5)
end

function Audio.has(key: string): boolean
	return defs[key] ~= nil
end

-- Plays a one-shot. Returns the Sound that is playing (nil when unknown key or throttled).
function Audio.play(key: string, props: PlayProps?): Sound?
	local def = defs[key]
	if not def then
		warnOnce(key, "unknown sound key")
		return nil
	end
	local p: PlayProps = props or {}
	local pool = getPool(key, def)
	if throttled(pool, def.maxPerSecond or DEFAULT_MAX_PER_SECOND) then
		return nil
	end

	local sound: Sound
	if p.parent or p.position then
		-- 3D: clone from the pool template so the pooled instance stays 2D.
		sound = pool.sounds[1]:Clone()
		if p.position then
			local attachment = Instance.new("Attachment")
			attachment.WorldPosition = p.position
			attachment.Parent = workspace.Terrain
			sound.Parent = attachment
			sound.Ended:Once(function()
				attachment:Destroy()
			end)
		else
			sound.Parent = p.parent
			sound.Ended:Once(function()
				sound:Destroy()
			end)
		end
	else
		sound = pool.sounds[pool.next]
		pool.next = (pool.next % #pool.sounds) + 1
		if sound.IsPlaying then
			sound:Stop()
		end
	end

	sound.Volume = effectiveVolume(def, p.volume)
	local pitch = p.pitch or def.pitch or 1
	local jitter = def.pitchJitter or 0
	if jitter > 0 then
		pitch += (math.random() * 2 - 1) * jitter
	end
	sound.PlaybackSpeed = math.max(0.05, pitch)
	sound.TimePosition = 0
	sound:Play()
	return sound
end

-- Stops every pooled instance of a key (looping ambiences).
function Audio.stop(key: string)
	local pool = pools[key]
	if not pool then
		return
	end
	for _, sound in pool.sounds do
		sound:Stop()
	end
end

-- Cross-fades the single music channel to `key` over `fadeSeconds` (default 1). Passing nil
-- fades out. Re-playing the current key is a no-op so scene changes do not restart the track.
function Audio.playMusic(key: string?, fadeSeconds: number?)
	local fade = fadeSeconds or 1
	if key == musicKey and music and music.IsPlaying then
		return
	end
	local old = music
	if old then
		music = nil
		musicKey = nil
		local tween = TweenService:Create(old, TweenInfo.new(fade), { Volume = 0 })
		tween.Completed:Once(function()
			old:Destroy()
		end)
		tween:Play()
	end
	if not key then
		return
	end
	local def = defs[key]
	if not def then
		warnOnce(key, "unknown music key")
		return
	end
	local sound = buildSound(key, def)
	sound.Looped = if def.looped == nil then true else def.looped
	sound.Volume = 0
	sound.Parent = getFolder()
	sound:Play()
	TweenService:Create(sound, TweenInfo.new(fade), { Volume = effectiveVolume(def) }):Play()
	music = sound
	musicKey = key
end

function Audio.currentMusic(): string?
	return musicKey
end

function Audio.setMasterVolume(volume: number)
	masterVolume = math.clamp(volume, 0, 1)
	Audio.refreshVolumes()
end

function Audio.setChannelVolume(channel: Channel, volume: number)
	channelVolume[channel] = math.clamp(volume, 0, 1)
	Audio.refreshVolumes()
end

-- Re-applies channel/master volume to every pooled sound and the music track (settings menu).
function Audio.refreshVolumes()
	for key, pool in pools do
		local def = defs[key]
		if def then
			for _, sound in pool.sounds do
				sound.Volume = effectiveVolume(def)
			end
		end
	end
	if music and musicKey then
		local def = defs[musicKey]
		if def then
			music.Volume = effectiveVolume(def)
		end
	end
end

-- Pre-creates pools for the listed keys so the first play has no allocation hitch.
function Audio.preload(keys: { string })
	for _, key in keys do
		local def = defs[key]
		if def then
			getPool(key, def)
		else
			warnOnce(key, "preload: unknown sound key")
		end
	end
end

return Audio
