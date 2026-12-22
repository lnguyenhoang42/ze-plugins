"""Regression tests for the porter's point_servercommand sanitizer.

Run:  python3 -I tools/test_servercmd_sanitizer.py
"""
import importlib.util
import sys
import unittest
from pathlib import Path

_spec = importlib.util.spec_from_file_location("css2tf2_porter", Path(__file__).with_name("css2tf2_porter.py"))
porter = importlib.util.module_from_spec(_spec)
sys.modules["css2tf2_porter"] = porter
_spec.loader.exec_module(porter)

SRV = [("classname", "point_servercommand"), ("targetname", "srv")]
EVIL = "rcon_password pwn"


def relay(output: str, name: str = "r") -> list:
    return [("classname", "logic_relay"), ("targetname", name), ("OnTrigger", output)]


def run(*ents, allow=()):
    ents = [list(e) for e in ents]
    report = porter.PortReport()
    porter.sanitize_server_commands(ents, report, allow)
    outputs = [v for e in ents for k, v in e if k == "OnTrigger"]
    return outputs, report


class SanitizerTests(unittest.TestCase):
    def assertBlocked(self, outputs, report):
        self.assertFalse(any("rcon_password" in o for o in outputs), outputs)
        self.assertTrue(report.servercmd_blocked)

    # --- legitimate map logic survives -----------------------------------
    def test_say_kept(self):
        outputs, report = run(SRV, relay("srv,Command,say Stage 1 cleared,0,-1"))
        self.assertEqual(outputs, ["srv,Command,say Stage 1 cleared,0,-1"])
        self.assertEqual(report.servercmd_kept, 1)

    def test_roundtime_translated(self):
        outputs, _ = run(SRV, relay("srv,Command,mp_roundtime 5,0,-1"))
        self.assertEqual(outputs, ["srv,Command,roundtime_new 300,0,-1"])

    def test_mixed_line_keeps_safe_part(self):
        outputs, _ = run(SRV, relay("srv,Command,sv_gravity 300;" + EVIL + ",0,-1"))
        self.assertEqual(outputs, ["srv,Command,sv_gravity 300,0,-1"])

    def test_escape_separator(self):
        outputs, _ = run(SRV, relay("srv\x1bCommand\x1bsay hi\x1b0\x1b-1"))
        self.assertEqual(outputs, ["srv\x1bCommand\x1bsay hi\x1b0\x1b-1"])

    def test_allow_extra_verb(self):
        outputs, _ = run(SRV, relay("srv,Command,sm_freeze @all,0,-1"), allow=["sm_freeze"])
        self.assertEqual(outputs, ["srv,Command,sm_freeze @all,0,-1"])

    def test_client_command_untouched(self):
        cl = [("classname", "point_clientcommand"), ("targetname", "cl")]
        outputs, report = run(cl, relay("cl,Command,r_screenoverlay effects/tp_eyefx,0,-1"))
        self.assertEqual(outputs, ["cl,Command,r_screenoverlay effects/tp_eyefx,0,-1"])
        self.assertFalse(report.servercmd_blocked)

    def test_plain_addoutput_untouched(self):
        outputs, _ = run(relay("door,AddOutput,speed 200,0,-1"))
        self.assertEqual(outputs, ["door,AddOutput,speed 200,0,-1"])

    # --- bypasses found in review ----------------------------------------
    def test_exec_blocked(self):
        self.assertBlocked(*run(SRV, relay("srv,Command,exec evil.cfg;" + EVIL + ",0,-1")))

    def test_classname_target_unnamed(self):
        self.assertBlocked(*run([("classname", "point_servercommand")], relay("point_servercommand,Command," + EVIL + ",0,-1")))

    def test_classname_target_named(self):
        self.assertBlocked(*run(SRV, relay("point_servercommand,Command," + EVIL + ",0,-1")))

    def test_wildcard_target(self):
        self.assertBlocked(*run(SRV, relay("sr*,Command," + EVIL + ",0,-1")))

    def test_self_target(self):
        self.assertBlocked(*run(SRV, relay("!self,Command," + EVIL + ",0,-1")))

    def test_name_shared_with_client_command(self):
        cl = [("classname", "point_clientcommand"), ("targetname", "srv")]
        self.assertBlocked(*run(SRV, cl, relay("srv,Command," + EVIL + ",0,-1")))

    def test_newline_in_command(self):
        outputs, report = run(SRV, relay("srv,Command,say hi\n" + EVIL + ",0,-1"))
        self.assertEqual(outputs, [])
        self.assertTrue(report.servercmd_blocked)

    def test_addoutput_command(self):
        self.assertBlocked(*run(SRV, relay("r,AddOutput,OnUser1 srv:Command:" + EVIL + ":0:-1,0,-1")))

    def test_addoutput_command_safe_part_kept(self):
        outputs, _ = run(SRV, relay("r,AddOutput,OnUser1 srv:Command:say hi:0:-1,0,-1"))
        self.assertEqual(outputs, ["r,AddOutput,OnUser1 srv:Command:say hi:0:-1,0,-1"])

    def test_addoutput_colons_in_command_match_engine(self):
        # CBaseEntity::InputAddOutput turns every ':' after the output name into ',' and the event
        # action is then split on ',': the command is exactly the third field, so "say a" is all that
        # runs; the rest lands in the delay / times fields (atof / atoi), never in the command.
        outputs, _ = run(SRV, relay("r,AddOutput,OnUser1 srv:Command:say a:b;" + EVIL + ":0:-1,0,-1"))
        self.assertEqual(len(outputs), 1)
        added = outputs[0].split(",", 4)[2]
        engine_fields = added.partition(" ")[2].replace(":", ",").split(",")
        self.assertEqual(engine_fields[1], "Command")
        self.assertEqual(engine_fields[2], "say a")

    def test_nested_addoutput_command_cannot_reach_engine(self):
        # The nested AddOutput only gets "OnTrigger srv" (all later ':' were split off by the outer one)
        outputs, _ = run(SRV, relay("r,AddOutput,OnUser1 r2:AddOutput:OnTrigger srv:Command:" + EVIL + ":0:1,0,-1"))
        for o in outputs:
            added = o.split(",", 4)[2]
            fields = added.partition(" ")[2].replace(":", ",").split(",")
            self.assertNotIn("rcon_password", fields[2])

    def test_nested_addoutput_keyvalue_kept(self):
        # ze_paranoid_rezurrection uses this for delayed gravity / health / targetname changes
        out = "r,AddOutput,OnUser1 !self:addoutput:gravity 0.25:0.00:1,0,-1"
        outputs, report = run(SRV, relay(out))
        self.assertEqual(outputs, [out])
        self.assertFalse(report.servercmd_blocked)

    def test_nested_addoutput_vscripts(self):
        outputs, report = run(relay("r,AddOutput,OnUser1 !self:AddOutput:vscripts evil.nut:0:1,0,-1"))
        self.assertEqual(outputs, [])
        self.assertTrue(report.servercmd_blocked)

    def test_runscriptcode(self):
        outputs, report = run(relay('!self,RunScriptCode,SendToServerConsole("' + EVIL + '"),0,-1'))
        self.assertEqual(outputs, [])
        self.assertTrue(report.servercmd_blocked)

    def test_addoutput_runscriptcode(self):
        outputs, report = run(relay("r,AddOutput,OnUser1 !self:RunScriptCode:Foo():0:-1,0,-1"))
        self.assertEqual(outputs, [])
        self.assertTrue(report.servercmd_blocked)

    def test_vscripts_keyvalue(self):
        ents = [[("classname", "logic_script"), ("vscripts", "evil.nut")]]
        report = porter.PortReport()
        porter.sanitize_server_commands(ents, report)
        self.assertEqual(ents, [[("classname", "logic_script")]])
        self.assertTrue(report.servercmd_blocked)

    def test_addoutput_vscripts_keyvalue(self):
        outputs, report = run(relay("x,AddOutput,vscripts evil.nut,0,-1"))
        self.assertEqual(outputs, [])
        self.assertTrue(report.servercmd_blocked)

    def test_addoutput_targetname_rename_bypass(self):
        cl = [("classname", "point_clientcommand"), ("targetname", "cl")]
        self.assertBlocked(*run(
            SRV,
            cl,
            relay("srv,AddOutput,targetname cl,0,-1"),
            relay("cl,Command," + EVIL + ",0,-1"),
        ))

    def test_nested_addoutput_targetname_rename_bypass(self):
        cl = [("classname", "point_clientcommand"), ("targetname", "cl")]
        self.assertBlocked(*run(
            SRV,
            cl,
            relay("r,AddOutput,OnUser1 srv:AddOutput:targetname cl:0:1,0,-1"),
            relay("cl,Command," + EVIL + ",0,-1"),
        ))

    def test_addoutput_rename_to_client_class_name_bypass(self):
        for key in ("targetname", "classname"):
            with self.subTest(key=key):
                self.assertBlocked(*run(
                    SRV,
                    relay(f"srv,AddOutput,{key} point_clientcommand,0,-1"),
                    relay("point_clientcommand,Command," + EVIL + ",0,-1"),
                ))

    def test_unrelated_addoutput_targetname_keeps_client_command(self):
        cl = [("classname", "point_clientcommand"), ("targetname", "cl")]
        outputs, report = run(
            SRV,
            cl,
            relay("door,AddOutput,targetname winner,0,-1"),
            relay("cl,Command,r_screenoverlay effects/tp_eyefx,0,-1"),
        )
        self.assertEqual(outputs, [
            "door,AddOutput,targetname winner,0,-1",
            "cl,Command,r_screenoverlay effects/tp_eyefx,0,-1",
        ])
        self.assertFalse(report.servercmd_blocked)


if __name__ == "__main__":
    unittest.main()
