#!/usr/bin/env python3
"""Manual SemVer release manager for GeekerwanLab/GLaDiOS.

Pull requests should NOT bump VERSION. Instead, after merging one or more PRs
into main, maintainers run this script to cut a planned release:

  python3 -B scripts/release.py --show
  python3 -B scripts/release.py --bump patch --dry-run
  python3 -B scripts/release.py --bump minor --tag
  python3 -B scripts/release.py --set 1.0.0 --tag
"""
from __future__ import annotations

import argparse
from datetime import date
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VERSION_FILE = ROOT / "VERSION"
CHANGELOG_FILE = ROOT / "CHANGELOG.md"
SEMVER_RE = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z.-]+))?$")

GROUPS = [
    ("Features", ("feat",)),
    ("Performance", ("perf",)),
    ("Bug Fixes", ("fix",)),
    ("Build, Dependencies & CI", ("build", "ci", "chore", "refactor")),
    ("Documentation & Legal", ("docs", "legal", "test")),
]


def read_version() -> str:
    raw = VERSION_FILE.read_text(encoding="utf-8").strip()
    if not SEMVER_RE.match(raw):
        raise SystemExit(f"Invalid SemVer in VERSION: {raw!r}")
    return raw


def bump_version(current: str, kind: str) -> str:
    m = SEMVER_RE.match(current)
    assert m
    major, minor, patch = int(m.group(1)), int(m.group(2)), int(m.group(3))
    if kind == "major":
        return f"{major + 1}.0.0"
    if kind == "minor":
        return f"{major}.{minor + 1}.0"
    if kind == "patch":
        return f"{major}.{minor}.{patch + 1}"
    raise ValueError(kind)


def latest_tag() -> str | None:
    res = subprocess.run(
        ["git", "-C", str(ROOT), "describe", "--tags", "--abbrev=0", "--match", "v[0-9]*"],
        capture_output=True, text=True,
    )
    return res.stdout.strip() if res.returncode == 0 and res.stdout.strip() else None


def collect_commits(since_tag: str | None) -> list[str]:
    rev = f"{since_tag}..HEAD" if since_tag else "HEAD"
    res = subprocess.run(
        ["git", "-C", str(ROOT), "log", "--no-merges", "--pretty=format:%h %s", rev],
        capture_output=True, text=True, check=True,
    )
    return [line for line in res.stdout.splitlines() if line.strip() and "chore(release):" not in line]


def format_changelog_section(version: str, commits: list[str]) -> str:
    buckets: dict[str, list[str]] = {title: [] for title, _ in GROUPS}
    other: list[str] = []
    for line in commits:
        sha, _, subject = line.partition(" ")
        m = re.match(r"^([a-z]+)(?:\([^)]+\))?!?:\s*(.+)$", subject)
        placed = False
        if m:
            ctype = m.group(1)
            for title, types in GROUPS:
                if ctype in types:
                    buckets[title].append(f"- {subject} (`{sha}`)")
                    placed = True
                    break
        if not placed:
            other.append(f"- {subject} (`{sha}`)")

    lines = [f"## [v{version}] - {date.today().isoformat()}", ""]
    for title, _ in GROUPS:
        if buckets[title]:
            lines.append(f"### {title}")
            lines.extend(buckets[title])
            lines.append("")
    if other:
        lines.append("### Other Changes")
        lines.extend(other)
        lines.append("")
    if len(lines) == 2:
        lines.extend(["- Maintenance release.", ""])
    return "\n".join(lines)


def prepend_changelog(section: str) -> None:
    existing = CHANGELOG_FILE.read_text(encoding="utf-8") if CHANGELOG_FILE.exists() else "# Changelog\n\n"
    if existing.startswith("# "):
        first_nl = existing.find("\n")
        head = existing[: first_nl + 1]
        rest = existing[first_nl + 1 :].lstrip("\n")
        CHANGELOG_FILE.write_text(head + "\n" + section + "\n" + rest, encoding="utf-8")
    else:
        CHANGELOG_FILE.write_text("# Changelog\n\n" + section + "\n" + existing, encoding="utf-8")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    mode = ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("--show", action="store_true", help="Print current VERSION and validate SemVer")
    mode.add_argument("--bump", choices=["patch", "minor", "major"], help="Compute next SemVer release")
    mode.add_argument("--set", metavar="X.Y.Z", help="Set an explicit SemVer version")
    ap.add_argument("--dry-run", action="store_true", help="Preview changelog & version bump without writing")
    ap.add_argument("--tag", action="store_true", help="Commit VERSION/CHANGELOG.md and create annotated git tag vX.Y.Z")
    args = ap.parse_args()

    current = read_version()
    if args.show:
        print(current)
        return 0

    next_ver = bump_version(current, args.bump) if args.bump else args.set.strip()
    if not SEMVER_RE.match(next_ver):
        raise SystemExit(f"Invalid target SemVer: {next_ver!r}")

    since = latest_tag()
    commits = collect_commits(since)
    section = format_changelog_section(next_ver, commits)

    print(f"Current version : {current}")
    print(f"Next version    : {next_ver} (tag v{next_ver})")
    print(f"Commits since   : {since or '(initial)'} ({len(commits)} commits)\n")
    print(section)

    if args.dry_run:
        return 0

    # Ensure sync & notices are valid before cutting a release
    subprocess.run([sys.executable, "-B", str(ROOT / "scripts/sync.py"), "--verify"], check=True)
    VERSION_FILE.write_text(next_ver + "\n", encoding="utf-8")
    prepend_changelog(section)
    print(f"Updated VERSION -> {next_ver} and prepended entry to CHANGELOG.md.")

    if args.tag:
        subprocess.run(["git", "-C", str(ROOT), "add", "VERSION", "CHANGELOG.md"], check=True)
        subprocess.run(["git", "-C", str(ROOT), "commit", "-m", f"chore(release): v{next_ver}"], check=True)
        subprocess.run(["git", "-C", str(ROOT), "tag", "-a", f"v{next_ver}", "-m", f"GLaDiOS v{next_ver}"], check=True)
        print(f"Created commit and annotated tag v{next_ver}. Push with: git push origin main --follow-tags")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
