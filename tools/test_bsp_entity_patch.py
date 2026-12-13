#!/usr/bin/env python3
"""Unit tests for bsp_entity_patch.py and a schema check of tools/entity_patches/*.json."""
import importlib.util
import json
import sys
import unittest
from pathlib import Path

_spec = importlib.util.spec_from_file_location("bsp_entity_patch", Path(__file__).with_name("bsp_entity_patch.py"))
bep = importlib.util.module_from_spec(_spec)
sys.modules["bsp_entity_patch"] = bep
_spec.loader.exec_module(bep)

ESC = "\x1b"


def sample():
    return [
        [("classname", "trigger_once"), ("targetname", "set_default_level"),
         ("OnStartTouch", f"final_nuke{ESC}Enable{ESC}{ESC}21{ESC}-1"),
         ("OnStartTouch", f"cmd{ESC}Command{ESC}say Reseting game{ESC}1{ESC}-1"),
         ("OnStartTouch", f"default_blocker{ESC}Enable{ESC}{ESC}0{ESC}-1")],
        [("classname", "logic_relay"), ("targetname", "other")],
    ]


class ApplyEditTests(unittest.TestCase):
    def test_removes_only_matching_outputs(self):
        ents = sample()
        bep.apply_patch(ents, {"edits": [{"match": {"targetname": "set_default_level"},
                                          "remove_outputs": ["final_nuke,Enable", "Reseting game"]}]})
        outs = [v for k, v in ents[0] if k == "OnStartTouch"]
        self.assertEqual(outs, [f"default_blocker{ESC}Enable{ESC}{ESC}0{ESC}-1"])

    def test_replace_and_set(self):
        ents = sample()
        bep.apply_patch(ents, {"edits": [{"match": {"targetname": "set_default_level"},
                                          "replace_in_outputs": [["Reseting game", "hi"]],
                                          "set": {"StartDisabled": "1"}}]})
        self.assertIn(("OnStartTouch", f"cmd{ESC}Command{ESC}say hi{ESC}1{ESC}-1"), ents[0])
        self.assertIn(("StartDisabled", "1"), ents[0])

    def test_wrong_match_count_fails(self):
        with self.assertRaises(bep.PatchError):
            bep.apply_patch(sample(), {"edits": [{"match": {"targetname": "missing"}, "set": {"a": "b"}}]})

    def test_already_patched_fails(self):
        ents = sample()
        patch = {"edits": [{"match": {"targetname": "set_default_level"}, "remove_outputs": ["final_nuke,Enable"]}]}
        bep.apply_patch(ents, patch)
        with self.assertRaises(bep.PatchError):
            bep.apply_patch(ents, patch)


class AddEntityTests(unittest.TestCase):
    def test_add_appends_entity(self):
        ents = sample()
        bep.apply_patch(ents, {"edits": [{"add": {"classname": "trigger_push", "targetname": "rlze_x", "model": "*5"}}]})
        self.assertEqual(ents[-1], [("classname", "trigger_push"), ("targetname", "rlze_x"), ("model", "*5")])

    def test_add_twice_fails(self):
        ents = sample()
        patch = {"edits": [{"add": {"classname": "trigger_push", "targetname": "rlze_x"}}]}
        bep.apply_patch(ents, patch)
        with self.assertRaises(bep.PatchError):
            bep.apply_patch(ents, patch)

    def test_add_needs_targetname(self):
        with self.assertRaises(bep.PatchError):
            bep.apply_patch(sample(), {"edits": [{"add": {"classname": "trigger_push"}}]})


class PatchFileTests(unittest.TestCase):
    def test_patch_files_are_well_formed(self):
        allowed = {"why", "match", "expect", "remove_outputs", "replace_in_outputs", "set", "add"}
        files = sorted(Path(__file__).with_name("entity_patches").glob("*.json"))
        self.assertTrue(files)
        for path in files:
            data = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(data.get("map"), path.stem, path.name)
            self.assertTrue(data.get("edits"), path.name)
            for edit in data["edits"]:
                self.assertTrue(edit.get("match") or edit.get("add"), path.name)
                self.assertFalse(set(edit) - allowed, f"{path.name}: unknown keys {set(edit) - allowed}")


if __name__ == "__main__":
    unittest.main()
