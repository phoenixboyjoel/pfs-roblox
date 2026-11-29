# BloxBase Spin Wheel (vendored look, our server)

The menu, buttons, wheel face, odds list and confetti of BloxBase's free Spin Wheel template,
lifted from its place file into two text model files that `default.project.json` mounts:

| File | Mounted at | What it is |
|---|---|---|
| `spin-wheel-gui.rbxmx` | `StarterGui.SpinWheelGui` | the menu, the rail button, the template's client script |
| `spin-wheel.rbxmx` | `ReplicatedStorage.SpinWheel` | button and text templates, wheel face, wheel maths, confetti |

- Source: bloxbase.net, Shop page (the full link is in assets/LICENSES.md) ("Spin Wheel (Free Template)", `SpinWheelTemplate.rbxl`), downloaded by Joel 2026-11-28.
- Terms, as read on the site that day: "Once you buy a template, you can customize it and publish it as your own game." / "You can publish games built from it, but you can't resell or redistribute the template files." Keep this repo private: these files are the template's.
- Regenerate: `lune run scripts/assets/vendor_spinwheel.luau <SpinWheelTemplate.rbxl> games/build-a-chibi/vendor/bloxbase-spinwheel`. Do not edit the `.rbxmx` files by hand.

## What was changed

1. `SpinConfig` now returns `Game.Shared.SpinWheelConfig`, so `GameConfig.spin` is the one table
   behind the wheel face, the odds list and the server roll.
2. `SpinClient` reaches the server through `ClientNet` (`Spin_Request`, `Spin_Notify`).

## What was not taken

The template's server (raw remotes, `SetAsync`, its own `ProcessReceipt`), its in-world wheel
stand, its sounds and its Robux spin packs. `SpinService` replaces the server.

## Know before relying on it

- The scripts inside these files are not `--!strict` and are not seen by `rbx_check`'s lints or
  safety greps, which read `.luau` and `.json` only. They were read by hand on 2026-11-28.
- Thirteen image ids in here belong to someone else (rows in `assets/ledger.csv`). If one is
  removed, that picture goes blank.
- Sound: the menu plays `GameConfig.audio` spin_tick, spin_win, spin_jackpot and error;
  `SpinMenuController` sets their volume. The template's own sound uploads are not used.
