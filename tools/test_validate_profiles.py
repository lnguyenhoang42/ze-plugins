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



class NewProfileKeyTests(unittest.TestCase):
    def check(self, body):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "ze_test_tf2.cfg"
            f.write_text('// hand-written\n"MapProfile"\n{\n' + body + '\n}\n', encoding="utf-8")
            return vp.check(f, {}, None)

    def test_defaults_need_no_keys(self):
        self.assertEqual(self.check(""), ([], []))

    def test_extra_button_classes(self):
        self.assertEqual(self.check('"extra_button_classes" "momentary_rot_button, func_door"'), ([], []))
        errs, _ = self.check('"extra_button_classes" "momentary rot button"')
        self.assertTrue(any("not a valid entity classname" in e for e in errs))
        errs, warns = self.check('"extra_button_classes" "func_button"')
        self.assertEqual(errs, [])
        self.assertTrue(any("always scanned" in w for w in warns))

    def test_hurt_scale(self):
        for good in ("1.0", "3", "0.5", ".25"):
            self.assertEqual(self.check(f'"hurt_scale" "{good}"')[0], [], good)
        for bad in ("0", "0.0", "-2", "abc", ""):
            errs, _ = self.check(f'"hurt_scale" "{bad}"')
            self.assertTrue(any("number above 0" in e for e in errs), bad)

    def test_player_scale_not_per_map(self):
        errs, _ = self.check('"convars" { "sm_rlze_player_scale" "0.70" }')
        self.assertTrue(any("same on every map" in e for e in errs))

    def test_homing_targets(self):
        self.assertEqual(self.check('"homing_targets" "babyboss_hp, babyboss_hp2"'), ([], []))
        errs, _ = self.check('"homing_targets" { "a" "b" }')
        self.assertTrue(any("comma-separated" in e for e in errs))

    def test_duplicate_item_key(self):
        item = '"items" { "gun1" { "type" "gun" "pickup_relay" "r" "templated" "0" %s } }'
        self.assertEqual(self.check(item % ''), ([], []))
        errs, _ = self.check(item % '"type" "ability"')
        self.assertTrue(any("duplicate key 'type'" in e for e in errs), errs)

    def test_item_team(self):
        item = '"items" { "gun1" { "type" "gun" "pickup_relay" "r" "templated" "0" "team" "%s" } }'
        self.assertEqual(self.check(item % 'zombie'), ([], []))
        self.assertEqual(self.check(item % 'human'), ([], []))
        errs, _ = self.check(item % 'zombies')
        self.assertTrue(any("team must be" in e for e in errs), errs)


if __name__ == "__main__":
    unittest.main()


class ItemFieldTypeTests(unittest.TestCase):
    """A nested block where an item expects a plain value is reported, not a crash."""

    def check(self, body):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "ze_test_tf2.cfg"
            f.write_text('// hand-written\n"MapProfile"\n{\n' + body + '\n}\n', encoding="utf-8")
            return vp.check(f, {}, None)

    def test_block_instead_of_value(self):
        for key in ("buttons", "cooldown", "pickup_relay", "type"):
            fields = {"type": '"ability"', "pickup_relay": '"r"', "templated": '"0"', "buttons": '"b"'}
            fields[key] = '{ "a" "b" }'
            item = " ".join(f'"{k}" {v}' for k, v in fields.items())
            errs, _ = self.check('"ignore_buttons" "b"\n"items" { "knife" { ' + item + ' } }')
            self.assertTrue(any(f"'{key}' must be a value" in e for e in errs), (key, errs))
