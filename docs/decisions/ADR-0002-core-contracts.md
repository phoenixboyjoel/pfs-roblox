# ADR-0002 — Core contracts: dependency injection, Net-only remotes, ProfileStore

Date: 2026-11-01 · Status: accepted · Scope: `packages/core`, `games/_template`, every `games/<slug>`

## Context

The template loop (steal / base / lock) moves high-value items between players, pays out income
per second to values that can pass 2^53, and will be reused by a new prototype every week. The
prior projects failed on exactly these seams: a `_G` registry with `awaitGlobal()` races at
fast-join, remotes created ad hoc mid-script (missing RemoteEvent bugs, first-fire-dropped loading
screens), `SetAsync` where `UpdateAsync` was needed, and a session-lock DataStore wrapper written by
hand. Public 2026 write-ups list the same four failure modes as the most common agent bugs.
Agents also write code without seeing the running place, so every contract has to be checkable by
`rbx_check` and `luau-reviewer` from the source alone.

## Decision

1. **Dependency injection over global registries.** Modules return tables and are required by
   path. Services expose `Init()` (wire, no yields) and `Start()` (connect, loops); Bootstrap calls
   `Init` on all then `Start` on all in one ordered list. Game-specific services receive core
   services as explicit requires, never through `_G`, `shared` or a lookup table. Why: deterministic
   boot order, no fast-join races, testable in Lune by passing fakes.
2. **Net-only remotes.** Every RemoteEvent/RemoteFunction is declared through
   `Net.defineEvent(name, schema, opts)` / `Net.defineFunction(...)` with a `Schema` validator and
   `opts.rate = {count, perSeconds}`; remotes are created lazily under `ReplicatedStorage.Remotes`
   and pre-created at boot; raw `Instance.new("RemoteEvent")` is banned by `rbx_check`. Violations
   are counted by `AntiExploit`, which kicks on thresholds. Why: the server owns every number;
   malformed or spammed payloads never reach game code; the missing-remote and dropped-first-fire
   bugs cannot occur. A typed buffer IDL (Blink) was considered and deferred: it adds a compile
   step to every prototype for a benefit (bandwidth, RemoteSpy resistance) the 6-player format
   does not need yet; `Net`'s schema surface is kept compatible so it can be swapped later.
3. **ProfileStore for player data.** `DataService` wraps the vendored `ProfileStore` (loleris,
   MIT) with `Init(template, migrations)`, `get`, `update`, `onLoaded`, `onReleased`; session
   locking is ProfileStore's and passes between servers; autosave 300 s; `BindToClose` release;
   versioned ordered migrations; receipt dedup stored in the profile and pruned at 500. Direct
   DataStore calls outside `DataService` are banned. Why: items are transferable, so session
   locking is the dupe defence; `ProcessReceipt` returns `PurchaseGranted` only after the profile
   persists; ProfileService is the older module and ProfileStore is its successor.
4. **Supporting contracts** that follow from the three above: `Economy.CAP` (1e30) and
   `Format.abbrev` for big numbers; `Appointment` for server-synchronized timers (every server
   restocks in the same second); `Monetization` owns the single `ProcessReceipt`; `BuildHealth`
   writes a boot self-check attribute that the Studio MCP regression reads.

## Consequences

- Positive: a prototype edits `GameConfig.luau` and adds at most one differentiator service; every
  anti-exploit, persistence and remote guarantee is inherited; Lune tests cover `Net`, `Schema`,
  `RateLimiter`, `Economy`, `Rarity`, `Mutations`, `Format` without Studio.
- Negative: a little more boilerplate per service (explicit requires, `Init`/`Start`); core
  changes need a Lune test and a commit note; `ProfileStore` is vendored and must be updated by
  hand (`packages/core/src/server/vendor/`, excluded from stylua and from agent edits).
- Trading stays off until the economy survives four weekly updates and trade logs, dupe detection
  and rollback tooling exist; the session lock is necessary but not sufficient for trading.
- Revisit triggers: a prototype needs more than ~40 remotes or >8 players per server (consider
  Blink); ProfileStore ships a breaking release; Roblox exposes a first-party session-locked store.
