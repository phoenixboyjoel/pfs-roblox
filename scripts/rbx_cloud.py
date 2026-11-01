#!/usr/bin/env python3
"""rbx_cloud.py - Roblox Open Cloud client for pfs-roblox (stdlib only, Python 3.11+).

API key comes ONLY from the environment variable ROBLOX_OPEN_CLOUD_KEY (ARCHITECTURE section 8).
Never pass it as a flag, never read it from a file in the repo.

Subcommands
  publish    upload build/<slug>.rbxl as a Saved or Published place version
  settings   PATCH universe settings (visibility, age rating, platforms, social links, ...)
  restart    restart servers after a publish
  smoke      run a Luau Execution task against the place, poll, print logs
  logs       fetch logs of an existing Luau Execution task by its resource path
  assets     upload an asset (Model/Decal/Audio/...) and poll moderation
  game-info  public stats (visits/playing/votes) - no key needed

Examples
  export ROBLOX_OPEN_CLOUD_KEY=...                      # PowerShell: $env:ROBLOX_OPEN_CLOUD_KEY="..."
  python scripts/rbx_cloud.py publish --game steal-eggs --mode saved
  python scripts/rbx_cloud.py publish --game steal-eggs --mode published --file build/steal-eggs.rbxl
  python scripts/rbx_cloud.py settings --universe 123 --patch '{"visibility":"PRIVATE"}'
  python scripts/rbx_cloud.py settings --universe 123 --patch '{"ageRating":"AGE_RATING_ALL","desktopEnabled":true,"mobileEnabled":true,"tabletEnabled":true,"consoleEnabled":true,"vrEnabled":false}'
  python scripts/rbx_cloud.py restart --universe 123
  python scripts/rbx_cloud.py smoke --game steal-eggs --script scripts/smoke/boot.luau
  python scripts/rbx_cloud.py smoke --universe 123 --place 456 --version 7 --script scripts/smoke/boot.luau --timeout 300
  python scripts/rbx_cloud.py logs --task universes/123/places/456/luau-execution-session-tasks/<id>
  python scripts/rbx_cloud.py assets upload --file assets/out/crate.glb --type Model --name "PFS Crate" --description "prop" --creator-user-id 4744569863
  python scripts/rbx_cloud.py game-info --universe 10563114921
  python scripts/rbx_cloud.py --dry-run publish --game steal-eggs --mode saved

Every mutating call writes a JSON record to build/logs/<timestamp>-<cmd>.json (read by scorecard.py).

Required key scopes (create at create.roblox.com/dashboard/credentials):
  publish  universe-places:write      settings/restart  universe:write
  smoke    universe.place.luau-execution-session:write   assets  asset:read + asset:write

Endpoint facts below were verified against create.roblox.com/docs/cloud/reference (Oct 31 2026)
and the OpenAPI spec at Roblox/creator-docs cloud.docs.json. Anything marked TODO_VERIFY was not.
"""
from __future__ import annotations

import argparse
import datetime as _dt
import io
import json
import mimetypes
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
BASE = "https://apis.roblox.com"
GAMES_BASE = "https://games.roblox.com"
ENV_KEY = "ROBLOX_OPEN_CLOUD_KEY"
LOG_DIR = REPO / "build" / "logs"

MAX_RETRIES = 5
BACKOFF_BASE = 2.0  # seconds; 2,4,8,16,32
LUAU_TASKS_PER_MINUTE = 5  # documented rate limit for creating execution tasks

# Universe PATCH fields accepted by /cloud/v2/universes/{id} (verified from the Universe model).
UNIVERSE_FIELDS = {
    "displayName",
    "description",
    "visibility",
    "facebookSocialLink",
    "twitterSocialLink",
    "youtubeSocialLink",
    "twitchSocialLink",
    "discordSocialLink",
    "robloxGroupSocialLink",
    "guildedSocialLink",
    "voiceChatEnabled",
    "ageRating",
    "privateServerPriceRobux",
    "desktopEnabled",
    "mobileEnabled",
    "tabletEnabled",
    "consoleEnabled",
    "vrEnabled",
}
VISIBILITY_VALUES = {"PUBLIC", "PRIVATE"}
AGE_RATING_VALUES = {"AGE_RATING_ALL", "AGE_RATING_9_PLUS", "AGE_RATING_13_PLUS", "AGE_RATING_17_PLUS"}

# Assets API content types (verified from cloud/guides/usage-assets).
ASSET_CONTENT_TYPES = {
    ".rbxm": "model/x-rbxm",
    ".rbxmx": "model/x-rbxm",
    ".fbx": "model/fbx",
    ".gltf": "model/gltf+json",
    ".glb": "model/gltf-binary",
    ".mp3": "audio/mpeg",
    ".ogg": "audio/ogg",
    ".wav": "audio/wav",
    ".flac": "audio/flac",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".bmp": "image/bmp",
    ".tga": "image/tga",
    ".mp4": "video/mp4",
    ".mov": "video/mov",
}
ASSET_TYPES = {"Model", "Decal", "Image", "Audio", "Video", "Animation", "Mesh"}


# ============================================================================================
# errors / transport
# ============================================================================================
class CloudError(Exception):
    def __init__(self, status: int, message: str, body: str = ""):
        super().__init__(f"HTTP {status}: {message}")
        self.status = status
        self.body = body


def explain_status(status: int, body: str) -> str:
    if status == 401:
        return "401 Unauthorized: the API key is missing, expired, or not valid for this operation (check ROBLOX_OPEN_CLOUD_KEY and the key's expiry)."
    if status == 403:
        return "403 Forbidden: the key lacks the scope for this call or is not allowed on this universe/place (check scopes and 'restrict by experience' on the key; for publish: 'Publish not allowed on place')."
    if status == 404:
        return "404 Not Found: universe/place/asset id is wrong or the key's creator has no access."
    if status == 409:
        return "409 Conflict: place is not part of the universe, or the place is open in Team Create."
    if status == 429:
        return "429 Too Many Requests: rate limited (publish 30/min, luau tasks 5/min + 10 concurrent, assets ops 300/min)."
    return f"HTTP {status}: {body[:400]}"


class Transport:
    """urllib-based HTTP with retries. Replaceable by a fake in tests."""

    def __init__(self, dry_run: bool = False, sleep=time.sleep, log=print):
        self.dry_run = dry_run
        self.sleep = sleep
        self.log = log

    def request(self, method: str, url: str, headers: dict | None = None, data: bytes | None = None, timeout: int = 120) -> tuple[int, dict, bytes]:
        headers = dict(headers or {})
        if self.dry_run:
            self.log(f"[dry-run] {method} {url}")
            for k, v in headers.items():
                shown = "<redacted>" if is_secret_header(k) else v
                self.log(f"[dry-run]   {k}: {shown}")
            if data is not None:
                preview = data[:600].decode("utf-8", errors="replace")
                self.log(f"[dry-run]   body: {len(data)} bytes {preview!r}{'...' if len(data) > 600 else ''}")
            return 200, {}, b"{}"
        attempt = 0
        while True:
            attempt += 1
            req = urllib.request.Request(url, data=data, headers=headers, method=method)
            try:
                with urllib.request.urlopen(req, timeout=timeout) as resp:
                    return resp.status, dict(resp.headers), resp.read()
            except urllib.error.HTTPError as e:
                body = e.read().decode("utf-8", errors="replace") if e.fp else ""
                if e.code in (429, 500, 502, 503, 504) and attempt < MAX_RETRIES:
                    wait = BACKOFF_BASE ** attempt
                    retry_after = e.headers.get("Retry-After") if e.headers else None
                    if retry_after and retry_after.isdigit():
                        wait = max(wait, int(retry_after))
                    self.log(f"  {e.code} on {method} {url} - retry {attempt}/{MAX_RETRIES - 1} in {wait:.0f}s")
                    self.sleep(wait)
                    continue
                raise CloudError(e.code, explain_status(e.code, body), body) from None
            except urllib.error.URLError as e:
                if attempt < MAX_RETRIES:
                    wait = BACKOFF_BASE ** attempt
                    self.log(f"  network error {e.reason} - retry {attempt}/{MAX_RETRIES - 1} in {wait:.0f}s")
                    self.sleep(wait)
                    continue
                raise CloudError(0, f"network error: {e.reason}") from None


def api_key() -> str:
    key = os.environ.get(ENV_KEY, "").strip()
    if not key:
        raise SystemExit(f"error: set {ENV_KEY} in the environment (never in a file in the repo)")
    return key


def json_request(t: Transport, method: str, url: str, body: dict | None = None, key: str | None = None, extra_headers: dict | None = None) -> dict:
    headers = {"Accept": "application/json"}
    if key:
        headers["x-api-key"] = key
    data = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    headers.update(extra_headers or {})
    status, _, raw = t.request(method, url, headers, data)
    if not raw:
        return {}
    try:
        return json.loads(raw.decode("utf-8"))
    except json.JSONDecodeError:
        return {"_raw": raw.decode("utf-8", errors="replace"), "_status": status}


def write_log(cmd: str, record: dict) -> Path | None:
    if record.get("dry_run"):
        return None
    try:
        LOG_DIR.mkdir(parents=True, exist_ok=True)
        ts = _dt.datetime.now(_dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        p = LOG_DIR / f"{ts}-{cmd}.json"
        record = {"cmd": cmd, "at": ts, **record}
        p.write_text(json.dumps(record, indent=2), encoding="utf-8")
        return p
    except OSError:
        return None


# ============================================================================================
# pure helpers (unit-tested)
# ============================================================================================
# GameConfig uses camelCase (`universeId = 0` in GameConfig.game and Config.defaults); older
# configs used PascalCase. Accept both; the first assignment in the file wins.
_CFG_RE = {
    "universe": re.compile(r"\b[Uu]niverseId\s*=\s*(\d+)"),
    "place": re.compile(r"\b[Pp]laceId\s*=\s*(\d+)"),
    "group": re.compile(r"\b[Gg]roupId\s*=\s*(\d+)"),
}

# Dry-run output redacts any header whose name contains one of these (case-insensitive).
_SECRET_HEADER_PARTS = ("key", "token", "auth", "secret", "cookie")


def is_secret_header(name: str) -> bool:
    """True for headers that may carry credentials (x-api-key, Authorization, X-Auth-Token...)."""
    lowered = name.lower()
    return any(part in lowered for part in _SECRET_HEADER_PARTS)


def multipart_quote(value: str) -> str:
    """Make a value safe inside a quoted multipart header parameter.

    Same rule browsers use for form-data names/filenames: percent-encode `"`, CR and LF so a
    hostile or odd filename cannot terminate the parameter or inject a header line.
    """
    return value.replace('"', "%22").replace("\r", "%0D").replace("\n", "%0A")


def parse_game_config(text: str) -> dict[str, int | None]:
    """Pull universeId / placeId / groupId (camelCase or PascalCase) out of a GameConfig.luau source."""
    out: dict[str, int | None] = {}
    for k, rx in _CFG_RE.items():
        m = rx.search(text)
        out[k] = int(m.group(1)) if m else None
    return out


def game_config_path(slug: str) -> Path:
    return REPO / "games" / slug / "src" / "shared" / "GameConfig.luau"


def resolve_ids(args) -> tuple[int, int]:
    """Universe/place from flags, else from games/<slug>/src/shared/GameConfig.luau."""
    universe = getattr(args, "universe", None)
    place = getattr(args, "place", None)
    slug = getattr(args, "game", None)
    if (universe is None or place is None) and slug:
        p = game_config_path(slug)
        if not p.is_file():
            raise SystemExit(f"error: {p} not found; pass --universe/--place")
        cfg = parse_game_config(p.read_text(encoding="utf-8"))
        universe = universe if universe is not None else cfg["universe"]
        place = place if place is not None else cfg["place"]
    if universe is None or place is None:
        raise SystemExit("error: universe and place ids are required (flags or GameConfig.luau with UniverseId = n / PlaceId = n)")
    if universe == 0 or place == 0:
        raise SystemExit("error: UniverseId/PlaceId are 0 - publish the place once in Studio to mint them (owner gate), then update GameConfig.luau")
    return int(universe), int(place)


def build_update_mask(patch: dict) -> str:
    """Top-level keys of the patch, comma-joined, validated against the Universe model."""
    if not isinstance(patch, dict) or not patch:
        raise ValueError("patch must be a non-empty JSON object")
    unknown = sorted(k for k in patch if k not in UNIVERSE_FIELDS)
    if unknown:
        raise ValueError(f"unknown universe field(s): {', '.join(unknown)}; allowed: {', '.join(sorted(UNIVERSE_FIELDS))}")
    if "visibility" in patch and patch["visibility"] not in VISIBILITY_VALUES:
        raise ValueError(f"visibility must be one of {sorted(VISIBILITY_VALUES)}")
    if "ageRating" in patch and patch["ageRating"] not in AGE_RATING_VALUES:
        raise ValueError(f"ageRating must be one of {sorted(AGE_RATING_VALUES)}")
    for k, v in patch.items():
        if k.endswith("SocialLink") and v is not None and (not isinstance(v, dict) or not {"title", "uri"} <= set(v)):
            raise ValueError(f"{k} must be an object with 'title' and 'uri' (or null to remove)")
    return ",".join(patch.keys())


def encode_multipart(fields: dict[str, tuple[str, bytes, str]], boundary: str | None = None) -> tuple[bytes, str]:
    """Build a multipart/form-data body by hand.

    fields: name -> (filename or "", content bytes, content-type)
    Returns (body, content_type_header_value).
    """
    boundary = boundary or ("pfs" + uuid.uuid4().hex)
    buf = io.BytesIO()
    for name, (filename, content, ctype) in fields.items():
        buf.write(f"--{boundary}\r\n".encode())
        disp = f'Content-Disposition: form-data; name="{multipart_quote(name)}"'
        if filename:
            disp += f'; filename="{multipart_quote(filename)}"'
        buf.write((disp + "\r\n").encode())
        buf.write(f"Content-Type: {ctype}\r\n\r\n".encode())
        buf.write(content)
        buf.write(b"\r\n")
    buf.write(f"--{boundary}--\r\n".encode())
    return buf.getvalue(), f"multipart/form-data; boundary={boundary}"


def asset_content_type(path: Path, asset_type: str) -> str:
    ext = path.suffix.lower()
    if ext in ASSET_CONTENT_TYPES:
        return ASSET_CONTENT_TYPES[ext]
    guess, _ = mimetypes.guess_type(str(path))
    return guess or "application/octet-stream"


def poll(fetch, is_done, *, interval: float, timeout: float, sleep=time.sleep, now=time.monotonic, on_tick=None):
    """Generic poll loop: call fetch() until is_done(result) or timeout. Returns the last result.

    Raises TimeoutError. Pure apart from the injected sleep/now (tested with fakes).
    """
    start = now()
    while True:
        result = fetch()
        if is_done(result):
            return result
        if on_tick:
            on_tick(result)
        if now() - start > timeout:
            raise TimeoutError(f"poll timed out after {timeout:.0f}s")
        sleep(interval)


def task_create_url(universe: int, place: int, version: int | None) -> str:
    base = f"{BASE}/cloud/v2/universes/{universe}/places/{place}/"
    if version:
        base += f"versions/{version}/"
    return base + "luau-execution-session-tasks"


def task_logs_url(task_path: str) -> str:
    return f"{BASE}/cloud/v2/{task_path}/logs"


def flatten_logs(logs_response: dict) -> list[str]:
    """ListLuauExecutionSessionTaskLogsResponse -> list of message strings (FLAT view)."""
    out: list[str] = []
    for entry in logs_response.get("luauExecutionSessionTaskLogs", []) or []:
        for m in entry.get("messages", []) or []:
            out.append(m if isinstance(m, str) else json.dumps(m))
        for sm in entry.get("structuredMessages", []) or []:
            out.append(f"[{sm.get('messageType', '?')}] {sm.get('message', '')}")
    return out


def summarize_game_info(games: list[dict], votes: list[dict]) -> list[dict]:
    vmap = {v.get("id"): v for v in votes}
    rows = []
    for g in games:
        v = vmap.get(g.get("id"), {})
        up, down = v.get("upVotes", 0) or 0, v.get("downVotes", 0) or 0
        rows.append(
            {
                "universeId": g.get("id"),
                "rootPlaceId": g.get("rootPlaceId"),
                "name": g.get("name"),
                "creator": (g.get("creator") or {}).get("name"),
                "creatorType": (g.get("creator") or {}).get("type"),
                "created": g.get("created"),
                "updated": g.get("updated"),
                "visits": g.get("visits"),
                "playing": g.get("playing"),
                "maxPlayers": g.get("maxPlayers"),
                "favorites": g.get("favoritedCount"),
                "upVotes": up,
                "downVotes": down,
                "likeRatio": round(up / (up + down), 4) if (up + down) else None,
                "avatarType": g.get("universeAvatarType"),
                "genre": g.get("genre_l1"),
            }
        )
    return rows


# ============================================================================================
# subcommands
# ============================================================================================
def cmd_publish(args, t: Transport) -> int:
    universe, place = resolve_ids(args)
    slug = args.game or f"u{universe}-p{place}"
    file = Path(args.file) if args.file else REPO / "build" / f"{slug}.rbxl"
    if not file.is_file() and not t.dry_run:
        raise SystemExit(f"error: {file} not found - run `bash scripts/rbx_check.sh` (rojo build) first")
    data = file.read_bytes() if file.is_file() else b""
    version_type = "Published" if args.mode == "published" else "Saved"
    ctype = "application/xml" if file.suffix.lower() == ".rbxlx" else "application/octet-stream"
    url = f"{BASE}/universes/v1/{universe}/places/{place}/versions?versionType={version_type}"
    print(f"publish: {file} ({len(data):,} bytes) -> universe {universe} place {place} as {version_type}")
    headers = {"x-api-key": api_key() if not t.dry_run else "dry", "Content-Type": ctype, "Accept": "application/json"}
    status, _, raw = t.request("POST", url, headers, data, timeout=600)
    resp = json.loads(raw.decode("utf-8") or "{}") if raw else {}
    version = resp.get("versionNumber")
    print(f"versionNumber: {version}")
    log = write_log("publish", {"game": args.game, "universe": universe, "place": place, "mode": version_type, "file": str(file), "bytes": len(data), "versionNumber": version, "dry_run": t.dry_run})
    if log:
        print(f"log: {log.relative_to(REPO)}")
    return 0


def cmd_settings(args, t: Transport) -> int:
    try:
        patch = json.loads(args.patch)
    except json.JSONDecodeError as e:
        raise SystemExit(f"error: --patch is not valid JSON: {e}")
    try:
        mask = build_update_mask(patch)
    except ValueError as e:
        raise SystemExit(f"error: {e}")
    url = f"{BASE}/cloud/v2/universes/{args.universe}?updateMask={urllib.parse.quote(mask)}"
    print(f"settings: PATCH universe {args.universe} updateMask={mask}")
    resp = json_request(t, "PATCH", url, patch, key=api_key() if not t.dry_run else "dry")
    print(json.dumps(resp, indent=2))
    write_log("settings", {"universe": args.universe, "patch": patch, "updateMask": mask, "response": resp, "dry_run": t.dry_run})
    return 0


def cmd_restart(args, t: Transport) -> int:
    body: dict = {}
    if args.close_all_versions:
        body["closeAllVersions"] = True
    if args.bleed_off_minutes:
        body["bleedOffServers"] = True
        body["bleedOffDurationMinutes"] = max(1, min(60, args.bleed_off_minutes))
    url = f"{BASE}/cloud/v2/universes/{args.universe}:restartServers"
    print(f"restart: universe {args.universe} body={json.dumps(body)}")
    resp = json_request(t, "POST", url, body, key=api_key() if not t.dry_run else "dry")
    print(json.dumps(resp, indent=2) if resp else "ok (empty response)")
    write_log("restart", {"universe": args.universe, "body": body, "response": resp, "dry_run": t.dry_run})
    return 0


def _print_logs(t: Transport, key: str, task_path: str) -> list[str]:
    logs = json_request(t, "GET", task_logs_url(task_path), key=key)
    lines = flatten_logs(logs)
    print("---- task logs ----")
    for ln in lines:
        print(ln)
    if not lines:
        print("(no log output)")
    print("-------------------")
    return lines


def cmd_smoke(args, t: Transport) -> int:
    universe, place = resolve_ids(args)
    script_path = Path(args.script)
    if not script_path.is_file():
        raise SystemExit(f"error: script not found: {script_path}")
    script = script_path.read_text(encoding="utf-8")
    key = api_key() if not t.dry_run else "dry"
    url = task_create_url(universe, place, args.version)
    body: dict = {"script": script}
    if args.timeout:
        body["timeout"] = f"{int(args.timeout)}s"
    print(f"smoke: creating Luau Execution task on universe {universe} place {place}" + (f" version {args.version}" if args.version else " (latest)") + f" ({len(script):,} chars)")
    task = json_request(t, "POST", url, body, key=key)
    if t.dry_run:
        print("[dry-run] would poll task state, then GET .../logs")
        return 0
    task_path = task.get("path")
    if not task_path:
        print(json.dumps(task, indent=2))
        raise SystemExit("error: create task returned no path")
    print(f"task: {task_path}  state={task.get('state')}")
    # 5 tasks/minute: be polite between create and first poll, and between polls (GET is 200/min).
    get_url = f"{BASE}/cloud/v2/{task_path}"

    def fetch():
        return json_request(t, "GET", get_url, key=key)

    def done(r):
        return r.get("state") in ("COMPLETE", "FAILED", "CANCELLED")

    try:
        result = poll(fetch, done, interval=3.0, timeout=(args.timeout or 300) + 60, on_tick=lambda r: print(f"  ...{r.get('state')}"))
    except TimeoutError as e:
        print(f"error: {e}")
        _print_logs(t, key, task_path)
        return 2
    state = result.get("state")
    print(f"state: {state}")
    lines = _print_logs(t, key, task_path)
    rc = 0
    if state == "COMPLETE":
        out = (result.get("output") or {}).get("results")
        print(f"results: {json.dumps(out)}")
    else:
        err = result.get("error") or {}
        print(f"error: {err.get('code')} {err.get('message')}")
        rc = 1
    write_log("smoke", {"game": args.game, "universe": universe, "place": place, "version": args.version, "script": str(script_path), "task": task_path, "state": state, "results": (result.get("output") or {}).get("results"), "error": result.get("error"), "log_lines": lines})
    # honor the 5/min limit if someone chains smoke calls in a loop
    time.sleep(60.0 / LUAU_TASKS_PER_MINUTE)
    return rc


def cmd_logs(args, t: Transport) -> int:
    key = api_key() if not t.dry_run else "dry"
    task_path = args.task.strip().removeprefix(f"{BASE}/cloud/v2/").strip("/")
    task = json_request(t, "GET", f"{BASE}/cloud/v2/{task_path}", key=key)
    print(f"state: {task.get('state')}")
    _print_logs(t, key, task_path)
    if task.get("error"):
        print(f"error: {json.dumps(task['error'])}")
    return 0


def cmd_assets_upload(args, t: Transport) -> int:
    file = Path(args.file)
    if not file.is_file():
        raise SystemExit(f"error: file not found: {file}")
    if args.type not in ASSET_TYPES:
        raise SystemExit(f"error: --type must be one of {sorted(ASSET_TYPES)}")
    if not args.creator_user_id and not args.creator_group_id:
        raise SystemExit("error: pass --creator-user-id or --creator-group-id")
    if len(args.description or "") > 1000:
        raise SystemExit("error: description must be <= 1000 chars")
    creator = {"userId": str(args.creator_user_id)} if args.creator_user_id else {"groupId": str(args.creator_group_id)}
    request = {
        "assetType": args.type,
        "displayName": args.name,
        "description": args.description or "",
        "creationContext": {"creator": creator},
    }
    if args.expected_price is not None:
        # TODO_VERIFY: expectedPrice is in the CreationContext model but its exact semantics for
        # over-quota audio uploads were not confirmed against a live upload.
        request["creationContext"]["expectedPrice"] = int(args.expected_price)
    if file.suffix.lower() not in ASSET_CONTENT_TYPES:
        raise SystemExit(f"error: {file.suffix} is not an Assets API upload format; Models take .fbx/.glb/.gltf/.rbxm, images .png/.jpg, audio .mp3/.ogg/.wav/.flac (convert .obj with scripts/assets/decimate.py --export glb)")
    content = file.read_bytes()
    ctype = asset_content_type(file, args.type)
    body, header = encode_multipart(
        {
            "request": ("", json.dumps(request).encode("utf-8"), "application/json"),
            "fileContent": (file.name, content, ctype),
        }
    )
    key = api_key() if not t.dry_run else "dry"
    print(f"assets upload: {file} ({len(content):,} bytes, {ctype}) as {args.type} '{args.name}' creator={creator}")
    status, _, raw = t.request("POST", f"{BASE}/assets/v1/assets", {"x-api-key": key, "Content-Type": header, "Accept": "application/json"}, body, timeout=600)
    op = json.loads(raw.decode("utf-8") or "{}") if raw else {}
    if t.dry_run:
        return 0
    op_path = op.get("path") or (f"operations/{op['operationId']}" if op.get("operationId") else None)
    if not op_path:
        print(json.dumps(op, indent=2))
        raise SystemExit("error: upload returned no operation path")
    op_id = op_path.rsplit("/", 1)[-1]
    print(f"operation: {op_id}")

    def fetch():
        return json_request(t, "GET", f"{BASE}/assets/v1/operations/{op_id}", key=key)

    try:
        result = poll(fetch, lambda r: bool(r.get("done")), interval=3.0, timeout=args.timeout, on_tick=lambda r: print("  ...pending"))
    except TimeoutError as e:
        raise SystemExit(f"error: {e} (operation {op_id}); re-check later with the Assets API")
    if result.get("error"):
        print(json.dumps(result["error"], indent=2))
        write_log("assets-upload", {"file": str(file), "request": request, "operation": op_id, "error": result["error"]})
        return 1
    resp = result.get("response") or {}
    asset_id = resp.get("assetId")
    moderation = (resp.get("moderationResult") or {}).get("moderationState", "Unknown")
    print(f"assetId: {asset_id}")
    print(f"moderation: {moderation}")
    # machine-readable line for scripts/assets/upload.py
    print(f"RESULT|{asset_id}|{moderation}|{args.type}|{args.name}")
    write_log("assets-upload", {"file": str(file), "request": request, "operation": op_id, "assetId": asset_id, "moderation": moderation, "response": resp})
    return 0 if moderation != "Rejected" else 1


def cmd_game_info(args, t: Transport) -> int:
    ids = ",".join(str(u) for u in args.universe)
    games = json_request(t, "GET", f"{GAMES_BASE}/v1/games?universeIds={ids}")
    votes = json_request(t, "GET", f"{GAMES_BASE}/v1/games/votes?universeIds={ids}")
    rows = summarize_game_info(games.get("data", []) or [], votes.get("data", []) or [])
    if args.json:
        print(json.dumps(rows, indent=2))
    else:
        for r in rows:
            print(f"{r['universeId']}  {r['name']}")
            print(f"  creator: {r['creator']} ({r['creatorType']})  created: {r['created']}  updated: {r['updated']}")
            print(f"  playing: {r['playing']:,}  visits: {r['visits']:,}  favorites: {r['favorites']:,}  likes: {r['upVotes']:,}/{r['downVotes']:,} ({r['likeRatio']})  maxPlayers: {r['maxPlayers']}  avatar: {r['avatarType']}")
    if not t.dry_run:
        write_log("game-info", {"universes": args.universe, "rows": rows})
    return 0


# ============================================================================================
# CLI
# ============================================================================================
def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="rbx_cloud.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dry-run", action="store_true", help="print each request instead of sending it (no key needed)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("publish", help="upload a place version (Saved or Published)")
    p.add_argument("--game", help="games/<slug>; reads UniverseId/PlaceId from its GameConfig.luau and defaults --file to build/<slug>.rbxl")
    p.add_argument("--universe", type=int)
    p.add_argument("--place", type=int)
    p.add_argument("--mode", choices=["saved", "published"], default="saved")
    p.add_argument("--file", help=".rbxl/.rbxlx to upload")
    p.set_defaults(fn=cmd_publish)

    p = sub.add_parser("settings", help="PATCH universe settings with an auto-built updateMask")
    p.add_argument("--universe", type=int, required=True)
    p.add_argument("--patch", required=True, help="JSON object; keys become the updateMask")
    p.set_defaults(fn=cmd_settings)

    p = sub.add_parser("restart", help="restart servers (after a publish)")
    p.add_argument("--universe", type=int, required=True)
    p.add_argument("--close-all-versions", action="store_true", help="restart even servers already on the newest version")
    p.add_argument("--bleed-off-minutes", type=int, default=0, help="stop matchmaking and keep old servers up N minutes (1-60)")
    p.set_defaults(fn=cmd_restart)

    p = sub.add_parser("smoke", help="run a Luau Execution task and print its logs")
    p.add_argument("--game")
    p.add_argument("--universe", type=int)
    p.add_argument("--place", type=int)
    p.add_argument("--version", type=int, help="place version to run against (default: latest saved)")
    p.add_argument("--script", required=True, help="Luau file to run; `return` values are printed")
    p.add_argument("--timeout", type=int, default=300, help="task timeout seconds (max 300)")
    p.set_defaults(fn=cmd_smoke)

    p = sub.add_parser("logs", help="fetch logs for an existing Luau Execution task")
    p.add_argument("--task", required=True, help="task resource path, e.g. universes/1/places/2/luau-execution-session-tasks/<id>")
    p.set_defaults(fn=cmd_logs)

    p = sub.add_parser("assets", help="Assets API")
    asub = p.add_subparsers(dest="asset_cmd", required=True)
    u = asub.add_parser("upload", help="upload one asset and poll moderation")
    u.add_argument("--file", required=True)
    u.add_argument("--type", required=True, help="Model | Decal | Image | Audio | Video | Animation")
    u.add_argument("--name", required=True)
    u.add_argument("--description", default="")
    u.add_argument("--creator-user-id", type=int)
    u.add_argument("--creator-group-id", type=int)
    u.add_argument("--expected-price", type=int, default=None, help="Robux the upload may cost (audio over quota)")
    u.add_argument("--timeout", type=int, default=600, help="seconds to wait for moderation")
    u.set_defaults(fn=cmd_assets_upload)

    p = sub.add_parser("game-info", help="public visits/playing/votes for universe ids (no key)")
    p.add_argument("--universe", type=int, nargs="+", required=True)
    p.add_argument("--json", action="store_true")
    p.set_defaults(fn=cmd_game_info)
    return ap


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    t = Transport(dry_run=args.dry_run)
    try:
        return args.fn(args, t)
    except CloudError as e:
        print(f"error: {e}", file=sys.stderr)
        if e.body:
            print(e.body[:800], file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
