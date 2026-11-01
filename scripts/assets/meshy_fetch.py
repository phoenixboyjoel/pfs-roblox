#!/usr/bin/env python3
"""meshy_fetch.py - generate a 3D model with Meshy (text-to-3D v2 or image-to-3D v1) and download the GLB.

Key from env MESHY_API_KEY only (Meshy Pro or higher: outputs are "Private & Customer owned";
the free tier is CC BY 4.0 and has no API - playbook A-5).

    export MESHY_API_KEY=...
    python3 scripts/assets/meshy_fetch.py text "low poly wooden treasure crate, game prop, flat colors" --name crate
    python3 scripts/assets/meshy_fetch.py text "..." --name crate --no-refine          # untextured preview only
    python3 scripts/assets/meshy_fetch.py image https://example.com/ref.png --name mascot
    python3 scripts/assets/meshy_fetch.py image ./ref.png --name mascot                 # local file -> data URI
    python3 scripts/assets/meshy_fetch.py text "..." --name crate --dry-run

Output: assets/raw/<name>.glb (+ <name>.meshy.json with the task record for the ledger).
Then: decimate.py -> mesh_gate -> upload.py (see scripts/assets/README.md).

Endpoints (verified from docs.meshy.ai, Oct 31 2026):
  POST https://api.meshy.ai/openapi/v2/text-to-3d   {"mode":"preview","prompt":...}  -> {"result": "<task id>"}
  POST https://api.meshy.ai/openapi/v2/text-to-3d   {"mode":"refine","preview_task_id":...}
  GET  https://api.meshy.ai/openapi/v2/text-to-3d/<id>   status PENDING|IN_PROGRESS|SUCCEEDED|FAILED|CANCELED, model_urls.glb
  POST https://api.meshy.ai/openapi/v1/image-to-3d  {"image_url":...}
  GET  https://api.meshy.ai/openapi/v1/image-to-3d/<id>
Prompt rules: no brand names, protected characters or real people (A-6 and Roblox's IP guidance).
"""
from __future__ import annotations

import argparse
import base64
import json
import mimetypes
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
RAW_DIR = REPO / "assets" / "raw"
BASE = "https://api.meshy.ai"
ENV_KEY = "MESHY_API_KEY"
TERMINAL = {"SUCCEEDED", "FAILED", "CANCELED"}
BANNED_PROMPT_TERMS = ["skibidi", "labubu", "tralalero", "tung tung", "sahur", "bombardiro", "pokemon", "pikachu", "minecraft", "fortnite", "sonic", "mario", "disney", "marvel", "mrbeast", "squid game", "blue lock"]


def key() -> str:
    k = os.environ.get(ENV_KEY, "").strip()
    if not k:
        raise SystemExit(f"error: set {ENV_KEY} in the environment")
    return k


def call(method: str, path: str, body: dict | None, dry_run: bool, api_key: str | None) -> dict:
    url = BASE + path
    data = json.dumps(body).encode() if body is not None else None
    headers = {"Authorization": f"Bearer {api_key or 'dry'}", "Content-Type": "application/json", "Accept": "application/json"}
    if dry_run:
        print(f"[dry-run] {method} {url}")
        if body is not None:
            print(f"[dry-run]   body: {json.dumps(body)}")
        return {}
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    for attempt in range(1, 6):
        try:
            with urllib.request.urlopen(req, timeout=120) as resp:
                return json.loads(resp.read().decode("utf-8") or "{}")
        except urllib.error.HTTPError as e:
            text = e.read().decode("utf-8", errors="replace") if e.fp else ""
            if e.code in (429, 500, 502, 503, 504) and attempt < 5:
                wait = 2**attempt
                print(f"  {e.code} - retrying in {wait}s")
                time.sleep(wait)
                continue
            if e.code == 401:
                raise SystemExit("error: 401 from Meshy - bad MESHY_API_KEY (API needs a Pro or higher plan)")
            if e.code == 402:
                raise SystemExit("error: 402 from Meshy - out of credits")
            raise SystemExit(f"error: HTTP {e.code} {text[:400]}")
    raise SystemExit("error: Meshy unreachable after retries")


def wait_for(path: str, dry_run: bool, api_key: str | None, timeout: int = 1800) -> dict:
    if dry_run:
        print(f"[dry-run] would poll GET {BASE}{path} until SUCCEEDED")
        return {"status": "SUCCEEDED", "model_urls": {"glb": "<glb url>"}, "id": "dry"}
    start = time.monotonic()
    while True:
        task = call("GET", path, None, dry_run, api_key)
        status = task.get("status")
        print(f"  {status} {task.get('progress', 0)}%")
        if status in TERMINAL:
            return task
        if time.monotonic() - start > timeout:
            raise SystemExit(f"error: Meshy task {path} timed out after {timeout}s")
        time.sleep(10)


def download(url: str, dst: Path, dry_run: bool) -> None:
    if dry_run:
        print(f"[dry-run] would download {url} -> {dst}")
        return
    dst.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(url, timeout=600) as resp, dst.open("wb") as fh:
        while True:
            chunk = resp.read(1 << 20)
            if not chunk:
                break
            fh.write(chunk)


def image_to_url(arg: str) -> str:
    if arg.startswith("http://") or arg.startswith("https://") or arg.startswith("data:"):
        return arg
    p = Path(arg)
    if not p.is_file():
        raise SystemExit(f"error: image not found: {p}")
    mime = mimetypes.guess_type(str(p))[0] or "image/png"
    return f"data:{mime};base64," + base64.b64encode(p.read_bytes()).decode("ascii")


def check_prompt(prompt: str) -> None:
    low = prompt.lower()
    hits = [t for t in BANNED_PROMPT_TERMS if t in low]
    if hits:
        raise SystemExit(f"error: prompt contains banned IP/meme terms {hits} (playbook A-6); use original creatures with original names")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("mode", choices=["text", "image"])
    ap.add_argument("input", help="prompt text (text mode) or image URL / local path (image mode)")
    ap.add_argument("--name", required=True, help="output stem under assets/raw/")
    ap.add_argument("--out-dir", default=str(RAW_DIR))
    ap.add_argument("--target-polycount", type=int, default=30000, help="Meshy remesh target; decimate.py cuts further")
    ap.add_argument("--ai-model", default="latest")
    ap.add_argument("--no-refine", action="store_true", help="text mode: stop after the untextured preview")
    ap.add_argument("--no-pbr", action="store_true")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args(argv)

    api_key = None if args.dry_run else key()
    out_dir = Path(args.out_dir)
    glb_path = out_dir / f"{args.name}.glb"
    record: dict = {"mode": args.mode, "name": args.name, "input": args.input if args.mode == "text" else "<image>", "tasks": []}

    if args.mode == "text":
        check_prompt(args.input)
        body = {
            "mode": "preview",
            "prompt": args.input,
            "ai_model": args.ai_model,
            "should_remesh": True,
            "target_polycount": args.target_polycount,
            "topology": "triangle",
            "target_formats": ["glb"],
        }
        resp = call("POST", "/openapi/v2/text-to-3d", body, args.dry_run, api_key)
        task_id = resp.get("result", "dry")
        print(f"preview task: {task_id}")
        task = wait_for(f"/openapi/v2/text-to-3d/{task_id}", args.dry_run, api_key)
        record["tasks"].append({"preview": task_id, "status": task.get("status")})
        if task.get("status") != "SUCCEEDED":
            print(json.dumps(task.get("task_error"), indent=2))
            return 1
        final = task
        if not args.no_refine:
            body = {"mode": "refine", "preview_task_id": task_id, "enable_pbr": not args.no_pbr, "target_formats": ["glb"]}
            resp = call("POST", "/openapi/v2/text-to-3d", body, args.dry_run, api_key)
            refine_id = resp.get("result", "dry")
            print(f"refine task: {refine_id}")
            final = wait_for(f"/openapi/v2/text-to-3d/{refine_id}", args.dry_run, api_key)
            record["tasks"].append({"refine": refine_id, "status": final.get("status")})
            if final.get("status") != "SUCCEEDED":
                print(json.dumps(final.get("task_error"), indent=2))
                return 1
    else:
        body = {
            "image_url": image_to_url(args.input),
            "ai_model": args.ai_model,
            "should_remesh": True,
            "target_polycount": args.target_polycount,
            "topology": "triangle",
            "should_texture": True,
            "enable_pbr": not args.no_pbr,
            "target_formats": ["glb"],
        }
        resp = call("POST", "/openapi/v1/image-to-3d", body, args.dry_run, api_key)
        task_id = resp.get("result", "dry")
        print(f"image-to-3d task: {task_id}")
        final = wait_for(f"/openapi/v1/image-to-3d/{task_id}", args.dry_run, api_key)
        record["tasks"].append({"image_to_3d": task_id, "status": final.get("status")})
        if final.get("status") != "SUCCEEDED":
            print(json.dumps(final.get("task_error"), indent=2))
            return 1

    glb_url = (final.get("model_urls") or {}).get("glb")
    if not glb_url:
        print("error: task succeeded but no glb url in model_urls", file=sys.stderr)
        return 1
    download(glb_url, glb_path, args.dry_run)
    record["glb"] = str(glb_path)
    record["meshy_task_id"] = final.get("id")
    record["license"] = "Meshy (customer-owned, Pro+)"
    record["fetched_at"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    if not args.dry_run:
        (out_dir / f"{args.name}.meshy.json").write_text(json.dumps(record, indent=2), encoding="utf-8")
        print(f"saved {glb_path}  (record: {out_dir / (args.name + '.meshy.json')})")
        print("next: python3 scripts/assets/decimate.py " + str(glb_path))
    return 0


if __name__ == "__main__":
    sys.exit(main())
