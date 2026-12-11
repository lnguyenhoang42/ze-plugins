#!/usr/bin/env python3
"""Unit tests for validate_profiles.py (cvar range checks and the KeyValues parser)."""
import importlib.util
import sys
import unittest
from pathlib import Path

_spec = importlib.util.spec_from_file_location("validate_profiles", Path(__file__).with_name("validate_profiles.py"))
vp = importlib.util.module_from_spec(_spec)
sys.modules["validate_profiles"] = vp
_spec.loader.exec_module(vp)


class CvarRangeTests(unittest.TestCase):
    def test_min_and_max(self):
        self.assertIsNone(vp.cvar_range_problem("20", 3.0, 30.0))
        self.assertIn("3..30", vp.cvar_range_problem("35", 3.0, 30.0))
        self.assertIn("3..30", vp.cvar_range_problem("1", 3.0, 30.0))

    def test_min_only(self):
        self.assertIsNone(vp.cvar_range_problem("5000", 0.0, None))
        problem = vp.cvar_range_problem("-1", 0.0, None)
        self.assertIsNotNone(problem)
        self.assertIn(">= 0", problem)

    def test_max_only(self):
        self.assertIsNone(vp.cvar_range_problem("-50", None, 10.0))
        problem = vp.cvar_range_problem("11", None, 10.0)
        self.assertIsNotNone(problem)
        self.assertIn("<= 10", problem)

    def test_no_bounds_accepts_text(self):
        self.assertIsNone(vp.cvar_range_problem("ze_ladder", None, None))

    def test_bounded_needs_number(self):
        self.assertIn("needs a number", vp.cvar_range_problem("abc", 0.0, 1.0))

    def test_bounds_parsed_from_createconvar(self):
        src = (
            'CreateConVar("a_both", "1", "d", _, true, 0.0, true, 1.0);\n'
            'CreateConVar("a_min", "1", "d", _, true, 0.5);\n'
            'CreateConVar("a_max", "1", "d", _, false, 0.0, true, 9.0);\n'
            'CreateConVar("a_none", "x", "d");\n'
        )
        got = {m.group(1): m for m in vp.CVAR_RE.finditer(src)}
        self.assertEqual(set(got), {"a_both", "a_min", "a_max", "a_none"})
        self.assertEqual(got["a_min"].group(2), "true")
        self.assertIsNone(got["a_min"].group(4))
        self.assertEqual(got["a_max"].group(2), "false")
        self.assertEqual(got["a_max"].group(5), "9.0")


class ParserTests(unittest.TestCase):
    def test_parse_nested_and_comments(self):
        name, body = vp.parse_kv('// c\n"MapProfile"\n{\n "a" "1"\n "items" { "x" { "type" "gun" } }\n}\n')
        self.assertEqual(name, "MapProfile")
        self.assertEqual(body[0][:2], ("a", "1"))
        self.assertEqual(body[1][0], "items")

    def test_parse_error(self):
        with self.assertRaises(ValueError):
            vp.parse_kv('"MapProfile" { "a" ')


if __name__ == "__main__":
    unittest.main()
