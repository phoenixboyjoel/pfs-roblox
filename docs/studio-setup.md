# Roblox Studio setup for this repo (plugin audit, 2026-11-27)

Studio **0.748.0.7481526**, Windows 11, Roblox user folder `4744569863`. This page records what
Studio's plugin setup looked like, what was changed and why, how to undo it, and what Joel still
has to click himself.

**Short version.** Three stale MCP plugin files and an out-of-date Rojo 7.6.1 plugin were moved
to a backup folder. Rojo 7.7.1 (the repo's pinned version) was installed with `rojo plugin
install`. A fresh Studio window loaded with no plugin errors and a working MCP connection.
**Joel has two jobs**, both in Studio:
1. Uninstall the duplicate Creator Store Rojo, and optionally two unused UI plugins (§4).
2. Turn on the two upload permissions in MCP Permissions (§6).

Desktop control of Studio was declined during this session, so nothing was clicked in Studio's
windows. Every Studio fact below comes from files on disk, from decoding the plugin files, or from
the Studio MCP tools.

## 1. Before: inventory

Full detail, with sizes and dates: `C:\PFS\ops\studio-plugin-backup\2026-11-27\inventory-before.md`.
Each plugin file was decoded with Lune (`@lune/roblox`) to read its real name and version string.

| Plugin | Where it came from | Version | Last modified |
|---|---|---|---|
| robloxstudio-mcp (community MCP, boshyxd) | local file `Plugins\MCPPlugin.rbxmx` | 2.6.0-next.8 | 2026-05-20 |
| robloxstudio-mcp, backup copy | local file `Plugins\MCPPlugin.rbxmx.bak-20260520-143121` | 2.5.1 | 2026-05-20 |
| Roblox studio-rust-mcp-server plugin (`RunCode`, `InsertModel`) | local file `Plugins\MCPStudioPlugin.rbxm` | n/a | 2026-03-02 |
| Rojo (written by `rojo plugin install`) | local file `Plugins\RojoManagedPlugin.rbxm` | **7.6.1** | 2026-04-26 |
| Rojo | Creator Store asset 13916111004 | 7.7.1 (two-way sync **on** in its settings) | 2026-11-01 |
| Roblox Icon Library | Creator Store asset 7785391867 | 1.1.0, plus a leftover 1.0.2 folder | 2026-11-01 / 2026-05-08 |
| IconPack (Material icons) | Creator Store asset 6045494621 | n/a | 2026-05-08 |
| Epic UI Pack by MapelMarvel | Creator Store asset 12659024114 | n/a (44,381 instances) | 2026-05-08 |

What else was on disk:
- **Roblox's own plugins.** Studio deploys these itself (AssetImporter, Assistant, SuperTemplate,
  AnimationGraphEditor, under `OTAPlugins\Deployed`). They were not touched.
- **MCP server.** It is on: `AssistantSettings\4744569863.json` has `mcp-server.enabled: true`,
  and the shared plugin settings have `Assistant-ExternalMCPEnabled: true`. Claude Code reaches
  Studio through `%LOCALAPPDATA%\Roblox\mcp.bat`, which starts `StudioMCP.exe`.
- **Enabled or disabled.** Studio loads every local plugin file at startup. The on/off state of
  Creator Store plugins is kept by Studio and could not be read without opening Manage Plugins.
- **Beta features with an entry in the registry:** VideoApi, UIParticles, SolidModelingOnMeshes,
  SlimDebugTint, SceneGen, RemoteBreakpoints, NewCameraControls, MixedSourceSurfaceAppearance,
  FacialAnimationRecording, CustomVideoUpload, CreateAssetAsync, CreateAnimationFromVideo,
  AvatarCreation, AvatarAbilities, AutoReimport, AssetQualityValidation,
  AnimationGenerationInAssistant. The decoded on/off flag reads 0 for every one of them. That
  decode is not trusted, so whether each feature is on is **not verified**.

## 2. Decisions

| Plugin | Decision | Reason |
|---|---|---|
| Built-in Studio MCP server ("Enable Studio as MCP server") | **keep** | Required; on and working |
| Rojo, local managed plugin | **update** 7.6.1 → 7.7.1 | Must match the repo's pinned Rojo 7.7.1. Installed with `rojo plugin install`, so it follows the rokit pin |
| Rojo, Creator Store 13916111004 | **remove** (needs Joel, see §4) | Duplicate Rojo. Both copies load (two identical Rojo warnings at every start). It updates itself past the repo pin, and its saved settings have two-way sync on, which breaks the "code on disk is the only source of truth" rule |
| `MCPPlugin.rbxmx` (robloxstudio-mcp 2.6.0-next.8) | **remove** (moved) | Community MCP from an abandoned workflow. The built-in Studio MCP replaced it, and it opens its own localhost:58741 bridge |
| `MCPPlugin.rbxmx.bak-…` (2.5.1) | **remove** (moved) | Old backup of the plugin above |
| `MCPStudioPlugin.rbxm` | **remove** (moved) | Roblox's older open-source MCP plugin (`run_code`/`insert_model` era). The skill file records those tools as renamed and replaced by the built-in server. It printed "The MCP Studio plugin is ready for prompts." at every start |
| Roblox Icon Library 1.0.2 folder | **remove** (moved) | Leftover old version; 1.1.0 is installed beside it |
| Roblox Icon Library 1.1.0 | **keep** | Small and useful for finding icon ids for `packages/ui`; no errors |
| IconPack 6045494621 | **remove suggested** (needs Joel) | Does the same job as Roblox Icon Library; installed in May and no sign it is used |
| Epic UI Pack 12659024114 | **remove suggested** (needs Joel) | 44,381-instance model loaded at every Studio start. It inserts prebuilt UI, while this repo builds UI in code (`packages/ui`) |

Unidentified plugins: none. Every file was identified from its contents.

## 3. Backup and how to restore

Backup folder: `C:\PFS\ops\studio-plugin-backup\2026-11-27\`. Its `MANIFEST.md` lists every
item with its original path, original name and SHA-256 hash.

- `local-plugins\` holds the 4 moved local files.
- `creator-store-moved\` holds the moved Icon Library 1.0.2 folder.
- `creator-store-copies\` holds **copies** of the three Creator Store plugins in §4. The originals
  are still installed.

**To restore** a local plugin:
1. Close Studio.
2. Move the file back to `%LOCALAPPDATA%\Roblox\Plugins\` under its original name.
   `RojoManagedPlugin-7.6.1.rbxm` goes back as `RojoManagedPlugin.rbxm`, which overwrites 7.7.1.
3. Start Studio.

**To restore** a Creator Store plugin after uninstalling it: reinstall it from Plugins → Manage
Plugins, or from its Creator Store page. The copies keep the exact version and its settings.

## 4. What Joel needs to click: Manage Plugins

Creator Store plugins belong to the Roblox account, and Studio downloads them again if their
folder is moved. So they were copied, not moved, and they are still active until you do this:

1. In Studio, open the **Plugins** tab on the ribbon and click **Manage Plugins**.
2. Find **Rojo** in the list. There may be one or two entries. Uninstall the Creator Store entry,
   which has a Creator Store or asset link, and keep the local one. If you can't tell which is
   which, turning off either one is fine for now. Tell the next session and it will check which
   one still loads.
3. Optional: uninstall or turn off **Epic UI Pack** and **IconPack**.
4. Restart Studio once.

(These are the usual Manage Plugins controls. The exact button labels in 0.748 were not seen,
because Studio's windows were not opened in this session.)

## 5. Verified working set (fresh load test)

The Studio window that is already open was **not restarted**. Another session is using it and
may have unsaved work in it, so it still has the old plugins in memory until its next restart.

The check was done in a **second** Studio window started at 22:23:54 on a scratch copy of
`build/build-a-chibi.rbxl`. That window was then closed (its process was ended, because it was
holding a save prompt on the scratch copy).

- Window open on the place: about 8 s. Plugins finished loading by about 13 to 14 s (the last
  plugin message was at 22:24:08). The MCP server listed it with its name within about 25 s.
- `list_roblox_studios` showed both windows. `execute_luau` (Edit) on the new window returned
  `version=0.748.0.7481526 place=verify-plugins.rbxl`. **The MCP connection works.**
- Output on the fresh load (`LogService:GetLogHistory()` and `get_console_output`): **no errors**.
  There were two warnings, `ContentId: rbxassetid://203785492 failed due to: Asset type does not
  match requested type`. That id is Rojo's own notification sound (`Rojo.Plugin.Assets`,
  `Notification = "rbxassetid://203785492"`), and it is in both Rojo copies. One warning per Rojo
  copy shows that **both Rojo plugins loaded**. It is a harmless warning from Rojo itself. After
  the Creator Store Rojo is uninstalled, expect one.
- The "MCP Studio plugin is ready for prompts." line from the removed old plugin no longer appears.
- Rojo: `%LOCALAPPDATA%\Roblox\Plugins\RojoManagedPlugin.rbxm` decodes to Version `7.7.1`, the
  same as `rojo --version` = `Rojo 7.7.1` in this repo.
- Files left in Studio's plugin folders: `Plugins\RojoManagedPlugin.rbxm` (7.7.1) and the Creator
  Store folders 13916111004, 12659024114, 6045494621 and 7785391867\58447700687138.

## 6. Where MCP Permissions are (for the asset upload)

Source: the help text built into this exact Assistant plugin build (`Assistant_25212`, deployed
2026-11-27 for Studio 0.748). It was read from the plugin file, not from memory:

- The panel is **Assistant Settings → MCP Permissions**. The permissions are set **per place**.
- The upload toggles are in the section **"Publish & manage assets"**: switch on **`asset:write`**
  (upload) and **`asset:read`** (check the upload finished).
- Uploads only work for files inside an **approved upload folder**, also listed in MCP
  Permissions. Add `C:\PFS\projects\pfs-roblox\assets\out` there.
- The Assistant itself cannot read these settings; it can only test them. They apply only to the
  MCP connection, not to the Assistant chat inside Studio.

Click path, **seen on screen** in Studio 0.748 on 2026-11-27 (a later session looked; nothing
was changed):
1. In the **Assistant** panel's header, click the **⋯** button at the far right. The menu has two
   entries, **Settings** and **Usage**.
2. Click **Settings**. A dialog titled **Assistant Settings** opens with five tabs down the left:
   Usage, API Keys, MCP Servers, **MCP Permissions**, Skills.
3. Click **MCP Permissions**. It shows an **Access level** dropdown (it read "Custom"), a Filter
   box, and one row per permission group with **Deny / Allow** buttons ("Look at your game",
   "Edit your game", and more below).

**Why the toggles could not be used.** With `build/build-a-chibi.rbxl` open, a banner at the top
of that tab reads **"Save to Roblox to manage MCP permissions."** and every Deny / Allow button
is greyed out. The place is an unpublished local file (`game.PlaceId = 0`), and permissions are
stored per place on Roblox. So this is not a missing toggle: the place has to be saved to
Roblox first (File → Save to Roblox As…, which creates an experience, private by default). That
is Joel's step. After it, the same tab should let him allow **Publish & manage assets** and add
`C:\PFS\projects\pfs-robloxssets\out` as an approved upload folder. Whether those two
controls appear as expected after saving has not been seen.

The other route needs no experience: an Open Cloud API key with Assets read and write, set by
Joel as `ROBLOX_OPEN_CLOUD_KEY`, and `scripts/assets/upload.py`.

## 7. Plugins worth adding (recommendations only; none installed)

None of these is needed for the core loop. Studio's built-in features cover tags, device
emulation and MCP. Whether each is still on the Creator Store, and its current version, was not
checked.
- **UI Labs**: a storybook for previewing `packages/ui` components in isolation without a
  playtest. Worth it once the UI kit grows.
- **Reclass**: changes an instance's class in place. Handy when greyboxing in Studio before the
  code-built version exists.
- **Archimedes 3**: builds curved and arc geometry quickly for map greyboxes. Only useful if maps
  are blocked out by hand before being moved to code.

## 8. Studio settings worth changing (none were changed)

Studio was running, and these are Joel's preferences, so they are recommendations only:
- **Turn off `AutoResumeSyncOnPlaceOpen`** (Script Sync). This repo does not use Script Sync,
  and the registry has Script Sync records for two places (both with empty file lists).
- **Keep Auto-Recovery** on (5 min), **keep auto-update** on. After every Studio update, check
  that "Enable Studio as MCP server" is still on; it was on today.
- **`LoadUserPluginsInRunModes` = true** loads Rojo again in every playtest. Turning it off makes
  playtests start faster but stops Rojo's playtest auto-connect. Leave it unless playtest start
  time becomes a problem.
- Rojo two-way sync is **off** in the managed plugin's settings and **on** in the Creator Store
  copy. Uninstalling that copy (§4) settles this.
- Not judged: `Enable Internal Features = true` in `GlobalSettings_13.xml`. What it does was not
  checked, so it was left alone.

## 9. What was NOT verified

- **Creator Store on/off state.** Whether each Creator Store plugin is enabled in Manage Plugins,
  and the exact labels in that window, were not seen.
- **Beta features.** Which ones are switched on was not read from Studio's Beta Features window.
- **MCP Permissions after saving.** The click path into the tab was seen (§6). What the
  "Publish & manage assets" row and the upload-folder list look like once the place is saved to
  Roblox was not, because the tab is locked until then.
- **The window Joel is using.** It (PID 248092, on `build/build-a-chibi.rbxl`) was not restarted.
  It still runs the old plugin set until the next restart, which should then match §5.
- **Rojo syncing.** Rojo 7.7.1 was not actually connected to a `rojo serve`, because that needs a
  click on the Rojo button. That Rojo loads is shown by its warning, not by a live sync.
- **StudioMCP bridges.** Five `StudioMCP.exe` bridge processes are running, three from the
  previous Studio version folder. Each has a live parent (one per MCP client session), so they
  were left alone. If one session ever drives the wrong window, close the old Claude sessions
  first.
- **Crash-recovery file.** Ending the scratch test window may leave a recovery file for
  `verify-plugins`. Studio did not write one to `AutoSaves` (checked); if Studio offers to
  recover "verify-plugins", decline it.
