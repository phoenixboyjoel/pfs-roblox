# scripts/assets - the asset pipeline

Flow: **Meshy -> decimate -> tri gate -> upload -> ledger**. Every step is a script; every asset
that reaches a game has a row in `assets/ledger.csv`. Binaries never go in git (ARCHITECTURE section 1):
raw and decimated meshes live under `assets/raw/` and `assets/out/` locally (gitignored) and the
canonical copy is the Roblox asset ID in the ledger.

```
meshy_fetch.py  text "low poly wooden crate" --name crate        -> assets/raw/crate.glb + crate.meshy.json
decimate.py     assets/raw/crate.glb --target 8000 --out-dir assets/out
                                                                 -> assets/out/crate.decimated.glb
checks/mesh_gate.py assets/out/crate.decimated.glb               -> PASS/WARN/FAIL (rbx_check runs it on assets/)
upload.py       assets/out/crate.decimated.glb --type Model --name "PFS Crate" --source meshy \
                --license "Meshy (customer-owned, Pro+)" --creator-user-id <id> --used-in <slug>
                                                                 -> Open Cloud Assets API, polls moderation,
                                                                    appends the ledger row with assetId + state
ledger.py       validate | list | find <id> | append ...
```

Windows (PowerShell): replace `python3` with `python`, set keys with `$env:MESHY_API_KEY="..."` and
`$env:ROBLOX_OPEN_CLOUD_KEY="..."`. `decimate.py` finds Blender at
`C:\Program Files\Blender Foundation\Blender 5.2\blender.exe` automatically; pass `--blender` otherwise.

## Triangle budget (playbook A-5)

| Count per MeshPart | Gate result | Why |
|---|---|---|
| <= 10,000 | PASS | mobile-safe |
| 10,001 - 20,000 | WARN | desktop fine, mobile struggles at 5-15k |
| > 20,000 | FAIL | the Roblox importer rejects the MeshPart |

`decimate.py` defaults to 8,000 and refuses to export anything above 20,000. The mesh gate counts
per mesh in GLB/GLTF (each becomes one MeshPart) and triangulates n-gons in OBJ. FBX is only counted
when Blender is available; otherwise it is reported as unverified and you should convert to GLB.

## Licensing rules (ARCHITECTURE section 1 and 4, playbook A-5 / A-6)

Allowed sources, in order of preference:

1. **Creator Store, Open Use** - reusable in any of our experiences. Vet every insert: free models
   can carry scripts. Ledger `source=creator-store`, `license=Creator Store Open Use`.
2. **Kenney packs** - CC0, no attribution required. `source=kenney`, `license=CC0`.
3. **Meshy, Pro tier or higher** - outputs are "Private & Customer owned". The free tier is CC BY 4.0
   and has no API; do not use it for shipped assets. `source=meshy`, `license=Meshy (customer-owned, Pro+)`.
4. **In-Studio `generate_mesh`** (Studio MCP) - only when a task explicitly enables it; still needs a
   ledger row. `source=studio-generate`, `license=Roblox generated`.
5. **Commissioned or hand-made** - `source=commissioned|original`, license `Commissioned ...` /
   `Original ...`.

Never:
- self-hosted Roblox Cube weights (research-only license) for anything commercial;
- re-uploading other artists' Creator Store models as our own asset IDs (the lucky-block
  `BrainrotPack` from the old project is the canonical bad example);
- any prompt or name containing brainrot characters with an identifiable creator, Skibidi, Labubu,
  or licensed IP (`meshy_fetch.py` refuses those prompts; `rbx_check` greps the repo);
- audio we do not own. Audio uploads are moderated and quota-limited (100 / 30 days unverified,
  2,000 ID-verified), so prefer the Creator Store licensed library and keep a local classified list.

`CC BY` rows must say in `notes` where the attribution is shown. `Restricted` rows must say what
permission was granted and by whom.

## Ledger columns

`asset_id,kind,name,source,license,source_url,local_path,tris,uploaded_at,moderation,used_in,notes`

- `asset_id` numeric Roblox ID (the thing games reference via `rbxassetid://`)
- `kind` Model | Mesh | Decal | Image | Audio | Video | Animation | Font | Other
- `used_in` comma-separated game slugs; update it when an asset is reused
- `moderation` Approved | Reviewing | Rejected | Unknown | NotUploaded (upload.py fills it)

`python3 scripts/assets/ledger.py validate` is cheap; run it whenever you touch the CSV.
