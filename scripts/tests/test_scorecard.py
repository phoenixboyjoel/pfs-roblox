"""Unit tests for scripts/scorecard.py (header detection, value parsing, gate verdicts)."""
from __future__ import annotations

import datetime as dt
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import scorecard as sc  # noqa: E402


class HeaderDetectionTests(unittest.TestCase):
    def test_maps_common_creator_hub_headers(self):
        header = ["Date", "Experience", "Acquisition Source", "DAU", "Visits", "New Users", "Peak CCU", "Avg Session Length", "D1 Retention", "D7 Retention", "D28 Retention", "Play-through Rate", "First-play Bounce <60s", "Play Days per User", "Robux Earned", "HEP Progress"]
        m = sc.map_columns(header)
        self.assertEqual(m["date"], "Date")
        self.assertEqual(m["title"], "Experience")
        self.assertEqual(m["source"], "Acquisition Source")
        self.assertEqual(m["dau"], "DAU")
        self.assertEqual(m["peak_ccu"], "Peak CCU")
        self.assertEqual(m["avg_session"], "Avg Session Length")
        self.assertEqual(m["d1"], "D1 Retention")
        self.assertEqual(m["d7"], "D7 Retention")
        self.assertEqual(m["d28"], "D28 Retention")
        self.assertEqual(m["play_through"], "Play-through Rate")
        self.assertEqual(m["bounce_60"], "First-play Bounce <60s")
        self.assertEqual(m["play_days"], "Play Days per User")
        self.assertEqual(m["robux"], "Robux Earned")
        self.assertEqual(m["hep"], "HEP Progress")

    def test_alternate_spellings(self):
        m = sc.map_columns(["day", "daily active users", "day 1 retention", "day 7 retention", "average session (min)", "bounce rate", "qualified play rate", "concurrent players"])
        self.assertEqual(m["date"], "day")
        self.assertEqual(m["dau"], "daily active users")
        self.assertEqual(m["d1"], "day 1 retention")
        self.assertEqual(m["d7"], "day 7 retention")
        self.assertEqual(m["avg_session"], "average session (min)")
        self.assertEqual(m["bounce_60"], "bounce rate")
        self.assertEqual(m["play_through"], "qualified play rate")
        self.assertEqual(m["ccu"], "concurrent players")


class ValueParsingTests(unittest.TestCase):
    def test_numbers_and_percents(self):
        self.assertEqual(sc.to_num("1,234"), 1234.0)
        self.assertAlmostEqual(sc.to_num("12%"), 0.12)
        self.assertIsNone(sc.to_num("n/a"))
        self.assertIsNone(sc.to_num(""))

    def test_session_lengths_to_minutes(self):
        self.assertAlmostEqual(sc.to_num("6m 10s"), 6 + 10 / 60)
        self.assertAlmostEqual(sc.to_num("0:06:10"), 6 + 10 / 60)
        self.assertAlmostEqual(sc.to_num("45s"), 0.75)
        self.assertAlmostEqual(sc.to_num("1h 2m"), 62)
        self.assertAlmostEqual(sc.to_num("2.5 min"), 2.5)

    def test_rate_normalisation(self):
        self.assertAlmostEqual(sc.as_rate(15.0), 0.15)
        self.assertAlmostEqual(sc.as_rate(0.15), 0.15)
        self.assertIsNone(sc.as_rate(None))

    def test_dates(self):
        self.assertEqual(sc.parse_date("2026-11-01"), dt.date(2026, 11, 1))
        self.assertEqual(sc.parse_date("2026-11-01T12:00:00Z"), dt.date(2026, 11, 1))
        self.assertEqual(sc.parse_date("11/01/2026"), dt.date(2026, 11, 1))
        self.assertIsNone(sc.parse_date("nope"))

    def test_slug_from_filename(self):
        self.assertEqual(sc.slug_from_filename(Path("kick-a-crate-analytics.csv")), "kick-a-crate")
        self.assertEqual(sc.slug_from_filename(Path("Steal_Eggs_export_2026-11-01.csv")), "steal-eggs")


def sig(**kw) -> dict:
    base = {"slug": "t", "genre": "trend", "day": 3, "new_users_total": 500, "bounce_60": 0.2, "survival_5": 0.5, "avg_session": 6.0, "d1": 0.2, "d7": None, "ccu_now": None, "ccu_week1_peak": None, "ccu_30d_ago": None, "cliff_10_14": False}
    base.update(kw)
    return base


class GateVerdictTests(unittest.TestCase):
    def test_pre_48h_waits(self):
        self.assertEqual(sc.gate_verdict(sig(day=1))["verdict"], "wait")

    def test_48h_kill_on_bounce(self):
        v = sc.gate_verdict(sig(day=2, bounce_60=0.55))
        self.assertEqual(v["gate"], "T+48h")
        self.assertEqual(v["verdict"], "kill")

    def test_48h_kill_on_survival(self):
        self.assertEqual(sc.gate_verdict(sig(day=3, bounce_60=0.1, survival_5=0.2))["verdict"], "kill")

    def test_48h_continue(self):
        v = sc.gate_verdict(sig(day=3, avg_session=5.0, d1=0.15))
        self.assertEqual(v["verdict"], "continue")

    def test_48h_obby_needs_25(self):
        self.assertEqual(sc.gate_verdict(sig(day=3, genre="obby", d1=0.2))["verdict"], "iterate")
        self.assertEqual(sc.gate_verdict(sig(day=3, genre="obby", d1=0.25))["verdict"], "continue")

    def test_48h_provisional_under_200_sessions(self):
        v = sc.gate_verdict(sig(day=3, new_users_total=120))
        self.assertTrue(any("provisional" in r for r in v["reasons"]))

    def test_7d_archive_iterate_promote(self):
        self.assertEqual(sc.gate_verdict(sig(day=7, d7=0.05))["verdict"], "archive")
        self.assertEqual(sc.gate_verdict(sig(day=8, d7=0.10))["verdict"], "iterate")
        v = sc.gate_verdict(sig(day=9, d7=0.16, d1=0.22))
        self.assertEqual(v["verdict"], "promote-recommend")
        self.assertIn("OG-4", v["needs_joel"])
        self.assertEqual(sc.gate_verdict(sig(day=9, d7=0.16, d1=0.18))["verdict"], "iterate")
        self.assertEqual(sc.gate_verdict(sig(day=9, d7=None))["verdict"], "insufficient data")

    def test_14_28d_double_down_and_cliff(self):
        self.assertEqual(sc.gate_verdict(sig(day=20, ccu_now=60, ccu_week1_peak=100))["verdict"], "double-down")
        self.assertEqual(sc.gate_verdict(sig(day=20, ccu_now=30, ccu_week1_peak=100))["verdict"], "iterate")
        self.assertEqual(sc.gate_verdict(sig(day=15, cliff_10_14=True, ccu_now=90, ccu_week1_peak=100))["verdict"], "flag-cliff")

    def test_live_archive_rule(self):
        v = sc.gate_verdict(sig(day=45, ccu_now=30, ccu_30d_ago=100))
        self.assertEqual(v["verdict"], "archive")
        self.assertIsNone(v["needs_joel"])
        v = sc.gate_verdict(sig(day=45, ccu_now=30, ccu_30d_ago=100), group_members=60_000)
        self.assertIn("OG-7", v["needs_joel"])
        self.assertEqual(sc.gate_verdict(sig(day=45, ccu_now=30, ccu_30d_ago=100), event_planned=True)["verdict"], "hold")
        self.assertEqual(sc.gate_verdict(sig(day=45, ccu_now=50, ccu_30d_ago=100))["verdict"], "hold")


class EndToEndSampleTests(unittest.TestCase):
    def test_sample_fixture_runs_and_prefers_organic_cohort(self):
        as_of = dt.date(2026, 11, 1)
        tmp = Path(tempfile.mkdtemp()) / "exports"
        sc.write_sample(tmp, as_of)
        titles = sc.load_exports(tmp)
        self.assertEqual(set(titles), {"steal-eggs-proto", "kick-a-crate", "pop-a-nest"})
        s = sc.derive_title("steal-eggs-proto", titles["steal-eggs-proto"], as_of)
        self.assertTrue(s["organic_only"])
        self.assertAlmostEqual(s["d1"], 0.24)
        self.assertAlmostEqual(s["d7"], 0.17)
        self.assertAlmostEqual(s["bounce_60"], 0.18)
        self.assertAlmostEqual(s["avg_session"], 6 + 10 / 60, places=3)
        self.assertEqual(s["day"], 9)
        self.assertEqual(sc.gate_verdict(s)["verdict"], "promote-recommend")
        k = sc.derive_title("kick-a-crate", titles["kick-a-crate"], as_of)
        self.assertEqual(sc.gate_verdict(k)["verdict"], "kill")
        p = sc.derive_title("pop-a-nest", titles["pop-a-nest"], as_of)
        self.assertEqual(sc.gate_verdict(p)["verdict"], "double-down")

    def test_render_has_three_line_summary(self):
        md = sc.render(dt.date(2026, 11, 1), [], [], {}, [])
        self.assertIn("1. What changed:", md)
        self.assertIn("2. What the agent decided:", md)
        self.assertIn("3. What needs Joel: nothing", md)

    def test_empty_exports_dir_is_fine(self):
        self.assertEqual(sc.load_exports(Path(tempfile.mkdtemp())), {})


if __name__ == "__main__":
    unittest.main()
