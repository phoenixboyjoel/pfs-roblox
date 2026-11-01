#!/usr/bin/env python3
"""ledger.py - provenance ledger for every asset ID used anywhere (ARCHITECTURE section 1, playbook A-5).

The ledger is assets/ledger.csv with this exact header:

    asset_id,kind,name,source,license,source_url,local_path,tris,uploaded_at,moderation,used_in,notes

One row per Roblox asset ID. No asset ID may appear in a game's config without a row here.

    python3 scripts/assets/ledger.py append --asset-id 123 --kind Model --name "Crate" \
        --source meshy --license "Meshy Pro (customer-owned)" --local-path assets/out/crate.glb \
        --tris 7800 --moderation Approved --used-in steal-eggs --notes "prop"
    python3 scripts/assets/ledger.py validate         # header, required fields, duplicates, license vocabulary
    python3 scripts/assets/ledger.py list [--kind Audio] [--used-in steal-eggs]
    python3 scripts/assets/ledger.py find 123         # one row as JSON

Allowed `source` values: meshy, kenney, creator-store, studio-generate, commissioned, original, roblox-library, other
Allowed `license` values must start with one of: CC0, CC BY, Meshy, Creator Store Open Use, Roblox, Commissioned, Original, Restricted
A `Restricted` license row needs a note explaining the permission.
"""
from __future__ import annotations

import argparse
import csv
import datetime as _dt
import io
import json
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
LEDGER = REPO / "assets" / "ledger.csv"
HEADER = ["asset_id", "kind", "name", "source", "license", "source_url", "local_path", "tris", "uploaded_at", "moderation", "used_in", "notes"]
SOURCES = {"meshy", "kenney", "creator-store", "studio-generate", "commissioned", "original", "roblox-library", "other"}
LICENSE_PREFIXES = ("CC0", "CC BY", "Meshy", "Creator Store Open Use", "Roblox", "Commissioned", "Original", "Restricted")
KINDS = {"Model", "Mesh", "Decal", "Image", "Audio", "Video", "Animation", "Font", "Other"}
MODERATION = {"Approved", "Reviewing", "Rejected", "Unknown", "NotUploaded"}


def read_rows(path: Path = LEDGER) -> list[dict]:
    if not path.is_file():
        return []
    with path.open("r", encoding="utf-8", newline="") as fh:
        reader = csv.DictReader(fh)
        if reader.fieldnames != HEADER:
            raise ValueError(f"ledger header mismatch: {reader.fieldnames} != {HEADER}")
        return [dict(r) for r in reader]


def write_rows(rows: list[dict], path: Path = LEDGER) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    buf = io.StringIO()
    w = csv.DictWriter(buf, fieldnames=HEADER, lineterminator="\n")
    w.writeheader()
    for r in rows:
        w.writerow({k: r.get(k, "") for k in HEADER})
    path.write_text(buf.getvalue(), encoding="utf-8")


def validate_row(r: dict) -> list[str]:
    errs: list[str] = []
    if not str(r.get("asset_id", "")).strip().isdigit():
        errs.append("asset_id must be numeric")
    if r.get("kind") not in KINDS:
        errs.append(f"kind must be one of {sorted(KINDS)}")
    if not r.get("name"):
        errs.append("name required")
    if r.get("source") not in SOURCES:
        errs.append(f"source must be one of {sorted(SOURCES)}")
    lic = r.get("license", "")
    if not lic.startswith(LICENSE_PREFIXES):
        errs.append(f"license must start with one of {LICENSE_PREFIXES}")
    if lic.startswith("Restricted") and not r.get("notes"):
        errs.append("Restricted license needs a note stating the permission")
    if lic.startswith("CC BY") and "attribution" not in (r.get("notes", "") + r.get("source_url", "")).lower():
        errs.append("CC BY needs attribution recorded in notes (where it is shown)")
    if r.get("tris") not in ("", None) and not str(r["tris"]).isdigit():
        errs.append("tris must be an integer or empty")
    if r.get("tris") and int(r["tris"]) > 20000:
        errs.append("tris > 20000 violates the mesh gate")
    if r.get("moderation") and r["moderation"] not in MODERATION:
        errs.append(f"moderation must be one of {sorted(MODERATION)}")
    return errs


def validate(rows: list[dict]) -> list[str]:
    errs: list[str] = []
    seen: dict[str, int] = {}
    for i, r in enumerate(rows, 2):  # line numbers: header is 1
        for e in validate_row(r):
            errs.append(f"ledger.csv:{i}: {e}")
        aid = r.get("asset_id", "")
        if aid in seen:
            errs.append(f"ledger.csv:{i}: duplicate asset_id {aid} (first at line {seen[aid]})")
        seen.setdefault(aid, i)
    return errs


def append(row: dict, path: Path = LEDGER) -> None:
    rows = read_rows(path) if path.is_file() else []
    row = {k: ("" if row.get(k) is None else str(row.get(k))) for k in HEADER}
    if not row["uploaded_at"]:
        row["uploaded_at"] = _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    errs = validate_row(row)
    if errs:
        raise ValueError("; ".join(errs))
    for existing in rows:
        if existing["asset_id"] == row["asset_id"]:
            raise ValueError(f"asset_id {row['asset_id']} already in ledger ({existing['name']})")
    rows.append(row)
    write_rows(rows, path)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--ledger", default=str(LEDGER))
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("append")
    for col in HEADER:
        a.add_argument("--" + col.replace("_", "-"), default="")
    sub.add_parser("validate")
    ls = sub.add_parser("list")
    ls.add_argument("--kind")
    ls.add_argument("--used-in")
    f = sub.add_parser("find")
    f.add_argument("asset_id")
    args = ap.parse_args(argv)
    path = Path(args.ledger)

    if args.cmd == "append":
        row = {col: getattr(args, col) for col in HEADER}
        try:
            append(row, path)
        except ValueError as e:
            print(f"error: {e}", file=sys.stderr)
            return 1
        print(f"appended asset {row['asset_id']} ({row['kind']} '{row['name']}') to {path}")
        return 0
    try:
        rows = read_rows(path)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    if args.cmd == "validate":
        if not path.is_file():
            print(f"error: {path} missing", file=sys.stderr)
            return 1
        errs = validate(rows)
        for e in errs:
            print(e)
        print(f"ledger: {len(rows)} rows, {len(errs)} problems")
        return 1 if errs else 0
    if args.cmd == "list":
        for r in rows:
            if args.kind and r["kind"] != args.kind:
                continue
            if args.used_in and args.used_in not in r["used_in"]:
                continue
            print(f"{r['asset_id']:>16}  {r['kind']:<9} {r['name']:<30} {r['source']:<14} {r['license']:<28} {r['moderation']:<9} {r['used_in']}")
        return 0
    if args.cmd == "find":
        for r in rows:
            if r["asset_id"] == args.asset_id:
                print(json.dumps(r, indent=2))
                return 0
        print(f"asset {args.asset_id} not in ledger", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
