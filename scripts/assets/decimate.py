#!/usr/bin/env python3
"""decimate.py - cut a mesh to a Roblox-safe triangle budget with Blender in background mode.

Playbook A-5: every MeshPart <= 20,000 triangles (hard limit, the importer rejects above it),
<= 10,000 preferred for mobile. Default target here is 8,000.

    python3 scripts/assets/decimate.py assets/raw/crate.glb                      # -> assets/raw/crate.decimated.glb
    python3 scripts/assets/decimate.py assets/raw/crate.fbx --target 6000 --export obj
    python3 scripts/assets/decimate.py assets/raw/*.glb --out-dir assets/out
    python3 scripts/assets/decimate.py x.glb --blender "C:\\Program Files\\Blender Foundation\\Blender 5.2\\blender.exe"
    python3 scripts/assets/decimate.py x.glb --dry-run                           # print the Blender command only

Blender lookup order: --blender, $BLENDER, `blender` on PATH, then the Windows default
C:\\Program Files\\Blender Foundation\\Blender 5.2\\blender.exe.

What the inline Blender script does
  1. factory-reset an empty scene, import OBJ/GLB/GLTF/FBX
  2. join nothing, keep objects separate (each becomes its own MeshPart on import)
  3. per mesh object: triangulate, then Decimate (COLLAPSE) with ratio = target / current when
     current > target; ratio is computed per object so a 3-part prop keeps proportions
  4. apply modifiers, report per-object triangle counts
  5. export GLB (default) or OBJ next to the source or into --out-dir
  6. refuse to write if any object still exceeds --hard-max (20,000) and exit 3

After decimating, run `python3 scripts/checks/mesh_gate.py <file>` (rbx_check does it for assets/).
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

BLENDER_WINDOWS = r"C:\Program Files\Blender Foundation\Blender 5.2\blender.exe"
DEFAULT_TARGET = 8_000
HARD_MAX = 20_000
SUPPORTED = {".obj", ".glb", ".gltf", ".fbx"}

BLENDER_SCRIPT = r'''
import bpy, sys, json, os
argv = sys.argv[sys.argv.index("--") + 1:]
src, dst, target, hard_max, export = argv[0], argv[1], int(argv[2]), int(argv[3]), argv[4]

bpy.ops.wm.read_factory_settings(use_empty=True)
ext = os.path.splitext(src)[1].lower()
if ext == ".fbx":
    bpy.ops.import_scene.fbx(filepath=src)
elif ext in (".glb", ".gltf"):
    bpy.ops.import_scene.gltf(filepath=src)
elif ext == ".obj":
    # TODO_VERIFY on Blender 5.2: wm.obj_import is the importer since 3.3; fall back to the legacy op.
    try:
        bpy.ops.wm.obj_import(filepath=src)
    except AttributeError:
        bpy.ops.import_scene.obj(filepath=src)
else:
    raise SystemExit("unsupported: " + ext)

def tri_count(ob):
    return sum(len(p.vertices) - 2 for p in ob.data.polygons)

report = {"before": {}, "after": {}, "ratio": {}}
meshes = [ob for ob in bpy.data.objects if ob.type == "MESH"]
total_before = sum(tri_count(ob) for ob in meshes)
for ob in meshes:
    before = tri_count(ob)
    report["before"][ob.name] = before
    bpy.context.view_layer.objects.active = ob
    ob.select_set(True)
    # triangulate first so the ratio is in triangles, not n-gons
    tri = ob.modifiers.new("PFS_Tri", "TRIANGULATE")
    bpy.ops.object.modifier_apply(modifier=tri.name)
    before = tri_count(ob)
    # share the budget across objects proportionally to their size
    share = target * (before / total_before) if total_before else target
    if before > share and before > 0:
        ratio = max(0.01, min(1.0, share / before))
        dec = ob.modifiers.new("PFS_Decimate", "DECIMATE")
        dec.decimate_type = "COLLAPSE"
        dec.ratio = ratio
        dec.use_collapse_triangulate = True
        bpy.ops.object.modifier_apply(modifier=dec.name)
        report["ratio"][ob.name] = round(ratio, 4)
    report["after"][ob.name] = tri_count(ob)
    ob.select_set(False)

total_after = sum(report["after"].values())
worst = max(report["after"].values(), default=0)
report["total_before"] = total_before
report["total_after"] = total_after
report["worst_object"] = worst
if worst > hard_max:
    print("DECIMATE_JSON " + json.dumps(report))
    raise SystemExit(3)

for ob in meshes:
    ob.select_set(True)
if export == "obj":
    bpy.ops.wm.obj_export(filepath=dst, export_selected_objects=True, export_materials=True, export_triangulated_mesh=True)
else:
    # TODO_VERIFY on Blender 5.2: export_scene.gltf kwargs (export_format/use_selection/export_apply) are the 4.x names.
    bpy.ops.export_scene.gltf(filepath=dst, export_format="GLB", use_selection=True, export_apply=True)
report["out"] = dst
print("DECIMATE_JSON " + json.dumps(report))
'''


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


def output_path(src: Path, out_dir: Path | None, export: str) -> Path:
    name = f"{src.stem}.decimated.{export}"
    return (out_dir / name) if out_dir else src.with_name(name)


def decimate_one(blender: str | None, src: Path, dst: Path, target: int, hard_max: int, export: str, dry_run: bool) -> dict:
    script = Path(tempfile.gettempdir()) / "pfs_decimate.py"
    script.write_text(BLENDER_SCRIPT, encoding="utf-8")
    cmd = [blender or "blender", "--background", "--python", str(script), "--", str(src), str(dst), str(target), str(hard_max), export]
    if dry_run:
        print("[dry-run] " + " ".join(f'"{c}"' if " " in c else c for c in cmd))
        return {"dry_run": True, "cmd": cmd}
    dst.parent.mkdir(parents=True, exist_ok=True)
    proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=1800)
    report: dict = {"exit": proc.returncode}
    for line in (proc.stdout or "").splitlines():
        if line.startswith("DECIMATE_JSON "):
            report.update(json.loads(line[len("DECIMATE_JSON ") :]))
    if "total_after" not in report:
        report["stderr"] = (proc.stderr or "")[-1500:]
    return report


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="+")
    ap.add_argument("--target", type=int, default=DEFAULT_TARGET, help=f"target triangles per file (default {DEFAULT_TARGET})")
    ap.add_argument("--hard-max", type=int, default=HARD_MAX, help=f"refuse to export above this (default {HARD_MAX})")
    ap.add_argument("--export", choices=["glb", "obj"], default="glb")
    ap.add_argument("--out-dir", help="write outputs here instead of next to the source")
    ap.add_argument("--blender", help="blender executable")
    ap.add_argument("--dry-run", action="store_true", help="print the Blender command and exit")
    args = ap.parse_args(argv)

    if args.target > args.hard_max:
        print(f"error: --target {args.target} exceeds --hard-max {args.hard_max}", file=sys.stderr)
        return 2
    blender = find_blender(args.blender)
    if not blender and not args.dry_run:
        print("error: Blender not found. Pass --blender <path>, set $BLENDER, or install Blender 5.2 at the default Windows path.", file=sys.stderr)
        return 2
    out_dir = Path(args.out_dir) if args.out_dir else None
    rc = 0
    for f in args.files:
        src = Path(f)
        if src.suffix.lower() not in SUPPORTED or not src.is_file():
            print(f"SKIP {src}: not a supported mesh file")
            continue
        dst = output_path(src, out_dir, args.export)
        rep = decimate_one(blender, src, dst, args.target, args.hard_max, args.export, args.dry_run)
        if rep.get("dry_run"):
            continue
        if rep.get("exit") == 0 and "total_after" in rep:
            print(f"OK   {src} -> {dst}: {rep['total_before']:,} -> {rep['total_after']:,} tris (worst object {rep['worst_object']:,})")
        elif rep.get("exit") == 3:
            print(f"FAIL {src}: still {rep.get('worst_object')} tris in one object after decimation; lower --target or split the mesh")
            rc = 1
        else:
            print(f"FAIL {src}: blender exit {rep.get('exit')}\n{rep.get('stderr', '')}")
            rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main())
