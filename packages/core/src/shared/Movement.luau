--!strict
-- Movement: pure position-history math for the server's speed / teleport checks. No Roblox
-- types (samples are plain numbers) so it is Lune-testable; AntiExploit and TheftService feed it
-- `HumanoidRootPart.Position` samples taken on the server at ~10 Hz.
--
-- Speed is measured as horizontal PATH speed over the whole ring (sum of segment lengths /
-- time span). That is robust to replication bursts (positions bunch up but the path length is
-- unchanged) and still catches "teleport there and back" (both legs add to the path). Y is
-- ignored so falling never counts as speeding.
--
-- Replication stalls (verification 2026-11-01, P0-1 #3): during a stall the server keeps seeing
-- the last replicated position, so the oldest sample of a window can carry a stale position
-- with a fresh timestamp and the catch-up looks like a burst. `push` stamps each sample with
-- `since`, the time its (horizontal) position was first seen; `pathSpeed` starts the window at
-- the first sample's `since`, but never more than `STALL_ALLOWANCE` seconds earlier than that
-- sample. A cheater who fakes stalls (stand still, then jump) therefore gains at most about
-- maxSpeed × STALL_ALLOWANCE of path per window, i.e. roughly legal average speed.
-- `sustainedExceeded` additionally requires `REQUIRED_WINDOWS` consecutive over-limit windows.

local Movement = {}

export type Sample = { x: number, y: number, z: number, t: number, since: number? }
export type Point = { x: number, y: number, z: number }

-- Default minimum span (seconds) before a ring is judged; fewer than ~3 samples at 10 Hz is noise.
Movement.MIN_SPAN = 0.2
-- Horizontal studs under which two consecutive samples count as "the same position".
Movement.STALL_EPSILON = 0.05
-- Longest replication stall (seconds) that is credited back to a window.
Movement.STALL_ALLOWANCE = 1.0
-- Consecutive judged over-limit windows needed before `sustainedExceeded` trips.
Movement.REQUIRED_WINDOWS = 2

local function horizontal(a: Point, b: Point): number
	local dx, dz = b.x - a.x, b.z - a.z
	return math.sqrt(dx * dx + dz * dz)
end

-- Appends `sample` and drops the oldest entries beyond `cap`. Mutates and returns `ring`.
-- Sets `sample.since` (see header) unless the caller already set it.
function Movement.push(ring: { Sample }, sample: Sample, cap: number): { Sample }
	if sample.since == nil then
		local prev = ring[#ring]
		if prev ~= nil and horizontal(prev, sample) <= Movement.STALL_EPSILON then
			sample.since = prev.since or prev.t
		else
			sample.since = sample.t
		end
	end
	table.insert(ring, sample)
	while #ring > math.max(1, cap) do
		table.remove(ring, 1)
	end
	return ring
end

-- Horizontal path length / span over the ring. Returns (speed, span); speed 0 when span <= 0.
-- `span` is the raw sample span (used for the MIN_SPAN gate); the speed divides by the span
-- extended back to the first sample's `since`, capped at `stallAllowance` (default
-- STALL_ALLOWANCE) seconds.
function Movement.pathSpeed(samples: { Sample }, stallAllowance: number?): (number, number)
	local n = #samples
	if n < 2 then
		return 0, 0
	end
	local length = 0
	for i = 2, n do
		length += horizontal(samples[i - 1], samples[i])
	end
	local first = samples[1]
	local span = samples[n].t - first.t
	if span <= 0 then
		return 0, 0
	end
	local allowance = math.max(0, stallAllowance or Movement.STALL_ALLOWANCE)
	local since = first.since or first.t
	local start = math.max(math.min(since, first.t), first.t - allowance)
	return length / (samples[n].t - start), span
end

-- True when the ring's path speed exceeds `maxSpeed` (studs/s). Rings shorter than `minSpan`
-- seconds (default MIN_SPAN) are never judged. Also returns the measured speed.
function Movement.speedExceeded(
	samples: { Sample },
	maxSpeed: number,
	minSpan: number?
): (boolean, number)
	local speed, span = Movement.pathSpeed(samples)
	if span < (minSpan or Movement.MIN_SPAN) then
		return false, speed
	end
	return speed > maxSpeed, speed
end

-- Stall- and lag-tolerant judge for 10 Hz rings. `streak` is the caller's count of consecutive
-- over-limit windows (start at 0). Windows shorter than `minSpan` are not judged and keep the
-- streak; a judged window under the limit resets it. Returns (tripped, newStreak, speed);
-- tripped once the streak reaches `required` (default REQUIRED_WINDOWS).
function Movement.sustainedExceeded(
	samples: { Sample },
	maxSpeed: number,
	streak: number,
	required: number?,
	minSpan: number?
): (boolean, number, number)
	local speed, span = Movement.pathSpeed(samples)
	if span < (minSpan or Movement.MIN_SPAN) then
		return false, streak, speed
	end
	local nextStreak = if speed > maxSpeed then streak + 1 else 0
	return nextStreak >= (required or Movement.REQUIRED_WINDOWS), nextStreak, speed
end

-- Minimum-travel-time check: true when a body moving at most `maxSpeed` studs/s could cover the
-- straight-line horizontal distance from `from` to `to` in `elapsed` seconds, allowing `slack`
-- studs (prompt radii). Independent of when samples happened to be taken (P0-1 #1).
function Movement.reachable(
	from: Point,
	to: Point,
	elapsed: number,
	maxSpeed: number,
	slack: number
): boolean
	return horizontal(from, to) - slack <= maxSpeed * math.max(0, elapsed)
end

-- Touch test with a horizontal radius and a separate vertical allowance, so a carrier hovering
-- a few studs above the owner still counts as touched (P0-1 #2).
function Movement.touching(a: Point, b: Point, radiusXZ: number, maxDy: number): boolean
	return horizontal(a, b) <= radiusXZ and math.abs(a.y - b.y) <= maxDy
end

-- Hover tracker. `height` is studs above the ground below the body; `aboveSince` is the time it
-- first went above `maxHeight` (nil when it is not above). Returns (tripped, newAboveSince):
-- tripped once it has stayed above for more than `maxSeconds`.
function Movement.hoverCheck(
	aboveSince: number?,
	height: number,
	now: number,
	maxHeight: number,
	maxSeconds: number
): (boolean, number?)
	if height <= maxHeight then
		return false, nil
	end
	local since = aboveSince or now
	return now - since > maxSeconds, since
end

-- True when every sample taken in the last `window` seconds (relative to `now`) was within
-- reach of `target`: distance <= radius + maxSpeed * age. The slack lets a player who walked
-- up and pressed the prompt pass, while "teleport to the pad, fire, teleport back" fails
-- because the sample from 0.1 s earlier was far away. `current` (the position right now) is
-- always checked against the bare radius. Samples outside the window are ignored; with no
-- samples in the window only `current` decides.
function Movement.withinHistory(
	samples: { Sample },
	now: number,
	current: Sample?,
	target: { x: number, y: number, z: number },
	radius: number,
	maxSpeed: number,
	window: number
): boolean
	local function dist(s: Sample): number
		local dx, dy, dz = s.x - target.x, s.y - target.y, s.z - target.z
		return math.sqrt(dx * dx + dy * dy + dz * dz)
	end
	if current ~= nil and dist(current) > radius then
		return false
	end
	for i = #samples, 1, -1 do
		local s = samples[i]
		local age = now - s.t
		if age > window then
			break
		end
		if dist(s) > radius + maxSpeed * math.max(0, age) then
			return false
		end
	end
	return true
end

return Movement
