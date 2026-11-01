--!strict
-- Movement: pure position-history math for the server's speed / teleport checks. No Roblox
-- types (samples are plain numbers) so it is Lune-testable; AntiExploit and TheftService feed it
-- `HumanoidRootPart.Position` samples taken on the server at ~10 Hz.
--
-- Speed is measured as horizontal PATH speed over the whole ring (sum of segment lengths /
-- time span). That is robust to replication bursts (positions bunch up but the path length is
-- unchanged) and still catches "teleport there and back" (both legs add to the path). Y is
-- ignored so falling never counts as speeding.

local Movement = {}

export type Sample = { x: number, y: number, z: number, t: number }

-- Default minimum span (seconds) before a ring is judged; fewer than ~3 samples at 10 Hz is noise.
Movement.MIN_SPAN = 0.2

-- Appends `sample` and drops the oldest entries beyond `cap`. Mutates and returns `ring`.
function Movement.push(ring: { Sample }, sample: Sample, cap: number): { Sample }
	table.insert(ring, sample)
	while #ring > math.max(1, cap) do
		table.remove(ring, 1)
	end
	return ring
end

-- Horizontal path length / span over the ring. Returns (speed, span); speed 0 when span <= 0.
function Movement.pathSpeed(samples: { Sample }): (number, number)
	local n = #samples
	if n < 2 then
		return 0, 0
	end
	local length = 0
	for i = 2, n do
		local a, b = samples[i - 1], samples[i]
		local dx, dz = b.x - a.x, b.z - a.z
		length += math.sqrt(dx * dx + dz * dz)
	end
	local span = samples[n].t - samples[1].t
	if span <= 0 then
		return 0, 0
	end
	return length / span, span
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
