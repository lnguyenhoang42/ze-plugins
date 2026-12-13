"""Unit tests for check_versions.py (the CI version-consistency check)."""

import tempfile
import unittest
from pathlib import Path

import check_versions

INC = '#define RLZE_VERSION        "2.0.0"\n'
SP_OK = 'public Plugin myinfo =\n{\n    name        = "X",\n    version     = RLZE_VERSION,\n    url         = ""\n};\n'
SP_LITERAL = SP_OK.replace("RLZE_VERSION,", '"2.0.0",')
README = "[![Version](https://img.shields.io/badge/Release-v2.0.0-brightgreen)](x)\n"
CHANGELOG = "# Changelog\n\n## Unreleased\n\n## v2.0.0\n"


def make_repo(root: Path, sp=SP_OK, readme=README, changelog=CHANGELOG) -> Path:
    inc_dir = root / "addons" / "sourcemod" / "scripting" / "include"
    inc_dir.mkdir(parents=True)
    (inc_dir / "redline_ze.inc").write_text(INC)
    (inc_dir.parent / "rlze_a.sp").write_text(SP_OK)
    (inc_dir.parent / "rlze_b.sp").write_text(sp)
    (root / "README.md").write_text(readme)
    (root / "CHANGELOG.md").write_text(changelog)
    return root


class CheckVersionsTest(unittest.TestCase):
    def run_check(self, **kw):
        with tempfile.TemporaryDirectory() as tmp:
            return check_versions.check(make_repo(Path(tmp), **kw))

    def test_consistent(self):
        self.assertEqual(self.run_check(), [])

    def test_hardcoded_plugin_version(self):
        errors = self.run_check(sp=SP_LITERAL)
        self.assertEqual(len(errors), 1)
        self.assertIn("rlze_b.sp", errors[0])

    def test_badge_mismatch(self):
        errors = self.run_check(readme=README.replace("v2.0.0", "v1.9.9"))
        self.assertTrue(any("badge" in e for e in errors))

    def test_missing_changelog_section(self):
        errors = self.run_check(changelog="# Changelog\n\n## Unreleased\n")
        self.assertTrue(any("CHANGELOG" in e for e in errors))

    def test_real_repo(self):
        self.assertEqual(check_versions.check(Path(__file__).resolve().parent.parent), [])


if __name__ == "__main__":
    unittest.main()
