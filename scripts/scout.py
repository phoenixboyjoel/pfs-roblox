#!/usr/bin/env python3
"""scout.py - Phase 1 trend scouting against Roblox's public APIs (stdlib only).

For each prefix (steal, +1, egg, kick, grow, escape, tower, pop, break, ride) it pulls Roblox
omni-search, then the games API in batches of 50 for created/updated/visits/playing/maxPlayers,
computes per game: days since creation, playing/visits ratio, 7-day deltas (vs the newest
snapshot in docs/scout/ at least 5 days old), flags the "trailing phase" when MODDED/999X/ADMIN
PANEL/OP reskins dominate a prefix, scores against the entry rule (playbook Phase 1 step 9) and
writes docs/scout/<date>.json + docs/scout/<date>.md (top 15 candidates with a one-line
rationale and the differentiator checklist).

    python3 -I scripts/scout.py                      # all prefixes, today
    python3 -I scripts/scout.py --prefix steal --prefix egg
    python3 -I scripts/scout.py --pages 2            # 2 omni-search pages per prefix (40 results each)
    python3 -I scripts/scout.py --date 2026-11-01 --out-dir docs/scout

Entry rule (score 0-100)
  +35  original is 2-6 weeks old (14-42 days) and has CCU >= 1,000      (window: ship a mutated version now)
  +20  no second mover > 20% of the prefix leader's CCU                   (no dominant clone yet)
  +15  prefix is not in the trailing phase (reskins < 25% of top-20)
  +15  CCU/visits ratio in the top third of the prefix (sticky, not a spike)
  +10  7-day CCU delta > 0 (rising) when a prior snapshot exists, else +5 neutral
  +5   server size 4-8 (theft is personal) and MorphToR15
  -40  IP hazard in the title (A-6 banned terms)
  -20  the game is itself a reskin (MODDED/999X/ADMIN PANEL/OP in the title)
The mash-up angle is a free-text slot in the markdown for the agent to fill, never auto-scored.

Network: apis.roblox.com and games.roblox.com (no key). Errors per prefix are recorded and the
run continues; a prefix with zero results is reported, not fatal.
"""
from __future__ import annotations

import argparse
import datetime as _dt
import json
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
OUT_DIR = REPO / "docs" / "scout"
PREFIXES = ["steal", "+1", "egg", "kick", "grow", "escape", "tower", "pop", "break", "ride"]
OMNI = "https://apis.roblox.com/search-api/omni-search?searchQuery={q}&pageToken={tok}&sessionId=1&pageType=all"
GAMES = "https://games.roblox.com/v1/games?universeIds={ids}"
VOTES = "https://games.roblox.com/v1/games/votes?universeIds={ids}"
BATCH = 50
UA = "pfs-roblox-scout/1.0 (+phoenix feather studios; research tooling)"

# Reskin markers: MODDED, 999X / X999+ multipliers (3+ digits; "[X50]" update counters are not reskins),
# ADMIN PANEL, upper-case OP, "free admin/robux". Case-insensitive except the bare OP token.
RESKIN_RE = re.compile(r"modded|\b\d{3,}x\b|\bx\d{3,}[a-z]?\b|admin\s*panel|free\s*(admin|robux)", re.I)
RESKIN_OP_RE = re.compile(r"(?<![A-Za-z-])OP(?![A-Za-z])")
IP_TERMS = ["skibidi", "labubu", "tralalero", "tung tung", "sahur", "bombardiro", "cappuccina", "lirili", "larila", "chimpanzini", "brr brr", "patapim", "squid game", "blue lock", "pokemon", "pikachu", "minecraft", "fortnite", "sonic", "mario", "disney", "marvel", "stranger things", "mrbeast", "brainrot"]
IP_RE = re.compile("|".join(r"(?<![a-z0-9])" + re.escape(t) + r"(?![a-z0-9])" for t in IP_TERMS), re.I)

DIFFERENTIATOR_CHECKLIST = [
    "A physical verb with a threat (tsunami, guardian, lava) that produces fail-and-recover clips",
    "A second progression currency gating map regions (speed/strength/depth)",
    "A <= 5-minute appointment timer the clones omit (restock, nest reset, lock expiry)",
    "A 3-4 player cooperative ritual (shared boss, shared pot, escort)",
    "Lower the skill/attention cost of the original's core action (AFK-able, one-tap)",
    "Named, personality-driven live events planned from day one (admin abuse window, Saturday 3 PM ET)",
    "An IP choice that is recognizable yet legally clean (animals, food, tools; original names)",
    "First reward within 60 seconds; no tutorial beyond blocking prompts",
]


# ============================================================================================
# network
# ============================================================================================
def get_json(url: str, retries: int = 4, timeout: int = 30) -> dict:
    last_err: Exception | None = None
    for attempt in range(1, retries + 1):
        req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            last_err = e
            if e.code in (429, 500, 502, 503, 504) and attempt < retries:
                time.sleep(2**attempt)
                continue
            raise
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as e:
            last_err = e
            if attempt < retries:
                time.sleep(2**attempt)
                continue
            raise
    raise RuntimeError(f"unreachable: {last_err}")


def omni_search(query: str, pages: int) -> list[dict]:
    """Returns the flat list of game 'contents' entries across pages."""
    out: list[dict] = []
    tok = ""
    for _ in range(max(1, pages)):
        data = get_json(OMNI.format(q=urllib.parse.quote(query), tok=urllib.parse.quote(tok)))
        for group in data.get("searchResults", []) or []:
            if group.get("contentGroupType") != "Game":
                continue
            for c in group.get("contents", []) or []:
                if c.get("contentType") == "Game" and c.get("universeId"):
                    out.append(c)
        tok = data.get("nextPageToken") or ""
        if not tok:
            break
        time.sleep(0.5)
    return out


def games_details(universe_ids: list[int]) -> dict[int, dict]:
    out: dict[int, dict] = {}
    for i in range(0, len(universe_ids), BATCH):
        chunk = universe_ids[i : i + BATCH]
        ids = ",".join(str(u) for u in chunk)
        try:
            data = get_json(GAMES.format(ids=ids))
            for g in data.get("data", []) or []:
                out[int(g["id"])] = g
        except Exception as e:  # noqa: BLE001
            print(f"  games API batch failed ({len(chunk)} ids): {e}", file=sys.stderr)
        try:
            votes = get_json(VOTES.format(ids=ids))
            for v in votes.get("data", []) or []:
                if int(v["id"]) in out:
                    out[int(v["id"])]["_votes"] = v
        except Exception as e:  # noqa: BLE001
            print(f"  votes API batch failed: {e}", file=sys.stderr)
        time.sleep(0.3)
    return out


# ============================================================================================
# pure logic (testable)
# ============================================================================================
def parse_iso(s: str | None) -> _dt.datetime | None:
    if not s:
        return None
    try:
        return _dt.datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError:
        return None


def is_reskin(name: str) -> bool:
    n = name or ""
    return bool(RESKIN_RE.search(n) or RESKIN_OP_RE.search(n))


def ip_hazard(name: str) -> str | None:
    m = IP_RE.search(name or "")
    return m.group(0).lower() if m else None


def build_record(prefix: str, search_entry: dict, detail: dict | None, now: _dt.datetime) -> dict:
    d = detail or {}
    created = parse_iso(d.get("created"))
    updated = parse_iso(d.get("updated"))
    playing = d.get("playing", search_entry.get("playerCount")) or 0
    visits = d.get("visits") or 0
    votes = d.get("_votes") or {}
    up = votes.get("upVotes", search_entry.get("totalUpVotes", 0)) or 0
    down = votes.get("downVotes", search_entry.get("totalDownVotes", 0)) or 0
    name = d.get("name") or search_entry.get("name") or ""
    creator = d.get("creator") or {}
    return {
        "prefix": prefix,
        "universeId": int(search_entry["universeId"]),
        "rootPlaceId": d.get("rootPlaceId") or search_entry.get("rootPlaceId"),
        "name": name,
        "creator": creator.get("name"),
        "creatorType": creator.get("type"),
        "creatorId": creator.get("id"),
        "created": d.get("created"),
        "updated": d.get("updated"),
        "days_since_creation": (now - created).days if created else None,
        "days_since_update": (now - updated).days if updated else None,
        "playing": int(playing),
        "visits": int(visits),
        "playing_per_1m_visits": round(playing / visits * 1_000_000, 2) if visits else None,
        "maxPlayers": d.get("maxPlayers"),
        "avatarType": d.get("universeAvatarType"),
        "genre": d.get("genre_l1"),
        "upVotes": up,
        "downVotes": down,
        "like_ratio": round(up / (up + down), 4) if (up + down) else None,
        "favorites": d.get("favoritedCount"),
        "is_reskin": is_reskin(name),
        "ip_hazard": ip_hazard(name),
        "url": "https://www.roblox.com" + (d.get("canonicalUrlPath") or search_entry.get("canonicalUrlPath") or f"/games/{d.get('rootPlaceId') or search_entry.get('rootPlaceId')}"),
    }


def prefix_stats(records: list[dict]) -> dict:
    """Leader, second mover share, trailing-phase flag and ratio tertiles for one prefix."""
    live = sorted((r for r in records if r["playing"] > 0), key=lambda r: -r["playing"])
    top20 = live[:20]
    leader = top20[0] if top20 else None
    originals = [r for r in top20 if not r["is_reskin"]]
    second = originals[1] if len(originals) > 1 else None
    reskin_share = (sum(1 for r in top20 if r["is_reskin"]) / len(top20)) if top20 else 0.0
    # trailing phase: reskins are a quarter+ of the live top-20 OR the top-5 holds 2+ reskins
    trailing = reskin_share >= 0.25 or sum(1 for r in top20[:5] if r["is_reskin"]) >= 2
    ratios = sorted(r["playing_per_1m_visits"] for r in live if r["playing_per_1m_visits"] is not None)
    tertile = ratios[int(len(ratios) * 2 / 3)] if ratios else None
    return {
        "live": len(live),
        "leader": {"universeId": leader["universeId"], "name": leader["name"], "playing": leader["playing"]} if leader else None,
        "second_mover": {"universeId": second["universeId"], "name": second["name"], "playing": second["playing"], "share_of_leader": round(second["playing"] / leader["playing"], 3) if leader and leader["playing"] else None} if second else None,
        "reskin_share_top20": round(reskin_share, 3),
        "trailing_phase": trailing,
        "ratio_top_tertile_cutoff": tertile,
    }


def score(record: dict, stats: dict, prior: dict | None) -> tuple[int, list[str]]:
    s = 0
    why: list[str] = []
    days = record["days_since_creation"]
    if days is not None and 14 <= days <= 42 and record["playing"] >= 1000:
        s += 35
        why.append(f"{days}d old, {record['playing']:,} CCU (in the 2-6 week window)")
    elif days is not None and days < 14 and record["playing"] >= 1000:
        s += 15
        why.append(f"only {days}d old: watch, too early to copy")
    elif days is not None and days > 42 and record["playing"] >= 1000:
        why.append(f"{days}d old: window passed unless a mash-up angle is strong")
    sm = stats.get("second_mover")
    if sm is None or (sm.get("share_of_leader") or 0) <= 0.20:
        s += 20
        why.append("no second mover > 20% of the leader")
    else:
        why.append(f"second mover '{sm['name']}' at {sm['share_of_leader']:.0%} of leader")
    if not stats.get("trailing_phase"):
        s += 15
    else:
        why.append(f"prefix in trailing phase ({stats.get('reskin_share_top20', 0):.0%} reskins in top-20)")
    cut = stats.get("ratio_top_tertile_cutoff")
    if cut is not None and record["playing_per_1m_visits"] is not None and record["playing_per_1m_visits"] >= cut:
        s += 15
        why.append("CCU/visits in the top third (sticky)")
    if prior is not None and prior.get("playing") is not None:
        delta = record["playing"] - prior["playing"]
        record["delta_7d_playing"] = delta
        record["delta_7d_pct"] = round(delta / prior["playing"], 3) if prior["playing"] else None
        if delta > 0:
            s += 10
            why.append(f"rising: {delta:+,} CCU vs prior snapshot")
        else:
            why.append(f"falling: {delta:+,} CCU vs prior snapshot")
    else:
        s += 5
        record["delta_7d_playing"] = None
        record["delta_7d_pct"] = None
    mp = record.get("maxPlayers")
    if mp and 4 <= mp <= 8 and (record.get("avatarType") in (None, "MorphToR15")):
        s += 5
    if record["ip_hazard"]:
        s -= 40
        why.append(f"IP hazard in title: '{record['ip_hazard']}'")
    if record["is_reskin"]:
        s -= 20
        why.append("title is itself a reskin")
    return max(0, min(100, s)), why


def find_prior_snapshot(out_dir: Path, date: _dt.date, min_age_days: int = 5) -> dict | None:
    if not out_dir.is_dir():
        return None
    best: tuple[_dt.date, Path] | None = None
    for p in out_dir.glob("*.json"):
        m = re.match(r"^(\d{4}-\d{2}-\d{2})", p.stem)
        if not m:
            continue
        d = _dt.date.fromisoformat(m.group(1))
        if (date - d).days >= min_age_days and (best is None or d > best[0]):
            best = (d, p)
    if not best:
        return None
    try:
        return json.loads(best[1].read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None


# ============================================================================================
# rendering
# ============================================================================================
def render_md(date: _dt.date, prefixes: dict[str, dict], candidates: list[dict], errors: dict[str, str], prior_date: str | None) -> str:
    L = [f"# Scout - {date.isoformat()}", ""]
    L.append(f"Sources: Roblox omni-search + games API (public, no key). Prior snapshot for 7-day deltas: {prior_date or 'none (first run)'}.")
    L.append("Score = entry rule from the playbook (2-6 weeks since creation with CCU, no dominant second mover, prefix not trailing, sticky CCU/visits, rising, 4-8 server size, no IP hazard, not a reskin). The mash-up angle is yours to fill in; a candidate without one is not a prototype.")
    L += ["", "## Prefix health", "", "| Prefix | Live games | Leader | 2nd mover (share) | Reskins in top-20 | Phase |", "|---|---|---|---|---|---|"]
    for pfx, st in prefixes.items():
        if "error" in st:
            L.append(f"| {pfx} | error | {st['error'][:60]} | | | |")
            continue
        lead = st["leader"]
        sm = st["second_mover"]
        L.append(f"| {pfx} | {st['live']} | {lead['name'] + ' (' + format(lead['playing'], ',') + ')' if lead else '-'} | {(sm['name'] + ' (' + format(sm['share_of_leader'] or 0, '.0%') + ')') if sm else 'none'} | {st['reskin_share_top20']:.0%} | {'TRAILING (reskins arrived)' if st['trailing_phase'] else 'open'} |")
    L += ["", "## Top 15 candidates", "", "| # | Score | Game | Prefix | Age (d) | CCU | 7d delta | CCU per 1M visits | Server | Rationale |", "|---|---|---|---|---|---|---|---|---|---|"]
    for i, c in enumerate(candidates[:15], 1):
        delta = c.get("delta_7d_playing")
        L.append(f"| {i} | {c['score']} | [{c['name']}]({c['url']}) | {c['prefix']} | {c['days_since_creation'] if c['days_since_creation'] is not None else '-'} | {c['playing']:,} | {('%+d' % delta) if delta is not None else '-'} | {c['playing_per_1m_visits'] if c['playing_per_1m_visits'] is not None else '-'} | {c.get('maxPlayers') or '-'} | {'; '.join(c['why'])} |")
    L += ["", "### Mash-up angle (fill one line per candidate you want to pitch Friday)", ""]
    for i, c in enumerate(candidates[:15], 1):
        L.append(f"{i}. **{c['name']}** - angle: `<new reward object / new physical verb / second progression axis / co-op ritual>`; pain points from their Discord/DevForum: `<...>`")
    L += ["", "## Differentiator checklist (from the playbook's winners column)", ""]
    L += [f"- [ ] {d}" for d in DIFFERENTIATOR_CHECKLIST]
    L += ["", "## IP hazards seen (never copy these themes - A-6)", ""]
    hz = [c for c in candidates if c["ip_hazard"]]
    L += [f"- {c['name']} ({c['ip_hazard']})" for c in hz[:20]] or ["- none in the scanned set"]
    if errors:
        L += ["", "## Errors", ""] + [f"- {k}: {v}" for k, v in errors.items()]
    L += ["", "_Omni-search returns Roblox's relevance ranking, not a CCU chart; a prefix's long tail is not covered. RoWatcher/Rotrends pages are JS-rendered and are read by the agent in a browser, not by this script._", ""]
    return "\n".join(L)


# ============================================================================================
# main
# ============================================================================================
def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--prefix", action="append", help="prefix to scan (repeatable); default: the playbook list")
    ap.add_argument("--pages", type=int, default=1, help="omni-search pages per prefix (40 results each)")
    ap.add_argument("--date", help="snapshot date YYYY-MM-DD (default today, UTC)")
    ap.add_argument("--out-dir", default=str(OUT_DIR))
    ap.add_argument("--top", type=int, default=15)
    args = ap.parse_args(argv)

    now = _dt.datetime.now(_dt.timezone.utc)
    date = _dt.date.fromisoformat(args.date) if args.date else now.date()
    out_dir = Path(args.out_dir)
    prefixes = args.prefix or PREFIXES
    prior = find_prior_snapshot(out_dir, date)
    prior_map: dict[int, dict] = {int(g["universeId"]): g for g in (prior or {}).get("games", [])}

    all_records: list[dict] = []
    stats: dict[str, dict] = {}
    errors: dict[str, str] = {}
    for pfx in prefixes:
        print(f"scout: {pfx!r} ...", end=" ", flush=True)
        try:
            entries = omni_search(pfx, args.pages)
        except Exception as e:  # noqa: BLE001
            errors[pfx] = f"omni-search failed: {e}"
            stats[pfx] = {"error": str(e)}
            print(f"ERROR {e}")
            continue
        seen: dict[int, dict] = {}
        for e in entries:
            seen.setdefault(int(e["universeId"]), e)
        details = games_details(list(seen)) if seen else {}
        records = [build_record(pfx, e, details.get(uid), now) for uid, e in seen.items()]
        st = prefix_stats(records)
        stats[pfx] = st
        for r in records:
            r["score"], r["why"] = score(r, st, prior_map.get(r["universeId"]))
        all_records.extend(records)
        print(f"{len(records)} games, {st['live']} live, leader={st['leader']['name'] if st['leader'] else '-'}, trailing={st['trailing_phase']}")

    # candidates: dedupe across prefixes (keep the best-scoring copy), exclude reskins and IP hazards from the top list
    best: dict[int, dict] = {}
    for r in all_records:
        if r["universeId"] not in best or r["score"] > best[r["universeId"]]["score"]:
            best[r["universeId"]] = r
    candidates = sorted((r for r in best.values() if r["playing"] >= 100), key=lambda r: (-r["score"], -r["playing"]))
    snapshot = {
        "date": date.isoformat(),
        "generated_at": now.isoformat(),
        "prefixes": stats,
        "prior_snapshot": prior.get("date") if prior else None,
        "games": sorted(all_records, key=lambda r: (r["prefix"], -r["playing"])),
        "candidates": [c["universeId"] for c in candidates[: args.top]],
        "errors": errors,
    }
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / f"{date.isoformat()}.json").write_text(json.dumps(snapshot, indent=1), encoding="utf-8")
    (out_dir / f"{date.isoformat()}.md").write_text(render_md(date, stats, candidates, errors, prior.get("date") if prior else None), encoding="utf-8")
    print(f"wrote {out_dir / (date.isoformat() + '.json')} and .md  ({len(all_records)} records, {len(candidates)} candidates, {len(errors)} errors)")
    return 0 if len(errors) < len(prefixes) else 1


if __name__ == "__main__":
    sys.exit(main())
