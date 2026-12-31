#!/usr/bin/env python3
"""Resolve a release version from a Git tag and stamp mobile/pubspec.yaml.

On a v* tag the tag is the source of truth. Otherwise the version already in
mobile/pubspec.yaml is kept. The Android build number is the commit count so
versionCode is deterministic and monotonic across tags.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PUBSPEC = ROOT / "mobile" / "pubspec.yaml"
VERSION_RE = re.compile(r"^version:\s*([^\s+]+)(?:\+([^\s]+))?\s*$", re.MULTILINE)
TAG_VERSION_RE = re.compile(r"^\d+\.\d+\.\d+$")


def git(*args: str) -> str:
    result = subprocess.run(
        ["git", *args],
        cwd=ROOT,
        check=True,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    )
    return result.stdout.strip()


def current_pubspec_version() -> str:
    match = VERSION_RE.search(PUBSPEC.read_text())
    if not match:
        raise SystemExit(f"No version line found in {PUBSPEC}")
    return match.group(1)


def resolve_version(tag: str | None) -> str:
    candidate = (tag or "").strip()
    if candidate.startswith("v"):
        version = candidate[1:]
        if not TAG_VERSION_RE.fullmatch(version):
            raise SystemExit(
                f"Release tag {candidate!r} must look like v1.2.3"
            )
        return version
    try:
        exact = git("describe", "--tags", "--exact-match")
    except subprocess.CalledProcessError:
        exact = ""
    if exact.startswith("v"):
        version = exact[1:]
        if TAG_VERSION_RE.fullmatch(version):
            return version
    return current_pubspec_version()


def commit_count() -> int:
    try:
        return max(1, int(git("rev-list", "--count", "HEAD")))
    except (subprocess.CalledProcessError, ValueError):
        return 1


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--tag",
        default=os.environ.get("GITHUB_REF_NAME", ""),
        help="Release tag such as v1.2.3; non-tag refs fall back to pubspec.",
    )
    args = parser.parse_args()

    version = resolve_version(args.tag)
    build_number = commit_count()
    text = PUBSPEC.read_text()
    updated = VERSION_RE.sub(f"version: {version}+{build_number}", text, count=1)
    if updated == text and not VERSION_RE.search(text):
        raise SystemExit(f"Could not update version in {PUBSPEC}")
    if updated != text:
        PUBSPEC.write_text(updated)

    print(f"Vamp version {version}+{build_number} (from {args.tag or 'pubspec'})")

    github_output = os.environ.get("GITHUB_OUTPUT")
    if github_output:
        with open(github_output, "a", encoding="utf-8") as handle:
            handle.write(f"version={version}\n")
            handle.write(f"build_number={build_number}\n")

    return 0


if __name__ == "__main__":
    sys.exit(main())
