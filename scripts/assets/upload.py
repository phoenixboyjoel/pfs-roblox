#!/usr/bin/env python3
"""upload.py - run the mesh gate, upload one asset via rbx_cloud.py, then append the ledger row.

    export ROBLOX_OPEN_CLOUD_KEY=...
    python3 scripts/assets/upload.py assets/out/crate.decimated.glb --type Model --name "PFS Crate" \
        --source meshy --license "Meshy (customer-owned, Pro+)" --creator-user-id 4744569863 \
        --used-in steal-eggs --notes "treasure prop" [--source-url https://...] [--dry-run]

Steps
  1. mesh gate on the file (Model/Mesh only): FAIL above 20,000 tris, aborts
  2. python3 scripts/rbx_cloud.py assets upload ... (polls moderation)
  3. python3 scripts/assets/ledger.py append ... with the returned assetId + moderation state
Nothing is uploaded unless the ledger row can be written (license and source are validated first).
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPTS = REPO / "scripts"
sys.path.insert(0, str(SCRIPTS / "assets"))
import ledger  # noqa: E402


def run(cmd: list[str]) -> tuple[int, str]:
    proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
    out = (proc.stdout or "") + (proc.stderr or "")
    return proc.returncode, out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("file")
    ap.add_argument("--type", required=True, help="Model | Decal | Image | Audio | Video | Animation")
    ap.add_argument("--name", required=True)
    ap.add_argument("--description", default="")
    ap.add_argument("--source", required=True, help=f"one of {sorted(ledger.SOURCES)}")
    ap.add_argument("--license", required=True, help=f"starts with one of {ledger.LICENSE_PREFIXES}")
    ap.add_argument("--source-url", default="")
    ap.add_argument("--used-in", default="")
    ap.add_argument("--notes", default="")
    ap.add_argument("--creator-user-id", type=int)
    ap.add_argument("--creator-group-id", type=int)
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args(argv)

    file = Path(args.file)
    if not file.is_file():
        print(f"error: {file} not found", file=sys.stderr)
        return 2
    py = sys.executable

    # pre-validate the ledger row shape (without asset_id) so a bad license never reaches Roblox
    probe = {"asset_id": "1", "kind": args.type if args.type in ledger.KINDS else "Other", "name": args.name, "source": args.source, "license": args.license, "source_url": args.source_url, "local_path": str(file), "tris": "", "uploaded_at": "", "moderation": "Unknown", "used_in": args.used_in, "notes": args.notes}
    errs = ledger.validate_row(probe)
    if errs:
        for e in errs:
            print(f"ledger: {e}", file=sys.stderr)
        return 2

    tris = ""
    if args.type in ("Model", "Mesh") and file.suffix.lower() in (".obj", ".glb", ".gltf", ".fbx"):
        code, out = run([py, "-I", str(SCRIPTS / "checks" / "mesh_gate.py"), "--json", str(file)])
        try:
            res = json.loads(out)["results"][0]
            tris = str(res["tris"]) if res["tris"] is not None else ""
            print(f"mesh gate: {res['status']} {tris} tris")
        except (json.JSONDecodeError, KeyError, IndexError):
            print(out)
        if code != 0:
            print("error: mesh gate failed; decimate first (scripts/assets/decimate.py)", file=sys.stderr)
            return 1

    cmd = [py, str(SCRIPTS / "rbx_cloud.py")]
    if args.dry_run:
        cmd.append("--dry-run")
    cmd += ["assets", "upload", "--file", str(file), "--type", args.type, "--name", args.name, "--description", args.description or args.notes]
    if args.creator_user_id:
        cmd += ["--creator-user-id", str(args.creator_user_id)]
    if args.creator_group_id:
        cmd += ["--creator-group-id", str(args.creator_group_id)]
    code, out = run(cmd)
    print(out.rstrip())
    if code != 0 and not args.dry_run:
        return code
    if args.dry_run:
        print("[dry-run] would append ledger row:")
        print(json.dumps({**probe, "asset_id": "<assetId>", "tris": tris}, indent=2))
        return 0

    result = next((ln for ln in out.splitlines() if ln.startswith("RESULT|")), None)
    if not result:
        print("error: upload did not return a RESULT line; nothing appended to the ledger", file=sys.stderr)
        return 1
    _, asset_id, moderation, _, _ = result.split("|", 4)
    row = {**probe, "asset_id": asset_id, "tris": tris, "moderation": moderation if moderation in ledger.MODERATION else "Unknown"}
    try:
        ledger.append(row)
    except ValueError as e:
        print(f"error: ledger append failed: {e}; add the row by hand: {json.dumps(row)}", file=sys.stderr)
        return 1
    print(f"ledger: appended asset {asset_id} ({moderation})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
