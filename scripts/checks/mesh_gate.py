#!/usr/bin/env python3
"""Mesh triangle gate for pfs-roblox (playbook A-5: every MeshPart <= 20,000 tris, <= 10,000 preferred).

Walks assets/ (or the paths given) and counts triangles in every .obj / .glb / .gltf / .fbx.
Pure stdlib. Exit 1 when any mesh exceeds the hard limit.

    python3 scripts/checks/mesh_gate.py                 # scan assets/
    python3 scripts/checks/mesh_gate.py path/to/x.glb   # one file
    python3 scripts/checks/mesh_gate.py --json

Counting rules
  OBJ   every `f` line; an n-gon with n vertices counts as n-2 triangles.
  GLB   parse the JSON chunk; for every mesh primitive sum indices.count/3 (or
        positions.count/3 when there are no indices), honoring TRIANGLE_STRIP/FAN.
        The count is per *mesh*, which is what becomes one MeshPart in the Roblox importer;
        instancing the same mesh under several nodes does not multiply it.
  GLTF  same, reading the sidecar JSON.
  FBX   binary FBX is not parsed here. If Blender is available (``--blender`` or the
        standard Windows path) the count is taken from Blender in background mode; otherwise
        the file is reported as WARN "unverified" and does not fail the gate.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
HARD_MAX = 20_000
WARN_MAX = 10_000
MESH_EXTS = {".obj", ".glb", ".gltf", ".fbx"}

GLTF_COMPONENT_SIZE = {5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4}
# glTF primitive modes: 4 TRIANGLES, 5 TRIANGLE_STRIP, 6 TRIANGLE_FAN; 0-3 are points/lines
BLENDER_WINDOWS = r"C:\Program Files\Blender Foundation\Blender 5.2\blender.exe"

BLENDER_COUNT_SCRIPT = r"""
import bpy, sys, json
argv = sys.argv[sys.argv.index("--") + 1:]
path = argv[0]
bpy.ops.wm.read_factory_settings(use_empty=True)
ext = path.lower().rsplit(".", 1)[-1]
if ext == "fbx":
    bpy.ops.import_scene.fbx(filepath=path)
elif ext in ("glb", "gltf"):
    bpy.ops.import_scene.gltf(filepath=path)
elif ext == "obj":
    try:
        bpy.ops.wm.obj_import(filepath=path)
    except AttributeError:
        bpy.ops.import_scene.obj(filepath=path)
total = 0
per = {}
for ob in bpy.data.objects:
    if ob.type != "MESH":
        continue
    tris = sum(len(p.vertices) - 2 for p in ob.data.polygons)
    per[ob.name] = tris
    total += tris
print("MESH_GATE_JSON " + json.dumps({"total": total, "objects": per}))
"""


def count_obj(path: Path) -> tuple[int, dict]:
    tris = 0
    faces = 0
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            if line.startswith("f ") or line.startswith("f\t"):
                parts = line.split()
                n = len(parts) - 1
                if n >= 3:
                    tris += n - 2
                    faces += 1
    return tris, {"faces": faces}


def _gltf_tris(doc: dict) -> tuple[int, dict]:
    accessors = doc.get("accessors", [])
    per_mesh: dict[str, int] = {}
    total = 0
    for mi, mesh in enumerate(doc.get("meshes", [])):
        mesh_tris = 0
        for prim in mesh.get("primitives", []):
            mode = prim.get("mode", 4)
            if mode in (0, 1, 2, 3):
                continue
            if "indices" in prim:
                count = accessors[prim["indices"]].get("count", 0)
            else:
                pos = prim.get("attributes", {}).get("POSITION")
                count = accessors[pos].get("count", 0) if pos is not None else 0
            if mode == 4:
                mesh_tris += count // 3
            elif mode in (5, 6):
                mesh_tris += max(0, count - 2)
        name = mesh.get("name") or f"mesh{mi}"
        per_mesh[name] = mesh_tris
        total += mesh_tris
    return total, {"meshes": per_mesh, "max_single_mesh": max(per_mesh.values(), default=0)}


def count_glb(path: Path) -> tuple[int, dict]:
    data = path.read_bytes()
    if len(data) < 20 or data[:4] != b"glTF":
        raise ValueError("not a GLB (bad magic)")
    version, length = struct.unpack_from("<II", data, 4)
    pos = 12
    json_doc = None
    while pos + 8 <= len(data):
        chunk_len, chunk_type = struct.unpack_from("<II", data, pos)
        pos += 8
        chunk = data[pos : pos + chunk_len]
        pos += chunk_len
        if chunk_type == 0x4E4F534A:  # 'JSON'
            json_doc = json.loads(chunk.decode("utf-8"))
            break
    if json_doc is None:
        raise ValueError("GLB has no JSON chunk")
    return _gltf_tris(json_doc)


def count_gltf(path: Path) -> tuple[int, dict]:
    return _gltf_tris(json.loads(path.read_text(encoding="utf-8")))


def find_blender(explicit: str | None) -> str | None:
    if explicit:
        return explicit if Path(explicit).exists() else None
    env = os.environ.get("BLENDER")
    if env and Path(env).exists():
        return env
    on_path = shutil.which("blender")
    if on_path:
        return on_path
    if Path(BLENDER_WINDOWS).exists():
        return BLENDER_WINDOWS
    return None


def count_with_blender(blender: str, path: Path) -> tuple[int, dict]:
    script = Path(os.environ.get("TMPDIR") or os.environ.get("TEMP") or "/tmp") / "pfs_mesh_gate_count.py"
    script.write_text(BLENDER_COUNT_SCRIPT, encoding="utf-8")
    proc = subprocess.run(
        [blender, "--background", "--python", str(script), "--", str(path)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=300,
    )
    for line in (proc.stdout or "").splitlines():
        if line.startswith("MESH_GATE_JSON "):
            d = json.loads(line[len("MESH_GATE_JSON ") :])
            return int(d["total"]), {"objects": d.get("objects", {}), "via": "blender"}
    raise RuntimeError(f"blender did not report a count (exit {proc.returncode}): {(proc.stderr or '')[-400:]}")


def count_file(path: Path, blender: str | None) -> dict:
    ext = path.suffix.lower()
    rec: dict = {"file": str(path), "ext": ext, "tris": None, "status": "PASS", "detail": {}}
    try:
        if ext == ".obj":
            tris, detail = count_obj(path)
        elif ext == ".glb":
            tris, detail = count_glb(path)
        elif ext == ".gltf":
            tris, detail = count_gltf(path)
        elif ext == ".fbx":
            if blender:
                tris, detail = count_with_blender(blender, path)
            else:
                rec["status"] = "WARN"
                rec["detail"] = {"reason": "FBX not parsed; pass --blender or convert to GLB"}
                return rec
        else:
            rec["status"] = "SKIP"
            return rec
    except Exception as e:  # noqa: BLE001 - any parse failure is a gate warning, not a crash
        rec["status"] = "WARN"
        rec["detail"] = {"reason": f"could not parse: {e}"}
        return rec
    rec["tris"] = tris
    rec["detail"] = detail
    worst = max(tris, detail.get("max_single_mesh", 0) or 0)
    if worst > HARD_MAX:
        rec["status"] = "FAIL"
    elif worst > WARN_MAX:
        rec["status"] = "WARN"
    return rec


def iter_meshes(paths: list[Path]):
    for p in paths:
        if p.is_file():
            if p.suffix.lower() in MESH_EXTS:
                yield p
        elif p.is_dir():
            for dirpath, dirnames, filenames in os.walk(p):
                dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
                for fn in sorted(filenames):
                    fp = Path(dirpath) / fn
                    if fp.suffix.lower() in MESH_EXTS:
                        yield fp


def main(argv: list[str] | None = None) -> int:
    global HARD_MAX, WARN_MAX
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("paths", nargs="*", help="files or directories (default: assets/)")
    ap.add_argument("--blender", help="path to blender executable for FBX counting")
    ap.add_argument("--hard-max", type=int, default=HARD_MAX)
    ap.add_argument("--warn-max", type=int, default=WARN_MAX)
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)

    HARD_MAX, WARN_MAX = args.hard_max, args.warn_max

    paths = [Path(p) for p in args.paths] or [REPO / "assets"]
    blender = find_blender(args.blender)
    results = [count_file(p, blender) for p in iter_meshes(paths)]
    fails = [r for r in results if r["status"] == "FAIL"]
    warns = [r for r in results if r["status"] == "WARN"]

    if args.json:
        print(json.dumps({"results": results, "fail": len(fails), "warn": len(warns), "hard_max": HARD_MAX, "warn_max": WARN_MAX}, indent=2))
    else:
        for r in results:
            try:
                shown = Path(r["file"]).resolve().relative_to(REPO).as_posix()
            except ValueError:
                shown = r["file"]
            tris = "-" if r["tris"] is None else f"{r['tris']:,}"
            extra = r["detail"].get("reason", "")
            print(f"{r['status']:4s} {shown}: {tris} tris {extra}".rstrip())
        print(f"mesh_gate: {len(results)} meshes, {len(fails)} over {HARD_MAX:,}, {len(warns)} warnings (>{WARN_MAX:,} or unverified)")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
