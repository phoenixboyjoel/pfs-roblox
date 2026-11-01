# games/

One Rojo project per prototype. To start one: copy `_template/` to `games/<slug>/` (lowercase
kebab, e.g. `steal-a-sprout`), set `"name"` in its `default.project.json`, edit
`src/shared/GameConfig.luau` (theme nouns, the creature roster, prices, odds, timers, product ids,
codes — the only file a prototype must touch), then run `bash scripts/rbx_check.sh --game <slug>`
until it says PASS and `rojo serve games/<slug>/default.project.json` to playtest in Studio.
Directories starting with `_` are templates: `rbx_check` skips them unless `--include-templates`
is passed. Game-specific code lives in `games/<slug>/src/**`; anything reusable goes to
`packages/core` (with a Lune test) or `packages/ui`.
