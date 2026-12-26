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
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LOCK_PATH = ROOT / "deps.lock.json"


def load_lock() -> dict:
    return json.loads(LOCK_PATH.read_text(encoding="utf-8"))


def git_head(path: Path) -> str | None:
    if not (path / ".git").exists():
        return None
    res = subprocess.run(["git", "-C", str(path), "rev-parse", "HEAD"], capture_output=True, text=True)
    return res.stdout.strip() if res.returncode == 0 else None


def cmd_list(lock: dict) -> int:
    print(f"Organization: {lock['organization']}  (schema v{lock['schema_version']})")
    print("\nProfiles:")
    for name, desc in lock["profiles"].items():
        print(f"  {name:<12} {desc}")
    print("\nDependencies:")
    print(f"  {'NAME':<22} {'VISIBILITY':<10} {'BRANCH':<14} {'LOCKED SHA':<12} {'LOCAL STATUS'}")
    print("  " + "-" * 80)
    for name, dep in lock["dependencies"].items():
        local_path = ROOT / dep["path"]
        head = git_head(local_path)
        if head is None:
            status = "not checked out (uses prebuilt)"
        elif head == dep["commit"]:
            status = f"checked out @ {head[:10]} (OK)"
        else:
            status = f"checked out @ {head[:10]} (DRIFTED != {dep['commit'][:10]})"
        print(f"  {name:<22} {dep['visibility']:<10} {dep['branch']:<14} {dep['commit'][:10]:<12} {status}")
    return 0


def sync_repo(name: str, dep: dict, protocol: str, depth: int) -> None:
    dest = ROOT / dep["path"]
    url = dep["ssh_url"] if protocol == "ssh" else dep["url"]
    commit = dep["commit"]
    dest.parent.mkdir(parents=True, exist_ok=True)
    if not (dest / ".git").exists():
        print(f"==> Cloning {dep['repo']} -> {dep['path']} ({commit[:10]})", flush=True)
        subprocess.run(["git", "init", "-q", str(dest)], check=True)
        subprocess.run(["git", "-C", str(dest), "remote", "add", "origin", url], check=True)
    else:
        subprocess.run(["git", "-C", str(dest), "remote", "set-url", "origin", url], check=True)

    current = git_head(dest)
    if current == commit:
        print(f"  [OK] {name} already at {commit[:10]}")
        return

    print(f"==> Fetching {dep['repo']} @ {commit[:10]} (depth={depth})", flush=True)
    fetch_cmd = ["git", "-C", str(dest), "fetch", "--depth", str(depth), "origin", commit]
    res = subprocess.run(fetch_cmd)
    if res.returncode != 0:
        # Fallback to fetching branch head if server disallows direct SHA fetch
        subprocess.run(["git", "-C", str(dest), "fetch", "--depth", str(depth), "origin", dep["branch"]], check=True)
    subprocess.run(["git", "-C", str(dest), "checkout", "--detach", commit], check=True)
    print(f"  [OK] {name} synced to {commit[:10]}")


def cmd_verify(lock: dict) -> int:
    errors = []
    for name, dep in lock["dependencies"].items():
        for field in ("repo", "url", "ssh_url", "branch", "commit", "path", "license"):
            if not dep.get(field):
                errors.append(f"{name}: missing required field '{field}'")
        if len(dep.get("commit", "")) != 40:
            errors.append(f"{name}: commit '{dep.get('commit')}' is not a full 40-char SHA")
        head = git_head(ROOT / dep["path"])
        if head is not None and head != dep["commit"]:
            errors.append(f"{name}: local checkout {head[:10]} != locked {dep['commit'][:10]}")

    gen = ROOT / "scripts/gen_notices.py"
    if gen.is_file():
        res = subprocess.run([sys.executable, "-B", str(gen), "--check"])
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
    if len(new_sha) != 40 or not all(c in "0123456789abcdef" for c in new_sha.lower()):
        print(f"Expected full 40-char hex commit SHA, got: {new_sha}", file=sys.stderr)
        return 2
    old = lock["dependencies"][name]["commit"]
    lock["dependencies"][name]["commit"] = new_sha.lower()
    LOCK_PATH.write_text(json.dumps(lock, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Bumped {name}: {old[:10]} -> {new_sha[:10]}")
    subprocess.run([sys.executable, "-B", str(ROOT / "scripts/gen_notices.py"), "--write"], check=True)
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

    targets: list[str] = []
    if args.profile:
        if args.profile == "app":
            print("Profile 'app': no dependency source repos required. Use Tools/Build/device.py to fetch verified prebuilt artifacts.")
            return 0
        for name, dep in lock["dependencies"].items():
            if args.profile in dep.get("profiles", []):
                targets.append(name)
    if args.checkout:
        for name in [x.strip() for x in args.checkout.split(",") if x.strip()]:
            if name not in lock["dependencies"]:
                print(f"Unknown dependency '{name}'. Run --list to see available names.", file=sys.stderr)
                return 2
            if name not in targets:
                targets.append(name)

    for name in targets:
        sync_repo(name, lock["dependencies"][name], args.protocol, args.depth)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
