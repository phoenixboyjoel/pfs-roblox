"""Unit tests for the pure parts of scripts/scout.py (no network)."""
from __future__ import annotations

import datetime as dt
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import scout  # noqa: E402

NOW = dt.datetime(2026, 11, 1, tzinfo=dt.timezone.utc)


def entry(uid, name, playing=1000):
    return {"universeId": uid, "name": name, "playerCount": playing, "rootPlaceId": uid * 10, "canonicalUrlPath": f"/games/{uid * 10}/x"}


def detail(name, playing, visits, days_old, max_players=6, avatar="MorphToR15"):
    created = (NOW - dt.timedelta(days=days_old)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    return {"name": name, "playing": playing, "visits": visits, "created": created, "updated": created, "maxPlayers": max_players, "universeAvatarType": avatar, "creator": {"name": "c", "type": "Group", "id": 1}, "_votes": {"upVotes": 90, "downVotes": 10}}


class RegexTests(unittest.TestCase):
    def test_reskin_detection(self):
        self.assertTrue(scout.is_reskin("MODDED 999X ADMIN PANEL Steal an Egg"))
        self.assertTrue(scout.is_reskin("Kick for OP ADMIN X999B"))
        self.assertFalse(scout.is_reskin("[X50] +1 Speed Keyboard Escape"))
        self.assertFalse(scout.is_reskin("[8x] Kick a Lucky Block"))
        self.assertFalse(scout.is_reskin("Co-op Obby"))

    def test_ip_hazard(self):
        self.assertEqual(scout.ip_hazard("Steal a Brainrot"), "brainrot")
        self.assertEqual(scout.ip_hazard("Tower [Squid Game]"), "squid game")
        self.assertIsNone(scout.ip_hazard("Steal An Egg"))
        self.assertIsNone(scout.ip_hazard("Supersonic Racer"))


class RecordAndScoreTests(unittest.TestCase):
    def test_build_record_fields(self):
        r = scout.build_record("steal", entry(1, "Steal a Thing"), detail("Steal a Thing", 5000, 1_000_000, 30), NOW)
        self.assertEqual(r["days_since_creation"], 30)
        self.assertEqual(r["playing_per_1m_visits"], 5000.0)
        self.assertEqual(r["like_ratio"], 0.9)
        self.assertFalse(r["is_reskin"])
        self.assertIsNone(r["ip_hazard"])

    def test_build_record_without_detail(self):
        r = scout.build_record("steal", entry(1, "Steal a Thing", 77), None, NOW)
        self.assertEqual(r["playing"], 77)
        self.assertIsNone(r["days_since_creation"])

    def test_prefix_stats_and_trailing(self):
        recs = [
            scout.build_record("kick", entry(1, "Kick a Block"), detail("Kick a Block", 20000, 1e8, 200), NOW),
            scout.build_record("kick", entry(2, "Kick a Block MODDED 999X"), detail("Kick a Block MODDED 999X", 3000, 1e6, 10), NOW),
            scout.build_record("kick", entry(3, "Kick ADMIN PANEL X999"), detail("Kick ADMIN PANEL X999", 2000, 1e6, 10), NOW),
            scout.build_record("kick", entry(4, "Kick a Crate"), detail("Kick a Crate", 1500, 1e6, 20), NOW),
        ]
        st = scout.prefix_stats(recs)
        self.assertEqual(st["leader"]["universeId"], 1)
        self.assertEqual(st["second_mover"]["universeId"], 4)
        self.assertTrue(st["trailing_phase"])
        self.assertAlmostEqual(st["reskin_share_top20"], 0.5)

    def test_score_window_and_penalties(self):
        open_stats = {"second_mover": None, "trailing_phase": False, "ratio_top_tertile_cutoff": 100.0}
        good = scout.build_record("steal", entry(1, "Steal a Forest"), detail("Steal a Forest", 5000, 1e6, 25), NOW)
        s, why = scout.score(good, open_stats, None)
        self.assertEqual(s, 35 + 20 + 15 + 15 + 5 + 5)
        self.assertTrue(any("2-6 week window" in w for w in why))
        old = scout.build_record("steal", entry(2, "Steal a Rock"), detail("Steal a Rock", 5000, 1e6, 90), NOW)
        self.assertLess(scout.score(old, open_stats, None)[0], s)
        hazard = scout.build_record("steal", entry(3, "Steal a Brainrot"), detail("Steal a Brainrot", 5000, 1e6, 25), NOW)
        self.assertEqual(scout.score(hazard, open_stats, None)[0], s - 40)
        reskin = scout.build_record("steal", entry(4, "Steal a Forest MODDED 999X"), detail("Steal a Forest MODDED 999X", 5000, 1e6, 25), NOW)
        self.assertEqual(scout.score(reskin, open_stats, None)[0], s - 20)

    def test_score_with_prior_snapshot_delta(self):
        stats = {"second_mover": {"name": "x", "share_of_leader": 0.5}, "trailing_phase": True, "ratio_top_tertile_cutoff": None}
        r = scout.build_record("egg", entry(1, "Ride An Egg"), detail("Ride An Egg", 8000, 1e6, 30), NOW)
        s_up, why = scout.score(r, stats, {"playing": 6000})
        self.assertEqual(r["delta_7d_playing"], 2000)
        self.assertTrue(any("rising" in w for w in why))
        r2 = scout.build_record("egg", entry(1, "Ride An Egg"), detail("Ride An Egg", 8000, 1e6, 30), NOW)
        s_down, _ = scout.score(r2, stats, {"playing": 9000})
        self.assertEqual(s_up - s_down, 10)


class SnapshotTests(unittest.TestCase):
    def test_find_prior_snapshot_respects_min_age(self):
        import json
        import tempfile

        d = Path(tempfile.mkdtemp())
        (d / "2026-10-20.json").write_text(json.dumps({"date": "2026-10-20", "games": []}))
        (d / "2026-10-30.json").write_text(json.dumps({"date": "2026-10-30", "games": []}))
        prior = scout.find_prior_snapshot(d, dt.date(2026, 11, 1))
        self.assertEqual(prior["date"], "2026-10-20")
        self.assertIsNone(scout.find_prior_snapshot(d, dt.date(2026, 10, 21)))

    def test_render_md_handles_errors_and_empty(self):
        md = scout.render_md(dt.date(2026, 11, 1), {"steal": {"error": "boom"}}, [], {"steal": "boom"}, None)
        self.assertIn("## Errors", md)
        self.assertIn("Differentiator checklist", md)


if __name__ == "__main__":
    unittest.main()
