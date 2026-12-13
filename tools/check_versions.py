#!/usr/bin/env python3
"""check_versions.py - fail when the Redline ZE version string drifts between files (CI).

RLZE_VERSION in include/redline_ze.inc is the one source of truth:
  * every rlze_*.sp plugin must use `version = RLZE_VERSION` in its myinfo (no hardcoded literal),
  * the README version badge must name the same version,
  * CHANGELOG.md must have a `## v<version>` section.

Usage: python3 tools/check_versions.py [--repo PATH]
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path


def check(repo: Path) -> list[str]:
    errors: list[str] = []
    scripting = repo / "addons" / "sourcemod" / "scripting"
    inc = (scripting / "include" / "redline_ze.inc").read_text(encoding="utf-8")
    m = re.search(r'^\s*#define\s+RLZE_VERSION\s+"([^"]+)"', inc, re.M)
    if not m:
        return ["redline_ze.inc: no #define RLZE_VERSION \"x.y.z\""]
    version = m.group(1)

    plugins = sorted(scripting.glob("rlze_*.sp"))
    if not plugins:
        errors.append(f"no rlze_*.sp plugins under {scripting}")
    for sp in plugins:
        src = sp.read_text(encoding="utf-8")
        mi = re.search(r"\bmyinfo\b.*?\{(.*?)\};", src, re.S)
        if not mi:
            errors.append(f"{sp.name}: no myinfo block")
            continue
        mv = re.search(r"\bversion\s*=\s*([^,\n]+)", mi.group(1))
        if not mv:
            errors.append(f"{sp.name}: myinfo has no version")
        elif mv.group(1).strip() != "RLZE_VERSION":
            errors.append(f"{sp.name}: myinfo version is {mv.group(1).strip()}, use RLZE_VERSION ({version})")

    readme = (repo / "README.md").read_text(encoding="utf-8")
    badge = re.search(r"badge/Release-v([0-9][^-)]*)-", readme)
    if not badge:
        errors.append("README.md: no Release-vX.Y.Z version badge")
    elif badge.group(1) != version:
        errors.append(f"README.md: version badge says v{badge.group(1)}, RLZE_VERSION is {version}")

    changelog = (repo / "CHANGELOG.md").read_text(encoding="utf-8")
    if not re.search(rf"^## v{re.escape(version)}\s*$", changelog, re.M):
        errors.append(f"CHANGELOG.md: no '## v{version}' section")
    return errors


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--repo", type=Path, default=Path(__file__).resolve().parent.parent)
    args = ap.parse_args()
    errors = check(args.repo)
    for e in errors:
        print(f"ERROR: {e}")
    if not errors:
        print("Versions consistent.")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
