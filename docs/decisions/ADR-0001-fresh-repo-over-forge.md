# ADR-0001 — Fresh monorepo, import pieces; Forge becomes a read-only archive

Date: 2026-11-01 · Status: accepted · Source: Phase 0 decision record (D-1, D-2, A-13…A-18)

## Context

Phoenix Feather had four prior Roblox efforts on artemis: the Forge (a Python orchestrator that
generated tycoon/simulator/obby games from preset skeletons), Launch a Lucky Block (LALB, a
Rojo-managed simulator with 31 services, never made public), Steal a Senpai (11 SKU IDs, no place
file on disk) and Capture Clash (a Skibidi-themed creature game). The live baseline on
2026-11-01 was zero: no public visits, no revenue, no PFS group.

The Forge, the only reusable build system, was: dormant since 2026-05-13, path-broken since the
July machine migration, not under git, built on the community `rbx-studio-mcp.exe` bridge that
Roblox superseded with the built-in Studio MCP and the official Claude Code plugin, pinned to
rojo 7.4.4 / selene 0.27.1 / stylua 2.0.2 with no luau-lsp, Lune or wally, had zero Open Cloud
integration, used a `_G` service registry and untyped `Net.GetRemote` remotes that conflict with
ProfileStore session locking and schema-validated remotes, and two of its three "shipped" themes
(Skibidi Domination, Throw a Lucky Block for Brainrots) were A-6 IP hazards. Its multi-agent
orchestration (researcher → director → workers → integrator → reviewer → polisher) duplicated what
Claude Code now provides natively as subagents, skills and hooks.

The playbook's modified thesis ("pump out prototypes, publish few, live-op one") needs a shared
internal package that makes a 1–3-day prototype cheap, a pinned toolchain that runs a full check in
seconds, and a Studio integration that survives Roblox's tool renames.

## Decision

1. Create `C:\PFS\projects\pfs-roblox` as a new git repository from commit 1 (D-2). The Forge,
   LALB, Steal a Senpai and Capture Clash are copied read-only into `_import/` (gitignored) and
   are never built from again.
2. Import by rewrite, not by copy: DataService → ProfileStore wrapper; AdminService, Analytics
   wrapper, RateLimiter, PolicyService gating, Lune `.rbxl` splitter and Open Cloud upload script
   from LALB; AntiExploit, Quest and Code-cap services from Steal a Senpai; the anti-grief design
   (newbie aura, underdog shield, theft cap, vault) and the neon/lag/UI-clipping lessons from
   Capture Clash; preset skeleton services (rewired without `_G`), `gameplay_audit.py` checks into
   `rbx_check`, the rubric and bug write-ups into the studio skill, and the researcher/director
   anti-slop sections plus the polisher launch package into the `trend-prototype` skill from the
   Forge.
3. Toolchain pinned inside the repo's `rokit.toml` only (A-15): Rojo 7.7.1, luau-lsp 1.70.1,
   selene 0.32.0, StyLua 2.6.0, Lune 0.10.5, wally 0.3.2. No changes to global PATH, the stale
   Cursor entry, the OneDrive rojo copy or the Studio registry pointer.
4. Studio integration is the built-in `StudioMCP.exe` via the official `Roblox/roblox-studio-agent-plugin`
   (A-16). The old `~\RobloxMCP\rbx-studio-mcp.exe` and `MCPPlugin.rbxmx` stay on disk unused.
5. Existing titles (LALB, Last Ferry, Steal a Senpai) are left untouched — no edits, no publishing,
   no deletion — until Joel decides their fate at a check-in (A-13). They are not prototype test beds.
6. A new Open Cloud API key, scoped to the new universes only, is created by Joel when the first
   prototype reaches publish (A-17). The old LALB key is never read or reused.
7. Paid asset packs are treated as licensed for Phoenix Feather games, never redistributed, never
   vendored into git; BrainrotPack is not used (A-14, A-6).
8. Codex is assumed not to be part of this pipeline; a Codex session touching the repo is a P0 (A-18).

## Consequences

- Positive: one toolchain, one `rbx_check`, one `packages/core` with typed remotes and session-locked
  saves; every prototype inherits fixes to the template; the Studio integration tracks Roblox's
  supported path; the repo is reviewable by `luau-reviewer` from the first commit.
- Negative: nothing from the Forge runs unchanged; the first week is foundation work with no
  publishing (Phase 0); three archived games stay in limbo until Joel decides.
- Risks accepted: the official plugin is new (one commit at research time) and Studio MCP tool
  names may change again — mitigated by the `.claude/README.md` rename note and the Learned rules
  section of the studio skill; `Chrrxs/robloxstudio-mcp` is the documented fallback for
  multiplayer playtests and profiling only.
- Owner asks that remain: attach `C:\PFS\projects` to the session (blocking); create the scoped
  API key at first publish (OG); decide the fate of LALB / Steal a Senpai at any check-in; optional
  housekeeping (open Studio once to refresh the registry pointer, remove stale PATH entries, move
  the 3.8 GB Forge asset packs to `Q:\PFS-Media`).
