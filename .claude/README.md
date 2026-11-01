# .claude/ — Claude Code project configuration

`settings.json` is strict JSON and cannot hold comments. The notes that would be comments live here.

## Permission rules

- `allow` covers the repo's read-only and check commands (`rbx_check`, `lune run`, `rojo`, `stylua`,
  `selene`, `luau-lsp`, `python scripts/*`, `git status|diff|log|branch|add|commit`). Allow rules in a
  committed project file take effect only after the folder is trusted in Claude Code.
- `deny` blocks destructive shell (`rm -rf`, force push, hard reset, `git clean`), secrets
  (`.env`, `.secrets/`, `*.key`), edits to the vendored ProfileStore, and the Studio MCP tools
  that insert or generate assets. Reads inside the working directory need no allow rule.
- `ask` prompts for `git push`, Open Cloud `publish`/`settings`, and `multi_edit` (code on disk is
  the source of truth; a Studio-side script edit must be deliberate and mirrored to disk).
- Deny beats ask beats allow; a narrower allow never carves an exception out of a deny.

## Studio MCP tool names — CONFIRM AFTER INSTALL

The official plugin (`/plugin` → search "Roblox Studio") registers its MCP server as
`plugin:roblox-studio:windows` (or `:macos`). Claude Code exposes plugin-bundled MCP tools as
`mcp__plugin_<plugin>_<server>__<tool>`, so the real tool names are expected to look like
`mcp__plugin_roblox-studio_windows__insert_asset`. `settings.json` therefore lists each denied tool
twice: the literal `mcp__roblox-studio__<tool>` form the playbook names, and a glob
`mcp__*__<tool>` that matches whatever server prefix the plugin actually uses.

After installing the plugin, run `/mcp` (or `claude mcp list`) and check the exact names. If the
server name differs, replace the `mcp__roblox-studio__*` entries; keep the globs. Deny/ask rules
accept globs in the tool-name position; allow rules do not (they need a literal `mcp__<server>__`
prefix), which is why no MCP allow rules are listed.

Denied asset tools (playbook A-2): `insert_asset`, `upload_image`, `generate_mesh`,
`generate_material`, `generate_procedural_model`, `generate_texture`, `segment_mesh`. A task that
needs one of them says so explicitly; the agent then uses `/permissions` for that session only and
writes a ledger row for every asset inserted. Do not add them to `allow` in this file.

## PostToolUse hook (stylua + selene on every edited `.luau`)

The hook reads the tool payload from stdin (Claude Code sends JSON; there is no env var carrying the
file path), extracts `tool_input.file_path` with `jq` or a `sed` fallback, normalises Windows
backslashes, and runs `stylua <file>` then `selene --no-summary <file>` only for `*.luau` files.
Files under `tests/`, `scripts/` and `vendor/` get stylua only (selene configs differ there).

- Exit 0 when the file is not Luau, the file is missing, or stylua/selene are not on PATH, so a
  fresh machine without `rokit install` still works. Exit 2 on a lint failure so the message reaches
  Claude as feedback.
- Shell-form hooks run under `sh -c` on macOS/Linux and Git Bash on Windows (PowerShell only when
  Git Bash is absent). The command is written for Git Bash; install Git for Windows on artemis
  before relying on it. Nothing in it needs `jq` on Windows.
- The repo-wide check (`bash scripts/rbx_check.sh`) is still required before commit; the hook is a
  fast local guard, not the gate.

## env

`ROJO_PROJECT=packages/core/default.project.json` is the project file luau-lsp and `rojo sourcemap`
use for core-only work. Per-game work passes the game's own project file explicitly.
