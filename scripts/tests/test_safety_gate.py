"""Unit tests for scripts/checks/safety_gate.py (the r6-avatar rule)."""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "checks"))

import safety_gate as sg  # noqa: E402

PROJECT = sg.REPO / "games" / "demo" / "default.project.json"


def r6_hits(line: str, path: Path = PROJECT) -> int:
    out: list[sg.Violation] = []
    sg.check_json(path, line, out)
    return sum(1 for v in out if v.rule == "r6-avatar")


class AvatarRuleTests(unittest.TestCase):
    def test_r15_passes_in_every_form(self):
        for value in ('"R15"', '"Enum.GameAvatarType.R15"', "1", '{"Enum": 1}'):
            with self.subTest(value=value):
                self.assertEqual(r6_hits(f'        "GameSettingsAvatar": {value},'), 0)

    def test_player_choice_fails(self):
        self.assertEqual(r6_hits('        "GameSettingsAvatar": "PlayerChoice",'), 1)
        self.assertEqual(r6_hits('        "AvatarType": "PlayerChoice"'), 1)

    def test_r6_fails(self):
        self.assertGreaterEqual(r6_hits('        "GameSettingsAvatar": "R6",'), 1)

    def test_numeric_and_explicit_enum_non_r15_fail(self):
        for value in ("0", "2", '{"Enum": 2}', '{"Enum": 0}'):
            with self.subTest(value=value):
                self.assertEqual(r6_hits(f'        "GameSettingsAvatar": {value},'), 1)

    def test_unreadable_value_fails_closed(self):
        self.assertEqual(r6_hits('        "GameSettingsAvatar": {'), 1)

    def test_morph_to_r6_fails(self):
        self.assertEqual(r6_hits('        "MorphToR6": true,'), 1)

    def test_only_project_and_meta_json_are_checked(self):
        other = sg.REPO / "games" / "demo" / "data.json"
        self.assertEqual(r6_hits('    "GameSettingsAvatar": "PlayerChoice",', other), 0)

    def test_template_project_is_clean(self):
        path = sg.REPO / "games" / "_template" / "default.project.json"
        out: list[sg.Violation] = []
        sg.check_json(path, path.read_text(encoding="utf-8"), out)
        self.assertEqual([v for v in out if v.rule == "r6-avatar"], [])


if __name__ == "__main__":
    unittest.main()
