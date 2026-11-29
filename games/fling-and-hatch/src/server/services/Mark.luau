--!strict
-- Mark: `[PFS-MARK] <step> <ok|fail> <detail>` lines the Studio MCP regression recipe greps
-- (.claude/skills/pfs-roblox-studio/SKILL.md §3). Plain `print` on purpose: the playtester reads
-- `get_console_output`, and Log's prefix would hide the marker from its grep.

local Mark = {}

local seen: { [string]: boolean } = {}

function Mark.print(step: string, status: string, detail: string?)
	print(`[PFS-MARK] {step} {status}{if detail ~= nil then " " .. detail else ""}`)
end

function Mark.ok(step: string, detail: string?)
	Mark.print(step, "ok", detail)
end

function Mark.fail(step: string, detail: string?)
	Mark.print(step, "fail", detail)
end

-- Prints at most once per `key` per server (first-purchase style milestones).
function Mark.once(key: string, step: string, detail: string?)
	if seen[key] then
		return
	end
	seen[key] = true
	Mark.ok(step, detail)
end

return Mark
