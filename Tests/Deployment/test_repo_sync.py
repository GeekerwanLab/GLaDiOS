# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the dependency CLI in disposable repositories with file-only Git transport."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


class RepoSyncTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env.update(GIT_ALLOW_PROTOCOL="file", GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
        (self.root / "scripts").mkdir()
        for script in ("sync.py", "gen_notices.py"):
            shutil.copy(Path(__file__).resolve().parents[2] / "scripts" / script, self.root / "scripts")
        (self.root / "legal").mkdir()
        (self.root / "legal/notices_base.md").write_text("Base notices\n")
        self.remote = self.root / "source"
        self.vendor = self.root / "vendor"
        self.first = self.vendor / "first"
        self.second = self.vendor / "second"
        self.deps = {
            name: dict(repo=f"test/{name}", path=f"vendor/{name}", branch="main", commit="a" * 40,
                       url=str(self.remote), ssh_url=str(self.remote), license="MIT", mode="fork",
                       visibility="public", profiles=["full"])
            for name in ("first", "second")
        }

    def git(self, path, *args):
        return subprocess.check_output(
            ["git", "-C", str(path), "-c", "user.name=Test", "-c", "user.email=test@example.org", *args],
            text=True, env=self.env,
        ).strip()

    def commit(self, filename):
        if not self.remote.exists():
            self.git(self.root, "init", "-q", "-b", "main", str(self.remote))
        (self.remote / filename).write_text(filename)
        self.git(self.remote, "add", filename)
        self.git(self.remote, "commit", "-qm", filename)
        return self.git(self.remote, "rev-parse", "HEAD")

    def save_lock(self, pin=None):
        if pin:
            for dep in self.deps.values():
                dep["commit"] = pin
        lock = dict(organization="test", schema_version=1, profiles={"full": "All"}, dependencies=self.deps)
        (self.root / "deps.lock.json").write_text(json.dumps(lock))
        subprocess.run([sys.executable, "-B", "scripts/gen_notices.py", "--write"], cwd=self.root,
                       env=self.env, check=True, stdout=subprocess.DEVNULL)

    def sync(self, *args, success=True):
        result = subprocess.run([sys.executable, "-B", "scripts/sync.py", *args], cwd=self.root,
                                env=self.env, capture_output=True, text=True)
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode == 0, success, output)
        self.assertNotIn("Traceback", output)
        return output

    def test_optional_sources_and_required_notices(self):
        self.save_lock()
        self.sync("--profile", "app")
        self.sync("--verify")
        self.assertIn("not checked out", self.sync("--list"))
        self.assertFalse(self.vendor.exists())
        (self.root / "THIRD-PARTY-NOTICES.md").write_text("stale")
        self.assertIn("THIRD-PARTY-NOTICES.md", self.sync("--verify", success=False))

    def test_missing_generator_blocks_verification_and_bump(self):
        self.save_lock()
        lock = self.root / "deps.lock.json"
        original = lock.read_bytes()
        (self.root / "scripts/gen_notices.py").unlink()
        self.assertIn("gen_notices.py", self.sync("--verify", success=False))
        self.assertIn("gen_notices.py", self.sync("--list"))
        self.sync("--bump", "first", "b" * 40, success=False)
        self.assertEqual(lock.read_bytes(), original)

    def test_invalid_pin_blocks_sync_even_when_notice_prefix_matches(self):
        self.save_lock(self.commit("base"))
        lock = self.root / "deps.lock.json"
        record = json.loads(lock.read_text())
        second = record["dependencies"]["second"]
        second["commit"] = second["commit"][:12] + "x" * 28
        lock.write_text(json.dumps(record))
        self.assertIn("SHA", self.sync("--verify", success=False))
        self.assertIn("INVALID", self.sync("--list"))
        self.sync("--profile", "full", success=False)
        self.sync("--checkout", "first", success=False)
        self.assertFalse(self.vendor.exists())

    def test_duplicate_paths_block_sync_before_creating_either_checkout(self):
        self.deps["first"]["commit"] = self.commit("base")
        self.deps["second"]["commit"] = self.commit("other")
        (self.root / "alias").symlink_to("vendor", target_is_directory=True)
        aliases = ["vendor/first", "vendor/./first/", "vendor/missing/../first", "alias/first"]
        if (self.root / "SCRIPTS").exists():
            aliases.append("VENDOR/First")
        else:
            self.deps["second"]["path"] = "VENDOR/First"
            self.save_lock()
            self.sync("--verify")
        for alias in aliases:
            with self.subTest(alias=alias):
                self.deps["second"]["path"] = alias
                self.save_lock()
                for args in (("--profile", "full"), ("--checkout", "first"), ("--verify",)):
                    output = self.sync(*args, success=False)
                    self.assertIn("duplicate", output)
                    self.assertIn("first", output)
                    self.assertIn("second", output)
                    self.assertNotIn("[OK]", output)
                self.assertFalse(self.vendor.exists())

    def test_symlink_to_existing_checkout_blocks_fetch(self):
        old = self.commit("base")
        self.git(self.root, "clone", "-q", str(self.remote), str(self.first))
        self.second.symlink_to(self.first, target_is_directory=True)
        fetch_head = self.first / ".git/FETCH_HEAD"
        fetch_head.write_text(old + "\n")
        self.save_lock(self.commit("other"))
        self.assertIn("duplicate", self.sync("--profile", "full", success=False))
        self.assertEqual(self.git(self.first, "rev-parse", "HEAD"), old)
        self.assertEqual(fetch_head.read_text(), old + "\n")

    def test_no_checkout_is_incomplete_even_with_untracked_files(self):
        self.save_lock(self.commit("base"))
        self.git(self.root, "clone", "-q", "--no-checkout", str(self.remote), str(self.first))
        notes = self.first / "notes"
        for with_notes in (False, True):
            with self.subTest(with_notes=with_notes):
                if with_notes:
                    notes.write_text("mine")
                self.assertIn("INCOMPLETE", self.sync("--list"))
                self.assertIn("--no-checkout", self.sync("--verify", success=False))
                self.assertIn("INCOMPLETE", self.sync("--checkout", "first", success=False))
                self.assertFalse((self.first / "base").exists())
                self.assertEqual(self.git(self.first, "symbolic-ref", "--short", "HEAD"), "main")
        self.assertEqual(notes.read_text(), "mine")
        self.assertFalse(self.second.exists())

    def test_matching_checkout_preserves_edits_and_reports_missing_working_files(self):
        self.save_lock(self.commit("base"))
        self.git(self.remote, "worktree", "add", "-q", "--detach", str(self.first))
        self.sync("--verify")
        base = self.first / "base"
        base.write_text("staged")
        self.git(self.first, "add", "base")
        base.write_text("local")
        self.sync("--verify")
        self.sync("--checkout", "first")
        self.assertEqual(self.git(self.first, "show", ":base"), "staged")
        self.assertEqual(base.read_text(), "local")
        base.unlink()
        self.assertIn("no working files", self.sync("--verify", success=False))
        self.assertIn("INCOMPLETE", self.sync("--checkout", "first", success=False))
        self.assertFalse(base.exists())
        self.assertEqual(self.git(self.first, "show", ":base"), "staged")
        notes = self.first / "notes"
        notes.write_text("keep this")
        self.assertIn("INCOMPLETE", self.sync("--verify", success=False))
        self.assertIn("INCOMPLETE", self.sync("--checkout", "first", success=False))
        self.assertEqual(notes.read_text(), "keep this")
        self.assertFalse(base.exists())
        self.assertEqual(self.git(self.first, "show", ":base"), "staged")

    def test_empty_commit_needs_no_working_files(self):
        self.git(self.root, "init", "-q", "-b", "main", str(self.remote))
        self.git(self.remote, "commit", "-qm", "empty", "--allow-empty")
        self.save_lock(self.git(self.remote, "rev-parse", "HEAD"))
        self.git(self.root, "clone", "-q", "--no-checkout", str(self.remote), str(self.first))
        self.sync("--verify")
        self.sync("--checkout", "first")
        self.assertEqual(list(self.first.iterdir()), [self.first / ".git"])

    def test_interrupted_init_can_resume_without_origin(self):
        self.save_lock(self.commit("base"))
        self.git(self.root, "init", "-q", str(self.first))
        self.assertIn("first", self.sync("--verify", success=False))
        self.assertIn("INCOMPLETE", self.sync("--list"))
        self.sync("--checkout", "first,second")
        self.sync("--verify")
        self.assertEqual((self.first / "base").read_text(), "base")
        self.assertEqual(self.git(self.second, "remote", "get-url", "origin"), str(self.remote))

    def test_retry_after_initial_fetch_failure_uses_requested_protocol(self):
        self.deps["first"]["url"] = str(self.root / "unavailable")
        self.save_lock(self.commit("base"))
        self.sync("--checkout", "first", success=False)
        self.sync("--checkout", "first", "--protocol", "ssh")
        self.assertEqual(self.git(self.first, "rev-parse", "HEAD"), self.deps["first"]["commit"])
        self.assertFalse(self.second.exists())

    def test_non_repository_is_left_alone(self):
        self.save_lock(self.commit("base"))
        self.first.mkdir(parents=True)
        (self.first / "notes").write_text("mine")
        self.sync("--verify", success=False)
        self.sync("--checkout", "first", success=False)
        self.assertEqual(list(self.first.iterdir()), [self.first / "notes"])

    def test_dirty_later_target_blocks_sync_and_preserves_branch_and_origin(self):
        old = self.commit("base")
        self.git(self.root, "clone", "-q", str(self.remote), str(self.second))
        fork = str(self.root / "personal-fork")
        self.git(self.second, "remote", "set-url", "origin", fork)
        self.save_lock(self.commit("other"))
        self.assertIn("DRIFTED", self.sync("--list"))
        self.sync("--verify", success=False)
        (self.second / "base").write_text("mine")
        self.sync("--profile", "full", success=False)
        self.assertFalse(self.first.exists())
        self.assertEqual(self.git(self.second, "rev-parse", "HEAD"), old)
        self.assertEqual(self.git(self.second, "symbolic-ref", "--short", "HEAD"), "main")
        self.assertEqual((self.second / "base").read_text(), "mine")
        self.assertEqual(self.git(self.second, "remote", "get-url", "origin"), fork)
        (self.second / "base").write_text("base")
        untracked = self.second / "notes"
        untracked.write_text("mine")
        self.sync("--checkout", "second", success=False)
        self.assertEqual(untracked.read_text(), "mine")
        untracked.unlink()
        self.sync("--profile", "full")
        self.sync("--verify")
        self.sync("--checkout", "second")
        self.assertEqual(self.git(self.second, "remote", "get-url", "origin"), fork)

    def test_missing_later_commit_does_not_switch_earlier_target_and_can_retry(self):
        old = self.commit("base")
        self.save_lock(old)
        self.sync("--profile", "full")
        new = self.commit("next")
        self.deps["first"]["commit"] = new
        self.deps["second"]["commit"] = "b" * 40
        self.save_lock()
        self.sync("--profile", "full", success=False)
        for dest in (self.first, self.second):
            self.assertEqual(self.git(dest, "rev-parse", "HEAD"), old)
        self.save_lock(new)
        self.sync("--profile", "full")
        self.sync("--verify")
