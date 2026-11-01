#!/usr/bin/env python3
"""scorecard.py - render the per-title scorecard and playbook gate verdicts for a check-in.

Inputs
  docs/checkins/exports/*.csv   Creator Hub analytics exports Joel drops in (DAU/retention are
                                dashboard-only, so this is the human-assisted part). Column names
                                vary between dashboards, so headers are matched fuzzily; see
                                COLUMN_ALIASES. One file can hold several titles (a `game` /
                                `experience` / `title` column) or one title (named from the file:
                                `<slug>-*.csv`).
  build/logs/*.json             rbx_cloud records (publish/smoke/game-info) for last publish,
                                last smoke state and public CCU/visits.
  docs/scout/<date>.json        (optional) CCU snapshots for the organic-CCU hold check.

Output
  docs/checkins/<YYYY-MM-DD>-scorecard.md   per-title table of the eight RFY signals it can
                                            derive, gate verdict per the playbook table, and the
                                            three-line summary (what changed / what the agent
                                            decided / what needs Joel).

    python3 scripts/scorecard.py                     # today's scorecard from exports/ + logs
    python3 scripts/scorecard.py --date 2026-11-04
    python3 scripts/scorecard.py --sample            # writes a fixture CSV, runs on it, prints the markdown
    python3 scripts/scorecard.py --exports some/dir --out some/file.md

Gate table (playbook, A-9) - none of these are Roblox-published thresholds:
  T+48h   kill if <60s bounce > 50% or 5-min survival < 30%;
          continue if avg session >= 5 min and D1 >= 15% (sim/trend) or >= 25% (obby)
  T+7d    D7 < 8% archive; 8-15% iterate; >= 15% and D1 >= 20% promote (-> OG-4)
  T+14-28d organic CCU holds >= 50% of week-1 after any spike -> double down; day 10-14 cliff -> flag
  live    >= 60% CCU fall over 30 days with no event planned -> archive (OG-7 if trading on / group > 50K)
"""
from __future__ import annotations

import argparse
import csv
import datetime as _dt
import json
import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
EXPORTS = REPO / "docs" / "checkins" / "exports"
CHECKINS = REPO / "docs" / "checkins"
LOGS = REPO / "build" / "logs"
SCOUT = REPO / "docs" / "scout"

# canonical metric -> list of regexes matched against lowercased, squashed header names
COLUMN_ALIASES: dict[str, list[str]] = {
    "date": [r"^date$", r"^day$", r"^time$", r"^timestamp$", r"^period"],
    "title": [r"^(game|experience|title|universe|place)(_?name)?$", r"^universe_?id$", r"^slug$"],
    "source": [r"acquisition", r"^source$", r"^traffic_?source$", r"^cohort$"],
    "dau": [r"^dau$", r"daily_?active", r"^active_?users$"],
    "visits": [r"^visits$", r"^plays$", r"^sessions$", r"^play_?sessions$"],
    "new_users": [r"^new_?users$", r"first_?sessions", r"^new_?players$"],
    "ccu": [r"^ccu$", r"concurrent", r"^playing$"],
    "peak_ccu": [r"peak_?ccu", r"max_?ccu", r"peak_?concurrent"],
    "d1": [r"^d1", r"day_?1_?ret", r"^retention_?d1", r"1_?day_?ret"],
    "d7": [r"^d7", r"day_?7_?ret", r"^retention_?d7", r"7_?day_?ret"],
    "d28": [r"^d28", r"^d30", r"day_?28", r"day_?30", r"^retention_?d2[8-9]|^retention_?d30"],
    "avg_session": [r"avg.*session", r"average.*session", r"session_?length", r"^playtime_?per_?session", r"mean_?session"],
    "playtime_per_user": [r"playtime_?per_?user", r"play_?time_?per_?user", r"avg.*playtime", r"minutes_?per_?user"],
    "play_through": [r"play.?through", r"qualified_?play_?rate", r"^qualified_?rate"],
    "qualified_sessions": [r"qualified_?(play_?)?sessions", r"qualified_?plays"],
    "bounce_60": [r"bounce.*60", r"under_?60", r"<_?60", r"first.?play.?bounce", r"bounce_?rate"],
    "bounce_180": [r"bounce.*180", r"61.?180", r"under_?180"],
    "survival_5": [r"5.?min.*surv", r"surv.*5", r"retained_?5_?min", r"funnel_?5"],
    "play_days": [r"play_?days", r"days_?played"],
    "coplay_days": [r"co.?play", r"intentional_?co"],
    "spend_days": [r"spend_?days", r"paying_?days"],
    "robux": [r"^robux", r"revenue", r"earnings", r"robux_?per_?user", r"arpu", r"^spend$"],
    "payers": [r"payers", r"paying_?users", r"spenders"],
    "hep": [r"^hep", r"highly_?engaged", r"engaged_?players"],
    "likes": [r"^likes$", r"up_?votes", r"like_?ratio", r"^rating$"],
    "errors": [r"error", r"crash"],
    "ad_credits": [r"ad_?credits", r"credits_?spent"],
    "ad_plays": [r"ad_?plays", r"plays_?from_?ads", r"ad_?clicks"],
}

GENRE_D1_CONTINUE = {"sim": 0.15, "trend": 0.15, "tycoon": 0.15, "obby": 0.25}


# ============================================================================================
# CSV loading
# ============================================================================================
def squash(name: str) -> str:
    return re.sub(r"[^a-z0-9<]+", "_", name.strip().lower()).strip("_")


def map_columns(header: list[str]) -> dict[str, str]:
    """canonical -> actual column name (first match wins per canonical)."""
    out: dict[str, str] = {}
    squashed = {h: squash(h) for h in header}
    for canon, patterns in COLUMN_ALIASES.items():
        for h, s in squashed.items():
            if h in out.values():
                continue
            if any(re.search(p, s) for p in patterns):
                out[canon] = h
                break
    return out


def to_num(v) -> float | None:
    if v is None:
        return None
    s = str(v).strip().replace(",", "").replace("R$", "").replace("$", "")
    if s == "" or s.lower() in ("na", "n/a", "null", "none", "-"):
        return None
    pct = s.endswith("%")
    if pct:
        s = s[:-1]
    # "6m 10s", "1h 2m", "0:06:10", "6:10" session lengths -> minutes
    m = re.match(r"^(?:(\d+)\s*h)?\s*(?:(\d+)\s*m(?:in)?s?)?\s*(?:(\d+)\s*s(?:ec)?s?)?$", s, re.I)
    if m and any(m.groups()) and not re.match(r"^-?\d+(?:\.\d+)?$", s):
        h, mi, se = (int(x) if x else 0 for x in m.groups())
        return h * 60 + mi + se / 60.0
    m = re.match(r"^(\d+):(\d{2}):(\d{2})$", s)
    if m:
        return int(m.group(1)) * 60 + int(m.group(2)) + int(m.group(3)) / 60.0
    m = re.match(r"^(\d+):(\d{2})$", s)
    if m:
        return int(m.group(1)) + int(m.group(2)) / 60.0
    m = re.match(r"^(-?\d+(?:\.\d+)?)\s*(m|min|mins|minutes|s|sec|secs|seconds|h|hr|hrs|hours|k)?$", s, re.I)
    if not m:
        return None
    n = float(m.group(1))
    unit = (m.group(2) or "").lower()
    if unit in ("s", "sec", "secs", "seconds"):
        n = n / 60.0  # sessions are kept in minutes
    elif unit in ("h", "hr", "hrs", "hours"):
        n = n * 60.0
    elif unit == "k":
        n = n * 1000
    if pct:
        n = n / 100.0
    return n


def as_rate(v: float | None) -> float | None:
    """Retention/bounce columns may be 0-1 or 0-100; normalise to 0-1."""
    if v is None:
        return None
    return v / 100.0 if v > 1.0 else v


def parse_date(v) -> _dt.date | None:
    if not v:
        return None
    s = str(v).strip()
    for fmt in ("%Y-%m-%d", "%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M:%SZ", "%m/%d/%Y", "%d/%m/%Y", "%Y/%m/%d", "%b %d, %Y", "%d %b %Y"):
        try:
            return _dt.datetime.strptime(s[: len(fmt) + 2] if "T" in fmt else s, fmt).date()
        except ValueError:
            continue
    m = re.match(r"^(\d{4})-(\d{2})-(\d{2})", s)
    if m:
        return _dt.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    return None


def slug_from_filename(path: Path) -> str:
    stem = re.sub(r"[^a-z0-9]+", "-", path.stem.lower()).strip("-")
    stem = re.sub(r"-\d{4}-\d{2}-\d{2}.*$", "", stem)
    for _ in range(3):  # strip trailing noise words like "-analytics-export"
        stem = re.sub(r"-(analytics|export|creator|hub|dashboard|retention|engagement|monetization|csv|data)$", "", stem)
    return stem or path.stem


def load_exports(exports_dir: Path) -> dict[str, list[dict]]:
    """Returns {title_slug: [row dicts with canonical keys]} across every CSV in the dir."""
    titles: dict[str, list[dict]] = {}
    if not exports_dir.is_dir():
        return titles
    for csv_path in sorted(exports_dir.glob("*.csv")):
        try:
            text = csv_path.read_text(encoding="utf-8-sig", errors="replace")
        except OSError:
            continue
        lines = [ln for ln in text.splitlines() if ln.strip()]
        if not lines:
            continue
        # Creator Hub exports sometimes start with a few metadata lines before the header
        start = 0
        for i, ln in enumerate(lines[:10]):
            if ln.count(",") >= 2 and re.search(r"[A-Za-z]", ln):
                start = i
                break
        reader = csv.DictReader(lines[start:])
        header = reader.fieldnames or []
        cmap = map_columns(header)
        default_slug = slug_from_filename(csv_path)
        for raw in reader:
            row: dict = {"_file": csv_path.name}
            for canon, col in cmap.items():
                row[canon] = raw.get(col)
            title = (row.get("title") or default_slug or "unknown").strip()
            row["title"] = re.sub(r"[^a-z0-9]+", "-", title.lower()).strip("-")
            row["date"] = parse_date(row.get("date"))
            src = (row.get("source") or "").strip().lower()
            row["source"] = src or "all"
            for k in ("dau", "visits", "new_users", "ccu", "peak_ccu", "avg_session", "playtime_per_user", "qualified_sessions", "play_days", "coplay_days", "spend_days", "robux", "payers", "hep", "errors", "ad_credits", "ad_plays"):
                row[k] = to_num(row.get(k))
            for k in ("d1", "d7", "d28", "play_through", "bounce_60", "bounce_180", "survival_5", "likes"):
                row[k] = as_rate(to_num(row.get(k)))
            titles.setdefault(row["title"], []).append(row)
    return titles


# ============================================================================================
# logs + scout snapshots
# ============================================================================================
def load_logs(logs_dir: Path) -> dict[str, dict]:
    """{slug or universe: {last_publish, last_smoke, game_info}} from rbx_cloud records."""
    out: dict[str, dict] = {}
    if not logs_dir.is_dir():
        return out
    for p in sorted(logs_dir.glob("*.json")):
        try:
            rec = json.loads(p.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            continue
        cmd = rec.get("cmd")
        key = rec.get("game") or (f"u{rec['universe']}" if rec.get("universe") else None)
        if cmd == "publish" and key:
            out.setdefault(key, {})["last_publish"] = {"at": rec.get("at"), "mode": rec.get("mode"), "version": rec.get("versionNumber")}
        elif cmd == "smoke" and key:
            out.setdefault(key, {})["last_smoke"] = {"at": rec.get("at"), "state": rec.get("state"), "error": rec.get("error")}
        elif cmd == "game-info":
            for row in rec.get("rows", []):
                k = f"u{row.get('universeId')}"
                out.setdefault(k, {}).setdefault("game_info", []).append({"at": rec.get("at"), **row})
    return out


def load_scout_ccu(scout_dir: Path) -> dict[int, list[tuple[str, int]]]:
    """universeId -> [(date, playing)] from docs/scout/*.json snapshots."""
    out: dict[int, list[tuple[str, int]]] = {}
    if not scout_dir.is_dir():
        return out
    for p in sorted(scout_dir.glob("*.json")):
        try:
            snap = json.loads(p.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            continue
        for g in snap.get("games", []):
            uid = g.get("universeId")
            if uid is not None and g.get("playing") is not None:
                out.setdefault(int(uid), []).append((snap.get("date", p.stem), int(g["playing"])))
    return out


# ============================================================================================
# derivation
# ============================================================================================
def mean(xs: list[float | None]) -> float | None:
    v = [x for x in xs if x is not None]
    return sum(v) / len(v) if v else None


def last(xs: list[float | None]) -> float | None:
    v = [x for x in xs if x is not None]
    return v[-1] if v else None


def derive_title(slug: str, rows: list[dict], as_of: _dt.date, genre: str = "trend") -> dict:
    """Collapse a title's rows into the scorecard signals. Organic rows (source contains home/organic/recommend) win when present."""
    rows = sorted(rows, key=lambda r: (r["date"] or _dt.date.min))
    organic = [r for r in rows if re.search(r"home|organic|recommend|rfy", r["source"])]
    base = organic or [r for r in rows if r["source"] in ("all", "total", "")] or rows
    dated = [r for r in base if r["date"]]
    first = dated[0]["date"] if dated else None
    latest = dated[-1]["date"] if dated else None
    day = (as_of - first).days if first else None
    last7 = [r for r in dated if latest and (latest - r["date"]).days < 7] or base
    first7 = [r for r in dated if first and (r["date"] - first).days < 7] or base

    sig = {
        "slug": slug,
        "genre": genre,
        "organic_only": bool(organic),
        "first_date": first.isoformat() if first else None,
        "latest_date": latest.isoformat() if latest else None,
        "day": day,
        "rows": len(rows),
        # the eight RFY signals (Discovery doc priority tiers) as far as the export allows
        "play_through": last([r["play_through"] for r in last7]),
        "bounce_60": last([r["bounce_60"] for r in last7]),
        "bounce_180": last([r["bounce_180"] for r in last7]),
        "d1": last([r["d1"] for r in last7]),
        "d7": last([r["d7"] for r in last7]),
        "d28": last([r["d28"] for r in last7]),
        "play_days": mean([r["play_days"] for r in last7]),
        "playtime_per_user": mean([r["playtime_per_user"] for r in last7]),
        "coplay_days": mean([r["coplay_days"] for r in last7]),
        "qualified_sessions": mean([r["qualified_sessions"] for r in last7]),
        "spend_days": mean([r["spend_days"] for r in last7]),
        "robux": sum(r["robux"] or 0 for r in last7) if any(r["robux"] is not None for r in last7) else None,
        # supporting
        "avg_session": mean([r["avg_session"] for r in last7]),
        "survival_5": last([r["survival_5"] for r in last7]),
        "dau": last([r["dau"] for r in last7]),
        "visits_7d": sum(r["visits"] or 0 for r in last7) if any(r["visits"] is not None for r in last7) else None,
        "new_users_total": sum(r["new_users"] or 0 for r in base) if any(r["new_users"] is not None for r in base) else None,
        "ccu_now": last([r["ccu"] if r["ccu"] is not None else r["peak_ccu"] for r in last7]),
        "ccu_peak": max((r["peak_ccu"] or r["ccu"] or 0) for r in base) if base else None,
        "ccu_week1_peak": max((r["peak_ccu"] or r["ccu"] or 0) for r in first7) if first7 else None,
        "ccu_30d_ago": None,
        "hep": last([r["hep"] for r in last7]),
        "likes": last([r["likes"] for r in last7]),
        "errors": last([r["errors"] for r in last7]),
        "ad_credits": sum(r["ad_credits"] or 0 for r in last7) if any(r["ad_credits"] is not None for r in last7) else None,
        "ad_plays": sum(r["ad_plays"] or 0 for r in last7) if any(r["ad_plays"] is not None for r in last7) else None,
    }
    # CCU 30 days ago for the live-title rule
    if latest:
        old = [r for r in dated if 28 <= (latest - r["date"]).days <= 32 and (r["ccu"] or r["peak_ccu"])]
        if old:
            sig["ccu_30d_ago"] = max((r["peak_ccu"] or r["ccu"] or 0) for r in old)
    # day 10-14 cliff: DAU on days 10-14 below 40% of days 3-7 mean
    if first and dated:
        d3_7 = mean([r["dau"] for r in dated if 3 <= (r["date"] - first).days <= 7])
        d10_14 = mean([r["dau"] for r in dated if 10 <= (r["date"] - first).days <= 14])
        sig["cliff_10_14"] = (d3_7 is not None and d10_14 is not None and d3_7 > 0 and d10_14 / d3_7 < 0.4)
    else:
        sig["cliff_10_14"] = None
    if sig["ad_credits"] and sig["ad_plays"]:
        sig["ad_cpp_credits"] = sig["ad_credits"] / sig["ad_plays"]
    else:
        sig["ad_cpp_credits"] = None
    return sig


def gate_verdict(sig: dict, event_planned: bool = False, trading_on: bool = False, group_members: int = 0) -> dict:
    """Apply the playbook gate table. Returns {gate, verdict, reasons[], needs_joel}."""
    day = sig.get("day")
    genre = sig.get("genre", "trend")
    d1_bar = GENRE_D1_CONTINUE.get(genre, 0.15)
    reasons: list[str] = []
    needs_joel = None
    gate = "pre-48h"
    verdict = "wait"

    if day is None:
        return {"gate": "unknown", "verdict": "insufficient data", "reasons": ["no dated rows"], "needs_joel": None}

    new_users = sig.get("new_users_total")
    if day < 2:
        return {"gate": "pre-48h", "verdict": "wait", "reasons": [f"day {day}; the 48h gate needs >= 200 organic first sessions"], "needs_joel": None}

    if 2 <= day < 7:
        gate = "T+48h"
        if new_users is not None and new_users < 200:
            reasons.append(f"only {int(new_users)} organic first sessions (< 200): verdict is provisional")
        b60, s5, avg, d1 = sig.get("bounce_60"), sig.get("survival_5"), sig.get("avg_session"), sig.get("d1")
        if b60 is not None and b60 > 0.50:
            verdict = "kill"
            reasons.append(f"<60s bounce {b60:.0%} > 50%")
        elif s5 is not None and s5 < 0.30:
            verdict = "kill"
            reasons.append(f"5-min survival {s5:.0%} < 30%")
        elif avg is not None and d1 is not None and avg >= 5 and d1 >= d1_bar:
            verdict = "continue"
            reasons.append(f"avg session {avg:.1f} min >= 5 and D1 {d1:.0%} >= {d1_bar:.0%}")
        elif avg is None or d1 is None:
            verdict = "insufficient data"
            reasons.append("need avg session and D1 (organic) to decide")
        else:
            verdict = "iterate"
            reasons.append(f"avg session {avg:.1f} min / D1 {d1:.0%} miss the continue bar (5 min, {d1_bar:.0%}); not a kill")
    elif 7 <= day < 14:
        gate = "T+7d"
        d7, d1 = sig.get("d7"), sig.get("d1")
        if d7 is None:
            verdict = "insufficient data"
            reasons.append("D7 (organic) missing")
        elif d7 < 0.08:
            verdict = "archive"
            reasons.append(f"D7 {d7:.1%} < 8%")
        elif d7 < 0.15:
            verdict = "iterate"
            reasons.append(f"D7 {d7:.1%} in 8-15%")
        elif d1 is not None and d1 >= 0.20:
            verdict = "promote-recommend"
            reasons.append(f"D7 {d7:.1%} >= 15% and D1 {d1:.0%} >= 20%")
            needs_joel = "OG-4 promote-to-launch (commits 10-20 human hours/week of live ops)"
        else:
            verdict = "iterate"
            reasons.append(f"D7 {d7:.1%} >= 15% but D1 {('%.0f%%' % (d1 * 100)) if d1 is not None else 'missing'} < 20%")
    elif 14 <= day <= 28:
        gate = "T+14-28d"
        wk1, now = sig.get("ccu_week1_peak"), sig.get("ccu_now")
        if sig.get("cliff_10_14"):
            verdict = "flag-cliff"
            reasons.append("day 10-14 DAU cliff present (hook-to-loop handoff failing; fix is mechanical variety)")
        elif wk1 and now is not None:
            ratio = now / wk1 if wk1 else 0
            if ratio >= 0.5:
                verdict = "double-down"
                reasons.append(f"organic CCU {now:.0f} holds {ratio:.0%} of week-1 peak {wk1:.0f} (>= 50%)")
            else:
                verdict = "iterate"
                reasons.append(f"organic CCU {now:.0f} is {ratio:.0%} of week-1 peak {wk1:.0f} (< 50%)")
        else:
            verdict = "insufficient data"
            reasons.append("need CCU now and week-1 peak")
    else:
        gate = "live-30d"
        old, now = sig.get("ccu_30d_ago"), sig.get("ccu_now")
        if old and now is not None and old > 0:
            fall = 1 - now / old
            if fall >= 0.60 and not event_planned:
                verdict = "archive"
                reasons.append(f"CCU fell {fall:.0%} over 30 days ({old:.0f} -> {now:.0f}) with no event planned")
                if trading_on or group_members > 50_000:
                    needs_joel = "OG-7 community-impacting kill (trading on or group > 50K)"
            else:
                verdict = "hold"
                reasons.append(f"CCU change {(-fall):+.0%} over 30 days" + (" (event planned)" if event_planned else ""))
        else:
            verdict = "insufficient data"
            reasons.append("need CCU now and 30 days ago")
    return {"gate": gate, "verdict": verdict, "reasons": reasons, "needs_joel": needs_joel}


# ============================================================================================
# rendering
# ============================================================================================
def pct(v) -> str:
    return "-" if v is None else f"{v * 100:.1f}%"


def num(v, d=0) -> str:
    if v is None:
        return "-"
    return f"{v:,.{d}f}"


def render(date: _dt.date, sigs: list[dict], verdicts: list[dict], logs: dict, notes: list[str]) -> str:
    changed, decided, joel = [], [], []
    for s, v in zip(sigs, verdicts):
        tag = f"{s['slug']} (day {s['day'] if s['day'] is not None else '?'})"
        changed.append(f"{tag}: D1 {pct(s['d1'])}, D7 {pct(s['d7'])}, bounce<60s {pct(s['bounce_60'])}, CCU {num(s['ccu_now'])}")
        decided.append(f"{s['slug']}: {v['gate']} -> {v['verdict']}")
        if v["needs_joel"]:
            joel.append(f"{s['slug']}: {v['needs_joel']}")
    if not sigs:
        changed.append("no analytics exports found in docs/checkins/exports/")
        decided.append("nothing to gate")
    lines = [f"# Scorecard - {date.isoformat()}", "", "**Summary**", f"1. What changed: {'; '.join(changed)}", f"2. What the agent decided: {'; '.join(decided)}", f"3. What needs Joel: {'; '.join(joel) if joel else 'nothing'}", ""]
    lines += ["## Scorecard (eight RFY signals, organic cohort where the export has one)", ""]
    lines.append("| Title | Day | CCU now / peak | Organic 1st sessions | Play-through | <60s bounce | 61-180s bounce | D1 / D7 / D28 | Play days /u | Playtime /u (min) | Co-play days /u | Qualified sessions /u | Spend days /u | Robux (7d) | Avg session (min) | 5-min survival | HEP | Ad CPP (credits) | Like % | Errors |")
    lines.append("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for s in sigs:
        lines.append(
            f"| {s['slug']} | {s['day'] if s['day'] is not None else '-'} | {num(s['ccu_now'])} / {num(s['ccu_peak'])} | {num(s['new_users_total'])} | {pct(s['play_through'])} | {pct(s['bounce_60'])} | {pct(s['bounce_180'])} | {pct(s['d1'])} / {pct(s['d7'])} / {pct(s['d28'])} | {num(s['play_days'], 2)} | {num(s['playtime_per_user'], 1)} | {num(s['coplay_days'], 2)} | {num(s['qualified_sessions'], 2)} | {num(s['spend_days'], 2)} | {num(s['robux'])} | {num(s['avg_session'], 1)} | {pct(s['survival_5'])} | {num(s['hep'])} | {num(s['ad_cpp_credits'], 3)} | {pct(s['likes'])} | {num(s['errors'])} |"
        )
    lines += ["", "Signals with `-` were not in the export. Cohort used: " + ", ".join(f"{s['slug']}={'organic' if s['organic_only'] else 'all-sources (no organic breakdown in export; verdict is provisional)'}" for s in sigs), ""]
    lines += ["## Gate verdicts (A-9)", "", "| Title | Gate | Verdict | Threshold hit / missed | Needs Joel |", "|---|---|---|---|---|"]
    for s, v in zip(sigs, verdicts):
        lines.append(f"| {s['slug']} | {v['gate']} | **{v['verdict']}** | {'; '.join(v['reasons'])} | {v['needs_joel'] or '-'} |")
    lines += ["", "## Pipeline state (build/logs from rbx_cloud)", ""]
    if logs:
        lines += ["| Key | Last publish | Last smoke | Public playing / visits |", "|---|---|---|---|"]
        for k, rec in sorted(logs.items()):
            pub = rec.get("last_publish") or {}
            smoke = rec.get("last_smoke") or {}
            gi = (rec.get("game_info") or [{}])[-1]
            lines.append(f"| {k} | {pub.get('at', '-')} {pub.get('mode', '')} v{pub.get('version', '-')} | {smoke.get('at', '-')} {smoke.get('state', '')} | {num(gi.get('playing'))} / {num(gi.get('visits'))} |")
    else:
        lines.append("no rbx_cloud logs yet")
    if notes:
        lines += ["", "## Notes", ""] + [f"- {n}" for n in notes]
    lines += ["", "_Thresholds are the playbook's synthesized gates, not Roblox-published numbers; the in-dashboard similar-games benchmark band (100+ DAU) is the only official reference._", ""]
    return "\n".join(lines)


# ============================================================================================
# sample fixture
# ============================================================================================
SAMPLE_HEADER = "Date,Experience,Acquisition Source,DAU,Visits,New Users,Peak CCU,Avg Session Length,D1 Retention,D7 Retention,D28 Retention,Play-through Rate,First-play Bounce <60s,Play Days per User,Robux Earned,HEP Progress"


def write_sample(exports_dir: Path, as_of: _dt.date) -> list[Path]:
    exports_dir.mkdir(parents=True, exist_ok=True)
    paths = []
    # title A: 9 days old, promote candidate (D7 17%, D1 24%)
    rows = [SAMPLE_HEADER]
    start = as_of - _dt.timedelta(days=9)
    for i in range(10):
        d = start + _dt.timedelta(days=i)
        rows.append(f"{d.isoformat()},steal-eggs-proto,Home Recommendations,{400 + i * 60},{900 + i * 150},{180 + i * 20},{45 + i * 8},6m 10s,24%,{'17%' if i >= 7 else ''},,{0.12 + i * 0.004:.3f},18%,1.9,{120 + i * 30},{20 + i * 7}")
        rows.append(f"{d.isoformat()},steal-eggs-proto,Ads,{90},{300},{80},{10},2m 40s,6%,2%,,0.03,55%,1.1,{10},0")
    p = exports_dir / "steal-eggs-proto-2026-11-01.csv"
    p.write_text("\n".join(rows) + "\n", encoding="utf-8")
    paths.append(p)
    # title B: 3 days old, kill (bounce 58%) - different header style, no source column, slug from filename
    rows = ["date,dau,visits,first sessions,ccu,average session (min),day 1 retention,bounce rate (<60s),5-min survival"]
    start = as_of - _dt.timedelta(days=3)
    for i in range(4):
        d = start + _dt.timedelta(days=i)
        rows.append(f"{d.isoformat()},{60 - i * 10},{150 - i * 20},{70 - i * 15},{8 - i},3.2,9%,58%,27%")
    p = exports_dir / "kick-a-crate-analytics.csv"
    p.write_text("\n".join(rows) + "\n", encoding="utf-8")
    paths.append(p)
    # title C: 20 days old, holding 55% of week-1 -> double down
    rows = ["Date,Game,DAU,Visits,New Users,CCU,Avg Session,D1,D7"]
    start = as_of - _dt.timedelta(days=20)
    for i in range(21):
        d = start + _dt.timedelta(days=i)
        ccu = 120 if i < 7 else 66
        rows.append(f"{d.isoformat()},Pop A Nest,{ccu * 9},{ccu * 20},{ccu * 3},{ccu},5.5,21%,16%")
    p = exports_dir / "multi-title-export.csv"
    p.write_text("\n".join(rows) + "\n", encoding="utf-8")
    paths.append(p)
    return paths


# ============================================================================================
# main
# ============================================================================================
def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--date", help="as-of date YYYY-MM-DD (default today)")
    ap.add_argument("--exports", default=str(EXPORTS))
    ap.add_argument("--logs", default=str(LOGS))
    ap.add_argument("--out", help="output markdown path (default docs/checkins/<date>-scorecard.md)")
    ap.add_argument("--genre", default="trend", help="trend|sim|tycoon|obby - sets the 48h D1 bar (15% vs 25%)")
    ap.add_argument("--event-planned", action="store_true", help="a live event is scheduled (suppresses the 30-day archive rule)")
    ap.add_argument("--sample", action="store_true", help="write fixture CSVs into a temp exports dir and run on them")
    ap.add_argument("--print", action="store_true", help="also print the markdown to stdout")
    args = ap.parse_args(argv)

    as_of = _dt.date.fromisoformat(args.date) if args.date else _dt.date.today()
    exports_dir = Path(args.exports)
    out_path = Path(args.out) if args.out else CHECKINS / f"{as_of.isoformat()}-scorecard.md"
    notes: list[str] = []
    if args.sample:
        import tempfile

        exports_dir = Path(tempfile.mkdtemp(prefix="pfs-scorecard-sample-")) / "exports"
        written = write_sample(exports_dir, as_of)
        notes.append(f"SAMPLE RUN on fixture CSVs: {', '.join(p.name for p in written)}")
        if not args.out:
            out_path = exports_dir.parent / f"{as_of.isoformat()}-scorecard.md"

    titles = load_exports(exports_dir)
    logs = load_logs(Path(args.logs))
    sigs = [derive_title(slug, rows, as_of, args.genre) for slug, rows in sorted(titles.items())]
    verdicts = [gate_verdict(s, event_planned=args.event_planned) for s in sigs]
    md = render(as_of, sigs, verdicts, logs, notes)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(md, encoding="utf-8")
    print(f"wrote {out_path}")
    if args.print or args.sample:
        print(md)
    return 0


if __name__ == "__main__":
    sys.exit(main())
