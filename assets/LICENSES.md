# Asset licenses and the provenance ledger

Playbook assumption A-5 and risk table: Roblox holds the uploader responsible for every asset
"regardless of what tools you use"; audio and look-alike images are the classifier false-positive
risks; purely AI-generated output is not copyright-protectable, so the studio's own IP sits in
hand-modified assets and code. Every asset ID used anywhere in a game gets a row in
`assets/ledger.csv` before it ships. No row, no ship (`rbx_check` H gate).

## Allowed sources (and the rule for each)

| Source | License | Rule |
|---|---|---|
| Roblox Creator Store free assets | Open Use / Restricted permission model | Reusable in any of our experiences. Vet every insert: free models carry hidden scripts; strip every Script/LocalScript and `rbxasset://` sound before use. Record the asset ID, creator and date. |
| Roblox built-in `rbxasset://` textures, particles, UI icons | Ships with the client | Always allowed, no upload, no ledger row needed. |
| Kenney packs (kenney.nl) | CC0 | No attribution required. Record pack name + file. Convert to ≤ 10K-tri meshes via `scripts/assets/decimate.py`. |
| Meshy **Pro** (API / MCP) | Outputs private and customer-owned | Allowed. Record the generation ID and prompt. Prompts must not name brands, protected characters or real people. Meshy **free** tier outputs are CC BY 4.0: not used. |
| In-Studio `generate_mesh` / `generate_material` / `generate_texture` (Assistant / Studio MCP) | Roblox's own generation route | Allowed only when a task enables the tool (denied by default in `.claude/settings.json`). Record the prompt and the resulting asset ID. Self-hosted Cube weights are research-only: never used for commercial output. |
| Sonniss GDC audio bundles | Royalty-free for commercial use, no redistribution | Allowed for in-game SFX. Record bundle year + filename. Upload counts against the audio quota (100 / 30 days unverified, 2,000 ID-verified); every file is moderated. |
| Pixabay (audio / images) | Pixabay Content License | Allowed with the file's page URL in the ledger; no identifiable people or brands; no files that imitate a known song. |
| Google Fonts | SIL Open Font License 1.1 | Allowed for thumbnails, icons and off-platform art. In-game text uses Roblox `Font.fromEnum` only (custom font upload is not part of the pipeline). |
| Paid packs already owned (BuiltByBit, itch.io) | Per pack, licensed for our games | Never redistributed, never vendored into git, never uploaded to the Creator Store. Ledger row notes "receipt not located" where that is the case. |
| Hand-made in Studio or Blender by us | Owned | Record author + date. These are the IP moat; prefer modifying a generated asset over shipping it raw. |

## Never

- **BrainrotPack** or any Italian-brainrot character mesh, name or audio (A-6; Mementum Lab / Spyder
  litigation). Not even as a placeholder.
- Any licensed IP (Skibidi, Labubu, Squid Game, anime) without a License Manager deal (OG-5).
- Audio Joel cannot attest rights to; AI music that resembles a known track; details-page songs
  without copyright checks.
- Free models with scripts left in; assets with obfuscated code; "modded" packs from Discord.
- Self-hosted Roblox Cube weights for anything that ships.
- Meshes over 20,000 triangles (importer rejects) or over 10,000 without a documented reason (mobile).
- Any asset whose provenance is "found it in an old project folder" without a ledger row.

## Ledger (`assets/ledger.csv`)

One row per asset ID, appended by `scripts/assets/ledger.py` or by hand:

```
asset_id,asset_type,name,source,license,source_url_or_pack,generation_prompt_or_file,modified_by_us,used_in,added_by,added_on,moderation_state,notes
```

- `source` is one of: creator-store, rbxasset, kenney, meshy-pro, studio-generate, sonniss,
  pixabay, google-fonts, paid-pack, own.
- `modified_by_us` is yes/no plus a word on what changed (retopo, retexture, recolour, rebuilt).
- `used_in` lists the `games/<slug>` entries; remove a game from the list when it archives.
- `moderation_state` is the value returned by the Assets API poll (`Approved`, `Rejected`,
  `Reviewing`); anything not `Approved` cannot ship.
- Large source files (FBX, WAV, PSD) live in `Q:\PFS-Media\<slug>\` with the same name as the
  ledger row; only small CC0/owned derivatives may be vendored under `assets/`.

A ledger row is also the evidence we hand Rights Manager or a court if an asset is challenged,
so dates and sources must be exact.

## Third-party kits under evaluation (NOT allowed sources yet)

Terms as read on the seller's own page on 2026-11-28. Nothing below has been downloaded, opened or
vetted. A kit moves into the table above only after its files have been read (every script) and
Joel has agreed to its terms. Re-read the page before relying on a quote: sellers edit them.

| Kit | Where | Price | Terms, quoted | Open question |
|---|---|---|---|---|
| BloxBase Spin Wheel, **IN USE since 2026-11-28** in `games/build-a-chibi/vendor/bloxbase-spinwheel` (scripts read by hand; our server; no spin packs) (`.rbxl` template; menu wheel, in-world wheel, 8 prizes and odds in one config, delivered through Whop) | https://bloxbase.net/shop | Free | "Once you buy a template, you can customize it and publish it as your own game." / "You can publish games built from it, but you can't resell or redistribute the template files." | Operator is "Adam (@adamdoesroblox)" per the Whop page; no terms page beyond this FAQ; refund, credit and project count unstated. Free-daily-spin plus Robux spin packs is a paid random item: odds disclosure and the PolicyService gate apply. |
| Zxgly FREE Cartoony Roblox UI Pack V2 (13 menus built from Frames, HUD, typed menu manager, open/close/hover sounds; no gameplay logic) | https://zxgly.itch.io/free-cartoony-roblox-ui-pack | Free | Permitted: "Use the UI Pack assets seamlessly inside your commercial projects." Prohibited: "Claim original ownership, credit, or structural authorship of this UI Pack." / "Modify, repackage, or resell any elements (including basic palette swaps/recolors)." / "Re-upload, host alternative mirrors, or independently redistribute these files as standalone asset packs." | The page also calls the pack "Highly Customizable & Modifiable", which contradicts the ban on modifying and recolouring. Until the author clarifies, treat recolouring inside our own game as NOT permitted. |
| LihFolk Asset Pack v2.5.0 (models, materials, skies, R15 animations, VFX; 1.3 GB) | https://github.com/lihfolk-cy/v2-vault/releases | Free | May "use them, and modify them, in your own Roblox experiences and other games, including commercial and paid ones" and upload them "as **private** assets"; may not "sell, sublicense or redistribute the assets themselves". | Read from `LICENSE.md` on the default branch; the zip's own licence file is unread. Private-asset wording matters for anything shared across groups. |
