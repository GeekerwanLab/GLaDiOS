#!/usr/bin/env python3
"""Optional dependency orchestrator for GeekerwanLab/GLaDiOS.

Reads deps.lock.json and lets contributors either:
  - work lightly with prebuilt artifacts (--profile app), or
  - optionally clone specific GeekerwanLab dependency forks into vendor/
    at their exact locked commit SHAs (--profile graphics|windows-rt|mac-rt|full or --checkout).
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import unicodedata
from collections.abc import Iterator
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LOCK_PATH = ROOT / "deps.lock.json"
GENERATOR = ROOT / "scripts/gen_notices.py"
SHA = re.compile(r"[0-9a-fA-F]{40}")
DARWIN_PC_CASE_SENSITIVE = 11  # sys/unistd.h, omitted from Python's os.pathconf_names


def load_lock() -> dict:
    lock = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
    if not isinstance(lock, dict) or not isinstance(lock.get("dependencies"), dict):
        raise ValueError("deps.lock.json: expected a dependencies object")
    return lock


def dependency_error(dep: dict) -> str | None:
    if not isinstance(dep, dict):
        return "expected a dependency object"
    for field in ("repo", "url", "ssh_url", "branch", "commit", "path", "license", "mode"):
        if not isinstance(dep.get(field), str) or not dep[field].strip():
            return f"missing or invalid required field '{field}'"
    if not SHA.fullmatch(dep["commit"]):
        return "expected a full 40-char hex commit SHA"
    if not isinstance(dep.get("profiles", []), list):
        return "expected a list of profiles"
    return None


def checkout_key(path: Path) -> tuple[int, int, str]:
    # Compare existing directories by identity, even through symlinks. For a
    # fresh clone, compare the remaining names on the destination filesystem.
    dest = Path(os.path.realpath(path))
    parent = dest
    while parent != parent.parent and not parent.exists():
        parent = parent.parent
    info = parent.stat()
    suffix = os.path.normcase(str(dest.relative_to(parent)))
    if sys.platform == "darwin" and parent != dest:
        suffix = unicodedata.normalize("NFC", suffix)
        try:
            sensitive = os.pathconf(parent, DARWIN_PC_CASE_SENSITIVE)
        except (OSError, ValueError):  # Some network filesystems do not advertise this.
            sensitive = -1
        if sensitive == 0:
            suffix = suffix.casefold()
    return info.st_dev, info.st_ino, suffix


def checked_dependencies(lock: dict) -> Iterator[tuple[str, dict, str | None]]:
    owners = {}
    for name, dep in lock["dependencies"].items():
        error = dependency_error(dep)
        if not error:
            key = checkout_key(ROOT / dep["path"])
            if key in owners:
                error = f"duplicate checkout path {dep['path']} (also used by {owners[key]})"
            else:
                owners[key] = name
        yield name, dep, error


def git(path: Path, *args: str, check: bool = True, capture: bool = False) -> subprocess.CompletedProcess:
    # Never let a broken .git directory fall back to the enclosing GLaDiOS repository.
    return subprocess.run(["git", "-C", str(path), "--git-dir=.git", *args],
                          check=check, capture_output=capture, text=True)


def git_commit(path: Path, ref: str = "HEAD") -> str | None:
    if not (path / ".git").exists():
        return None
    res = git(path, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}", check=False, capture=True)
    return res.stdout.strip() if res.returncode == 0 else None


def worktree_error(path: Path) -> str | None:
    # A pinned HEAD and even a populated index can coexist with a completely
    # absent worktree. Compare top-level names only, without refreshing the
    # index, enumerating large subtrees or counting unrelated local files.
    roots = git(path, "ls-tree", "-z", "--name-only", "HEAD", capture=True).stdout
    if not roots:
        return None
    index = path / ".git/index"
    if (path / ".git").is_file():  # linked worktree
        index = path / git(path, "rev-parse", "--git-path", "index", capture=True).stdout.rstrip("\n")
    if not index.is_file():
        reason = "missing Git index, as with git clone --no-checkout"
    elif any(os.path.lexists(path / name) for name in roots.split("\0") if name):
        return None
    else:
        reason = "no working files from HEAD"
    return f"INCOMPLETE checkout at {path} ({reason}). Inspect local changes before restoring files."


def checkout_status(dep: dict) -> tuple[bool, str]:
    path = ROOT / dep["path"]
    if not path.exists():
        return True, "not checked out (uses prebuilt)"
    head = git_commit(path)
    if head is None:
        return False, f"INCOMPLETE checkout at {dep['path']} (no valid Git HEAD)"
    if head != dep["commit"].lower():
        return False, f"checked out @ {head[:10]} (DRIFTED != {dep['commit'][:10]})"
    if error := worktree_error(path):
        return False, error
    return True, f"checked out @ {head[:10]} (OK)"


def cmd_list(lock: dict) -> int:
    print(f"Organization: {lock['organization']}  (schema v{lock['schema_version']})")
    print("\nProfiles:")
    for name, desc in lock["profiles"].items():
        print(f"  {name:<12} {desc}")
    print("\nDependencies:")
    print(f"  {'NAME':<22} {'VISIBILITY':<10} {'BRANCH':<14} {'LOCKED SHA':<12} {'LOCAL STATUS'}")
    print("  " + "-" * 80)
    for name, dep, error in checked_dependencies(lock):
        if error:
            print(f"  {name:<22} INVALID: {error}")
            continue
        _, status = checkout_status(dep)
        print(f"  {name:<22} {dep.get('visibility', '-'):<10} {dep['branch']:<14} {dep['commit'][:10]:<12} {status}")
    if not GENERATOR.is_file():
        print("Warning: missing scripts/gen_notices.py", file=sys.stderr)
    return 0


def require_clean(name: str, dest: Path) -> None:
    # A clean git init with no HEAD can be resumed after an interrupted fetch.
    if git(dest, "status", "--porcelain", "--untracked-files=normal", capture=True).stdout:
        raise ValueError(f"{name}: commit or stash local changes in {dest.relative_to(ROOT)} before syncing")


def needs_sync(name: str, dep: dict) -> bool:
    dest = ROOT / dep["path"]
    if not (dest / ".git").exists():
        if dest.exists() and (not dest.is_dir() or any(dest.iterdir())):
            raise ValueError(f"{name}: refusing to initialize non-empty path {dep['path']}")
        return True
    if git_commit(dest) == dep["commit"].lower():
        if error := worktree_error(dest):
            raise ValueError(f"{name}: {error}")
        print(f"  [OK] {name} already at {dep['commit'][:10]}")
        return False
    require_clean(name, dest)
    return True


def fetch_repo(name: str, dep: dict, protocol: str, depth: int) -> None:
    dest = ROOT / dep["path"]
    url = dep["ssh_url"] if protocol == "ssh" else dep["url"]
    commit = dep["commit"].lower()
    if not (dest / ".git").exists():
        print(f"==> Cloning {dep['repo']} -> {dep['path']} ({commit[:10]})", flush=True)
        dest.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["git", "init", "-q", str(dest)], check=True)
        git(dest, "remote", "add", "origin", url)

    # Fetch from the lock without changing a contributor's origin (which may be a fork).
    print(f"==> Fetching {dep['repo']} @ {commit[:10]} (depth={depth})", flush=True)
    fetch = ("fetch", "--depth", str(depth), "--", url)
    if git(dest, *fetch, commit, check=False).returncode:
        # Some servers disallow direct SHA fetches. The branch must still contain the pin.
        git(dest, *fetch, dep["branch"])
    if git_commit(dest, commit) != commit:
        raise ValueError(f"{name}: locked commit {commit} unavailable at depth {depth}")


def cmd_verify(lock: dict) -> int:
    errors = []
    for name, dep, error in checked_dependencies(lock):
        if error:
            errors.append(f"{name}: {error}")
            continue
        ok, status = checkout_status(dep)
        if not ok:
            errors.append(f"{name}: {status}")

    if not GENERATOR.is_file():
        errors.append("missing scripts/gen_notices.py; cannot verify THIRD-PARTY-NOTICES.md")
    elif not errors:
        res = subprocess.run([sys.executable, "-B", str(GENERATOR), "--check"])
        if res.returncode != 0:
            errors.append("THIRD-PARTY-NOTICES.md is out of sync with deps.lock.json (run scripts/gen_notices.py --write)")

    if errors:
        print("Verification FAILED:", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        return 1
    print(f"Verified deps.lock.json ({len(lock['dependencies'])} dependencies) and notices cleanly.")
    return 0


def cmd_bump(lock: dict, name: str, new_sha: str) -> int:
    if name not in lock["dependencies"]:
        print(f"Unknown dependency: {name}", file=sys.stderr)
        return 2
    if not SHA.fullmatch(new_sha):
        print(f"Expected full 40-char hex commit SHA, got: {new_sha}", file=sys.stderr)
        return 2
    if not GENERATOR.is_file():
        raise ValueError("missing scripts/gen_notices.py; cannot regenerate THIRD-PARTY-NOTICES.md")
    old = lock["dependencies"][name]["commit"]
    lock["dependencies"][name]["commit"] = new_sha.lower()
    LOCK_PATH.write_text(json.dumps(lock, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Bumped {name}: {old[:10]} -> {new_sha[:10]}")
    subprocess.run([sys.executable, "-B", str(GENERATOR), "--write"], check=True)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list", action="store_true", help="List dependencies, profiles, and local checkout state")
    parser.add_argument("--profile", choices=["app", "graphics", "windows-rt", "mac-rt", "full"],
                        help="Sync dependencies belonging to a profile")
    parser.add_argument("--checkout", help="Comma-separated list of specific dependency names to checkout into vendor/")
    parser.add_argument("--protocol", choices=["ssh", "https"], default="https",
                        help="Git remote protocol (default: https; use ssh for SSH keys)")
    parser.add_argument("--depth", type=int, default=1, help="Shallow clone depth (default: 1)")
    parser.add_argument("--verify", action="store_true", help="Verify deps.lock.json, checkouts, and THIRD-PARTY-NOTICES.md")
    parser.add_argument("--bump", nargs=2, metavar=("DEP", "SHA"), help="Update a dependency commit SHA and regenerate notices")
    args = parser.parse_args()

    lock = load_lock()

    if args.bump:
        return cmd_bump(lock, args.bump[0], args.bump[1])
    if args.verify:
        return cmd_verify(lock)
    if args.list or (not args.profile and not args.checkout):
        return cmd_list(lock)
    if args.profile == "app":
        print("Profile 'app': no dependency source repos required. Use Tools/Build/device.py to fetch verified prebuilt artifacts.")
        return 0
    if args.depth < 1:
        parser.error("--depth must be positive")

    dependencies = lock["dependencies"]
    targets: list[str] = []
    for name, dep, error in checked_dependencies(lock):
        if error:
            raise ValueError(f"deps.lock.json: {name}: {error}")
        if args.profile and args.profile in dep.get("profiles", []):
            targets.append(name)
    if args.checkout:
        for name in [x.strip() for x in args.checkout.split(",") if x.strip()]:
            if name not in dependencies:
                print(f"Unknown dependency '{name}'. Run --list to see available names.", file=sys.stderr)
                return 2
            if name not in targets:
                targets.append(name)

    # Check all worktrees and fetch all pins before switching the first checkout.
    pending = {name: dependencies[name] for name in targets if needs_sync(name, dependencies[name])}
    for name, dep in pending.items():
        fetch_repo(name, dep, args.protocol, args.depth)
    for name, dep in pending.items():
        dest = ROOT / dep["path"]
        require_clean(name, dest)  # A fetch can take long enough for local edits to appear.
        commit = dep["commit"].lower()
        git(dest, "checkout", "--detach", "--no-overwrite-ignore", commit)
        print(f"  [OK] {name} synced to {commit[:10]}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
        sys.exit(f"sync.py: {exc}")
