"""Unit tests for the pure parts of scripts/rbx_cloud.py.

    python3 -m unittest discover scripts/tests
"""
from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import rbx_cloud as rc  # noqa: E402


class GameConfigRegexTests(unittest.TestCase):
    def test_parses_ids(self):
        src = """--!strict
local GameConfig = {
\tUniverseId = 10563114921,
\tPlaceId = 107778070777162, -- root place
\tGroupId=825735094,
}
return GameConfig
"""
        cfg = rc.parse_game_config(src)
        self.assertEqual(cfg["universe"], 10563114921)
        self.assertEqual(cfg["place"], 107778070777162)
        self.assertEqual(cfg["group"], 825735094)

    def test_missing_ids_are_none(self):
        cfg = rc.parse_game_config("--!strict\nreturn { Name = 'x' }\n")
        self.assertIsNone(cfg["universe"])
        self.assertIsNone(cfg["place"])

    def test_does_not_match_prefixed_names(self):
        cfg = rc.parse_game_config("local TestUniverseId = 5\nlocal UniverseId = 7\n")
        self.assertEqual(cfg["universe"], 7)

    def test_parses_camel_case(self):
        src = "GameConfig.game = {\n\tuniverseId = 123,\n\tplaceId = 456,\n\tgroupId = 789,\n}\n"
        cfg = rc.parse_game_config(src)
        self.assertEqual(cfg, {"universe": 123, "place": 456, "group": 789})

    def test_camel_case_prefix_not_matched(self):
        cfg = rc.parse_game_config("local servePlaceId = 9\nplaceId = 4\n")
        self.assertEqual(cfg["place"], 4)

    def test_real_template_game_config(self):
        """The shipped template must parse (review P3-1: it used to return all None)."""
        path = rc.REPO / "games" / "_template" / "src" / "shared" / "GameConfig.luau"
        self.assertEqual(path, rc.game_config_path("_template"))
        cfg = rc.parse_game_config(path.read_text(encoding="utf-8"))
        self.assertEqual(cfg["universe"], 0)
        self.assertEqual(cfg["place"], 0)
        self.assertEqual(cfg["group"], 0)


class SecretHeaderTests(unittest.TestCase):
    def test_secret_names(self):
        for name in ("x-api-key", "X-API-Key", "Authorization", "authorization", "X-Auth-Token",
                     "Proxy-Authorization", "X-Session-Token", "Cookie", "x-client-secret"):
            self.assertTrue(rc.is_secret_header(name), name)
        for name in ("Content-Type", "Accept", "User-Agent", "Content-Length"):
            self.assertFalse(rc.is_secret_header(name), name)

    def test_dry_run_redacts_authorization(self):
        lines: list[str] = []
        t = rc.Transport(dry_run=True, log=lines.append)
        t.request("GET", "https://example.invalid/x", headers={
            "Authorization": "Bearer SECRET123",
            "x-api-key": "KEY456",
            "Content-Type": "application/json",
        })
        joined = "\n".join(lines)
        self.assertNotIn("SECRET123", joined)
        self.assertNotIn("KEY456", joined)
        self.assertIn("application/json", joined)
        self.assertEqual(joined.count("<redacted>"), 2)


class UpdateMaskTests(unittest.TestCase):
    def test_mask_is_top_level_keys_in_order(self):
        mask = rc.build_update_mask({"visibility": "PUBLIC", "desktopEnabled": True, "ageRating": "AGE_RATING_ALL"})
        self.assertEqual(mask, "visibility,desktopEnabled,ageRating")

    def test_rejects_unknown_field(self):
        with self.assertRaises(ValueError):
            rc.build_update_mask({"privateServerPrice": 0})  # legacy name, not the v2 field

    def test_rejects_bad_enum(self):
        with self.assertRaises(ValueError):
            rc.build_update_mask({"visibility": "public"})
        with self.assertRaises(ValueError):
            rc.build_update_mask({"ageRating": "13+"})

    def test_social_link_shape(self):
        self.assertEqual(rc.build_update_mask({"discordSocialLink": {"title": "t", "uri": "u"}}), "discordSocialLink")
        self.assertEqual(rc.build_update_mask({"discordSocialLink": None}), "discordSocialLink")
        with self.assertRaises(ValueError):
            rc.build_update_mask({"discordSocialLink": "https://x"})

    def test_empty_patch(self):
        with self.assertRaises(ValueError):
            rc.build_update_mask({})


class MultipartQuoteTests(unittest.TestCase):
    def test_quote_and_crlf_escaped(self):
        body, _ = rc.encode_multipart({"fileContent": ('a"b\r\nX-Evil: 1.glb', b"x", "model/gltf-binary")},
                                      boundary="B")
        self.assertIn(b'filename="a%22b%0D%0AX-Evil: 1.glb"', body)
        self.assertNotIn(b"\r\nX-Evil", body)

    def test_plain_filename_unchanged(self):
        self.assertEqual(rc.multipart_quote("crate.glb"), "crate.glb")


class MultipartTests(unittest.TestCase):
    def test_body_layout(self):
        body, ctype = rc.encode_multipart(
            {
                "request": ("", b'{"assetType":"Model"}', "application/json"),
                "fileContent": ("crate.glb", b"\x00\x01binary", "model/gltf-binary"),
            },
            boundary="BOUND",
        )
        self.assertEqual(ctype, "multipart/form-data; boundary=BOUND")
        expected = (
            b"--BOUND\r\n"
            b'Content-Disposition: form-data; name="request"\r\n'
            b"Content-Type: application/json\r\n\r\n"
            b'{"assetType":"Model"}\r\n'
            b"--BOUND\r\n"
            b'Content-Disposition: form-data; name="fileContent"; filename="crate.glb"\r\n'
            b"Content-Type: model/gltf-binary\r\n\r\n"
            b"\x00\x01binary\r\n"
            b"--BOUND--\r\n"
        )
        self.assertEqual(body, expected)

    def test_random_boundary_not_in_content(self):
        body, ctype = rc.encode_multipart({"a": ("", b"x", "text/plain")})
        boundary = ctype.split("boundary=")[1]
        self.assertTrue(body.startswith(b"--" + boundary.encode()))
        self.assertTrue(body.endswith(b"--" + boundary.encode() + b"--\r\n"))

    def test_content_type_map(self):
        self.assertEqual(rc.asset_content_type(Path("a.glb"), "Model"), "model/gltf-binary")
        self.assertEqual(rc.asset_content_type(Path("a.rbxm"), "Model"), "model/x-rbxm")
        self.assertEqual(rc.asset_content_type(Path("a.PNG"), "Decal"), "image/png")
        self.assertEqual(rc.asset_content_type(Path("a.mp3"), "Audio"), "audio/mpeg")


class PollTests(unittest.TestCase):
    def test_polls_until_done(self):
        states = iter(["QUEUED", "PROCESSING", "PROCESSING", "COMPLETE"])
        clock = {"t": 0.0}
        sleeps = []

        def fake_sleep(s):
            sleeps.append(s)
            clock["t"] += s

        result = rc.poll(
            fetch=lambda: {"state": next(states)},
            is_done=lambda r: r["state"] in ("COMPLETE", "FAILED"),
            interval=3,
            timeout=100,
            sleep=fake_sleep,
            now=lambda: clock["t"],
        )
        self.assertEqual(result["state"], "COMPLETE")
        self.assertEqual(sleeps, [3, 3, 3])

    def test_times_out(self):
        clock = {"t": 0.0}

        def fake_sleep(s):
            clock["t"] += s

        with self.assertRaises(TimeoutError):
            rc.poll(lambda: {"state": "PROCESSING"}, lambda r: False, interval=10, timeout=25, sleep=fake_sleep, now=lambda: clock["t"])


class FakeTransport:
    """Scripted transport: list of (status, headers, body-bytes) responses in order."""

    def __init__(self, responses):
        self.responses = list(responses)
        self.calls = []
        self.dry_run = False

    def request(self, method, url, headers=None, data=None, timeout=120):
        self.calls.append((method, url, headers or {}, data))
        status, hdrs, body = self.responses.pop(0)
        if status >= 400:
            raise rc.CloudError(status, rc.explain_status(status, body.decode()), body.decode())
        return status, hdrs, body


class RetryTransportTests(unittest.TestCase):
    """Exercise Transport's retry loop with a monkeypatched urlopen."""

    def test_retries_on_429_then_succeeds(self):
        import urllib.error
        import urllib.request

        attempts = {"n": 0}

        class Resp:
            status = 200
            headers = {}

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def read(self):
                return b'{"versionNumber": 9}'

        def fake_urlopen(req, timeout=0):
            attempts["n"] += 1
            if attempts["n"] < 3:
                raise urllib.error.HTTPError(req.full_url, 429, "slow down", {"Retry-After": "1"}, None)
            return Resp()

        orig = urllib.request.urlopen
        urllib.request.urlopen = fake_urlopen
        try:
            sleeps = []
            t = rc.Transport(sleep=sleeps.append, log=lambda *a: None)
            status, _, raw = t.request("POST", "https://apis.roblox.com/x", {}, b"")
        finally:
            urllib.request.urlopen = orig
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(raw)["versionNumber"], 9)
        self.assertEqual(attempts["n"], 3)
        self.assertEqual(len(sleeps), 2)

    def test_401_is_not_retried_and_explained(self):
        import urllib.error
        import urllib.request

        def fake_urlopen(req, timeout=0):
            raise urllib.error.HTTPError(req.full_url, 401, "nope", {}, None)

        orig = urllib.request.urlopen
        urllib.request.urlopen = fake_urlopen
        try:
            t = rc.Transport(sleep=lambda s: None, log=lambda *a: None)
            with self.assertRaises(rc.CloudError) as cm:
                t.request("GET", "https://apis.roblox.com/x", {})
        finally:
            urllib.request.urlopen = orig
        self.assertEqual(cm.exception.status, 401)
        self.assertIn("ROBLOX_OPEN_CLOUD_KEY", str(cm.exception))


class UrlAndLogShapeTests(unittest.TestCase):
    def test_task_urls(self):
        self.assertEqual(rc.task_create_url(1, 2, None), "https://apis.roblox.com/cloud/v2/universes/1/places/2/luau-execution-session-tasks")
        self.assertEqual(rc.task_create_url(1, 2, 7), "https://apis.roblox.com/cloud/v2/universes/1/places/2/versions/7/luau-execution-session-tasks")
        self.assertEqual(rc.task_logs_url("universes/1/places/2/luau-execution-session-tasks/abc"), "https://apis.roblox.com/cloud/v2/universes/1/places/2/luau-execution-session-tasks/abc/logs")

    def test_flatten_logs_flat_and_structured(self):
        flat = {"luauExecutionSessionTaskLogs": [{"path": "p", "messages": ["a", "b"]}]}
        self.assertEqual(rc.flatten_logs(flat), ["a", "b"])
        structured = {"luauExecutionSessionTaskLogs": [{"structuredMessages": [{"message": "x", "messageType": "OUTPUT"}]}]}
        self.assertEqual(rc.flatten_logs(structured), ["[OUTPUT] x"])
        self.assertEqual(rc.flatten_logs({}), [])

    def test_game_info_summary(self):
        games = [{"id": 1, "name": "G", "creator": {"name": "C", "type": "Group"}, "visits": 10, "playing": 2, "favoritedCount": 3}]
        votes = [{"id": 1, "upVotes": 9, "downVotes": 1}]
        rows = rc.summarize_game_info(games, votes)
        self.assertEqual(rows[0]["likeRatio"], 0.9)
        self.assertEqual(rows[0]["creator"], "C")


class SmokeFlowTests(unittest.TestCase):
    """End-to-end smoke flow against a fake transport (create -> poll -> logs)."""

    def test_smoke_complete(self):
        import argparse
        import os
        import tempfile

        responses = [
            (200, {}, json.dumps({"path": "universes/1/places/2/luau-execution-session-tasks/t1", "state": "QUEUED"}).encode()),
            (200, {}, json.dumps({"state": "PROCESSING"}).encode()),
            (200, {}, json.dumps({"state": "COMPLETE", "output": {"results": [3]}}).encode()),
            (200, {}, json.dumps({"luauExecutionSessionTaskLogs": [{"messages": ["hello"]}]}).encode()),
        ]
        ft = FakeTransport(responses)
        with tempfile.NamedTemporaryFile("w", suffix=".luau", delete=False) as fh:
            fh.write("return 1+2")
            script = fh.name
        os.environ["ROBLOX_OPEN_CLOUD_KEY"] = "test-key"
        orig_sleep = rc.time.sleep
        rc.time.sleep = lambda s: None
        try:
            args = argparse.Namespace(game=None, universe=1, place=2, version=None, script=script, timeout=10)
            rc.LOG_DIR = Path(tempfile.mkdtemp())
            rc_code = rc.cmd_smoke(args, ft)
        finally:
            rc.time.sleep = orig_sleep
            os.unlink(script)
        self.assertEqual(rc_code, 0)
        self.assertEqual(ft.calls[0][0], "POST")
        self.assertTrue(ft.calls[0][1].endswith("/universes/1/places/2/luau-execution-session-tasks"))
        self.assertEqual(ft.calls[0][2]["x-api-key"], "test-key")
        self.assertTrue(ft.calls[-1][1].endswith("/t1/logs"))

    def test_smoke_failed_returns_nonzero(self):
        import argparse
        import os
        import tempfile

        responses = [
            (200, {}, json.dumps({"path": "universes/1/places/2/luau-execution-session-tasks/t2", "state": "QUEUED"}).encode()),
            (200, {}, json.dumps({"state": "FAILED", "error": {"code": "SCRIPT_ERROR", "message": "boom"}}).encode()),
            (200, {}, json.dumps({"luauExecutionSessionTaskLogs": []}).encode()),
        ]
        ft = FakeTransport(responses)
        with tempfile.NamedTemporaryFile("w", suffix=".luau", delete=False) as fh:
            fh.write("error('boom')")
            script = fh.name
        os.environ["ROBLOX_OPEN_CLOUD_KEY"] = "test-key"
        orig_sleep = rc.time.sleep
        rc.time.sleep = lambda s: None
        try:
            rc.LOG_DIR = Path(tempfile.mkdtemp())
            code = rc.cmd_smoke(argparse.Namespace(game=None, universe=1, place=2, version=None, script=script, timeout=10), ft)
        finally:
            rc.time.sleep = orig_sleep
            os.unlink(script)
        self.assertEqual(code, 1)


if __name__ == "__main__":
    unittest.main()
