"""The porter's admin-button guess must not ignore real progression buttons.

Run:  python3 -I tools/test_porter_admin_buttons.py
"""
import importlib.util
import sys
import unittest
from pathlib import Path

_spec = importlib.util.spec_from_file_location("css2tf2_porter", Path(__file__).with_name("css2tf2_porter.py"))
porter = importlib.util.module_from_spec(_spec)
sys.modules["css2tf2_porter"] = porter
_spec.loader.exec_module(porter)


def button(name: str) -> list:
    return [("classname", "func_button"), ("targetname", name), ("spawnflags", "1024")]


def ignored(*names: str) -> list:
    _, report = porter.rewrite_entities([button(n) for n in names])
    return report.admin_buttons


class AdminButtonGuessTests(unittest.TestCase):
    def test_progression_buttons_stay_pressable(self):
        # Real buttons from ze_italy_town, ze_office_nightmare and ze_facility
        self.assertEqual(ignored("button_nuke", "nukebutton", "stage1_1_elevator01_button01",
                                 "stage1_2_drill_button", "level_select", "extreme_door"), [])

    def test_admin_room_buttons_ignored(self):
        self.assertEqual(ignored("adminbutton", "zm_mode_btn", "killall_button"),
                         ["adminbutton", "zm_mode_btn", "killall_button"])


if __name__ == "__main__":
    unittest.main()
