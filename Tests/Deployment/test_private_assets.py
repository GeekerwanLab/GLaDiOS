"""Offline release state machine tests. All gh calls are intercepted."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Build"))
try:
    import private_assets as assets
finally:
    sys.path.pop(0)

DATA = b"synthetic engine payload"
DIGEST = hashlib.sha256(DATA).hexdigest()
TAG = "build-deps-1023-arm64-" + DIGEST
FILE = "iDeck-engine-1023-arm64-" + DIGEST + ".zip"
ARGS = (TAG, FILE, len(DATA), DIGEST)
OLD = ("build-deps-1023-arm64-v1", "iDeck-engine-1023-arm64-v1.zip", len(DATA), DIGEST)
REPO = "GeekerwanLab/GLaDiOS"


class PrivateAssetTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.local = Path(directory.name) / "input.zip"
        self.local.write_bytes(DATA)
        self.repo = dict(full_name=REPO, private=False, visibility="public")
        self.release = None
        self.writes = []
        self.interrupt = None
        mock = patch.object(assets.subprocess, "run", side_effect=self.fake)
        self.run = mock.start()
        self.addCleanup(mock.stop)

    def fake(self, cmd, *, env, input, capture_output, timeout):
        self.assertEqual(cmd[0], "gh")
        self.assertEqual(env["GH_HOST"], "github.com")
        self.assertTrue(capture_output)
        if cmd[1] == "release":
            self.assertEqual(cmd[2:4], ["upload", TAG])
            self.assertEqual(cmd[5:], ["--repo", "github.com/" + REPO])
            path = Path(cmd[4])
            self.assertEqual(path.name, FILE)
            self.assertEqual(path.read_bytes(), DATA)
            self.assertEqual(self.release["assets"], [])
            self.writes.append("upload")
            self.release["assets"] = [dict(name=FILE, size=len(DATA), digest="sha256:" + DIGEST,
                                           state="uploaded")]
            value = None
        else:
            self.assertEqual(cmd[1:4], ["api", "--hostname", "github.com"])
            base = "repos/" + REPO
            if "--paginate" in cmd:
                self.assertEqual(cmd[4], base + "/releases?per_page=100")
                ids = b"42\n" if self.release else b""
                return subprocess.CompletedProcess(cmd, 0, stdout=ids)
            method, path = cmd[5:7]
            if method == "GET":
                self.assertIn(path, (base, base + "/releases/42"))
                value = self.repo if path == base else self.release
            else:
                self.assertEqual(cmd[7:], ["--input", "-"])
                body = json.loads(input)
                self.assertNotIn("[publish-gladios]", body["body"])
                self.assertIs(body["prerelease"], True)
                self.writes.append(method)
                if method == "POST":
                    self.assertEqual(path, base + "/releases")
                    self.assertIsNone(self.release)
                    self.assertEqual(body["target_commitish"], "main")
                    self.assertIs(body["draft"], True)
                    self.release = dict(id=42, assets=[], **body)
                else:
                    self.assertEqual((method, path), ("PATCH", base + "/releases/42"))
                    self.assertEqual(body["make_latest"], "false")
                    self.assertIs(body["draft"], False)
                    self.assertEqual(len(self.release["assets"]), 1)
                    self.release.update(body)
                value = self.release
        if self.interrupt and self.writes and self.writes[-1] == self.interrupt:
            self.interrupt = None
            return subprocess.CompletedProcess(cmd, 1, stderr=b"hidden redirect details")
        return subprocess.CompletedProcess(cmd, 0, stdout=json.dumps(value).encode())

    def test_create_verify_reuse_and_allow_sibling_sha256sums(self):
        assets.ensure(*ARGS, self.local)
        self.release["assets"].append(dict(name="SHA256SUMS", size=90, state="uploaded"))
        assets.ensure(*ARGS)
        assets.ensure(*ARGS, self.local)
        self.assertEqual(self.writes, ["POST", "upload", "PATCH"])
        self.assertFalse(self.release["draft"])

    def test_each_interruption_is_recoverable(self):
        for when in ("POST", "upload", "PATCH"):
            with self.subTest(when=when):
                self.release, self.writes, self.interrupt = None, [], when
                with self.assertRaises(ValueError) as error:
                    assets.ensure(*ARGS, self.local)
                self.assertNotIn("hidden", str(error.exception))
                if self.release["draft"]:
                    with self.assertRaises(ValueError):
                        assets.ensure(*ARGS)
                assets.ensure(*ARGS, self.local)
                self.assertEqual(self.writes, ["POST", "upload", "PATCH"])

    def test_invalid_local_inputs_never_contact_github(self):
        for args in [(TAG, OLD[1], *ARGS[2:]), ("other", *ARGS[1:]),
                     (TAG, FILE, 0, DIGEST), (TAG, FILE, len(DATA), "a" * 64)]:
            with self.assertRaises(ValueError):
                assets.ensure(*args, self.local)
        self.local.write_bytes(b"x" * len(DATA))
        with self.assertRaises(ValueError):
            assets.ensure(*ARGS, self.local)
        self.run.assert_not_called()

    def test_refuse_unexpected_repository(self):
        with patch.dict(self.repo, dict(full_name=REPO + "-beta")), self.assertRaises(ValueError):
            assets.ensure(*ARGS, self.local)
        self.assertEqual(self.writes, [])

    def test_verify_only_and_legacy_cannot_create(self):
        for args in (ARGS, OLD):
            with self.assertRaises(ValueError):
                assets.ensure(*args)
        with self.assertRaises(ValueError):
            assets.ensure(*OLD, self.local)
        self.assertEqual(self.writes, [])
        assets.ensure(*ARGS, self.local)
        self.release["tag_name"] = OLD[0]
        self.release["assets"][0]["name"] = OLD[1]
        assets.ensure(*OLD)
        self.assertEqual(self.writes, ["POST", "upload", "PATCH"])

    def test_never_repair_conflicts(self):
        assets.ensure(*ARGS, self.local)
        self.writes.clear()
        for change in (dict(assets=[]), dict(assets=self.release["assets"] * 2),
                       dict(prerelease=False), dict(tag_name="other"), dict(body="x\n[publish-gladios]\n"),
                       dict(draft=True, target_commitish="other")):
            with patch.dict(self.release, change), self.assertRaises(ValueError):
                assets.ensure(*ARGS, self.local)
        for draft in (False, True):
            self.release["draft"] = draft
            for change in (dict(name="other.zip"), dict(size=1), dict(digest=None), dict(state="starter")):
                with patch.dict(self.release["assets"][0], change), self.assertRaises(ValueError):
                    assets.ensure(*ARGS, self.local)
        self.assertEqual(self.writes, [])
