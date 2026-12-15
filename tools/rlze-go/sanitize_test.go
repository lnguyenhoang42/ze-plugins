package main

// sanitize_test.go - port of tools/test_servercmd_sanitizer.py.
//
// Same cases, same expectations: the Go gate has to be as strong as the Python
// one that used to run in build.yml, or moving the build to Go would quietly
// drop the regression coverage for the point_servercommand filter.

import (
	"strings"
	"testing"
)

const srvEvil = "rcon_password pwn"

func srvRelay(output, name string) kvList {
	return kvList{
		{"classname", "logic_relay"},
		{"targetname", name},
		{"OnTrigger", output},
	}
}

func clientRelay(output, name string) kvList {
	return kvList{
		{"classname", "point_clientcommand"},
		{"targetname", name},
		{"OnTrigger", output},
	}
}

var srvEntity = kvList{{"classname", "point_servercommand"}, {"targetname", "srv"}}

// runSanitizer mirrors the Python helper: it returns every surviving
// OnTrigger value plus the report.
func runSanitizer(ents []kvList, allow []string) ([]string, *portReport) {
	copied := make([]kvList, len(ents))
	for i, e := range ents {
		cp := make(kvList, len(e))
		copy(cp, e)
		copied[i] = cp
	}
	report := &portReport{}
	sanitizeServerCommands(copied, report, allow)
	var outputs []string
	for _, e := range copied {
		if v := getKV(e, "OnTrigger"); v != "" {
			outputs = append(outputs, v)
		}
	}
	return outputs, report
}

func assertOutputs(t *testing.T, got []string, want ...string) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("outputs = %#v, want %#v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("outputs[%d] = %q, want %q (all: %#v)", i, got[i], want[i], got)
		}
	}
}

func assertBlocked(t *testing.T, outputs []string, report *portReport) {
	t.Helper()
	for _, o := range outputs {
		if strings.Contains(o, "rcon_password") {
			t.Fatalf("blocked statement survived: %q", o)
		}
	}
	if len(report.servercmdBlocked) == 0 {
		t.Fatal("expected the sanitizer to report a blocked statement")
	}
}

// --- legitimate map logic survives ---------------------------------------

func TestSanitizerSayKept(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvEntity, srvRelay("srv,Command,say Stage 1 cleared,0,-1", "r")}, nil)
	assertOutputs(t, outputs, "srv,Command,say Stage 1 cleared,0,-1")
	if report.servercmdKept != 1 {
		t.Fatalf("servercmdKept = %d, want 1", report.servercmdKept)
	}
}

func TestSanitizerRoundtimeTranslated(t *testing.T) {
	outputs, _ := runSanitizer([]kvList{srvEntity, srvRelay("srv,Command,mp_roundtime 5,0,-1", "r")}, nil)
	assertOutputs(t, outputs, "srv,Command,roundtime_new 300,0,-1")
}

func TestSanitizerMixedLineKeepsSafePart(t *testing.T) {
	outputs, _ := runSanitizer([]kvList{srvEntity, srvRelay("srv,Command,sv_gravity 300;"+srvEvil+",0,-1", "r")}, nil)
	assertOutputs(t, outputs, "srv,Command,sv_gravity 300,0,-1")
}

func TestSanitizerEscapeSeparator(t *testing.T) {
	outputs, _ := runSanitizer([]kvList{srvEntity, srvRelay("srv\x1bCommand\x1bsay hi\x1b0\x1b-1", "r")}, nil)
	assertOutputs(t, outputs, "srv\x1bCommand\x1bsay hi\x1b0\x1b-1")
}

func TestSanitizerAllowExtraVerb(t *testing.T) {
	outputs, _ := runSanitizer([]kvList{srvEntity, srvRelay("srv,Command,sm_freeze @all,0,-1", "r")}, []string{"sm_freeze"})
	assertOutputs(t, outputs, "srv,Command,sm_freeze @all,0,-1")
}

func TestSanitizerClientCommandUntouched(t *testing.T) {
	client := kvList{{"classname", "point_clientcommand"}, {"targetname", "cl"}}
	outputs, report := runSanitizer([]kvList{client, clientRelay("cl,Command,r_screenoverlay effects/tp_eyefx,0,-1", "r")}, nil)
	assertOutputs(t, outputs, "cl,Command,r_screenoverlay effects/tp_eyefx,0,-1")
	if len(report.servercmdBlocked) != 0 {
		t.Fatalf("unexpected blocks: %#v", report.servercmdBlocked)
	}
}

func TestSanitizerPlainAddOutputUntouched(t *testing.T) {
	outputs, _ := runSanitizer([]kvList{srvRelay("door,AddOutput,speed 200,0,-1", "r")}, nil)
	assertOutputs(t, outputs, "door,AddOutput,speed 200,0,-1")
}

// --- bypasses found in review --------------------------------------------

func TestSanitizerExecBlocked(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvEntity, srvRelay("srv,Command,exec evil.cfg;"+srvEvil+",0,-1", "r")}, nil)
	assertBlocked(t, outputs, report)
}

func TestSanitizerClassnameTargetUnnamed(t *testing.T) {
	unnamed := kvList{{"classname", "point_servercommand"}}
	outputs, report := runSanitizer([]kvList{unnamed, srvRelay("point_servercommand,Command,"+srvEvil+",0,-1", "r")}, nil)
	assertBlocked(t, outputs, report)
}

func TestSanitizerClassnameTargetNamed(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvEntity, srvRelay("point_servercommand,Command,"+srvEvil+",0,-1", "r")}, nil)
	assertBlocked(t, outputs, report)
}

func TestSanitizerWildcardTarget(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvEntity, srvRelay("sr*,Command,"+srvEvil+",0,-1", "r")}, nil)
	assertBlocked(t, outputs, report)
}

func TestSanitizerSelfTarget(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvEntity, srvRelay("!self,Command,"+srvEvil+",0,-1", "r")}, nil)
	assertBlocked(t, outputs, report)
}

func TestSanitizerNameSharedWithClientCommand(t *testing.T) {
	client := kvList{{"classname", "point_clientcommand"}, {"targetname", "srv"}}
	outputs, report := runSanitizer([]kvList{srvEntity, client, srvRelay("srv,Command,"+srvEvil+",0,-1", "r")}, nil)
	assertBlocked(t, outputs, report)
}

func TestSanitizerNewlineInCommand(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvEntity, srvRelay("srv,Command,say hi\n"+srvEvil+",0,-1", "r")}, nil)
	assertOutputs(t, outputs)
	if len(report.servercmdBlocked) == 0 {
		t.Fatal("expected the newline statement to be blocked")
	}
}

func TestSanitizerAddOutputCommand(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvEntity, srvRelay("r,AddOutput,OnUser1 srv:Command:"+srvEvil+":0:-1,0,-1", "r")}, nil)
	assertBlocked(t, outputs, report)
}

func TestSanitizerAddOutputCommandSafePartKept(t *testing.T) {
	outputs, _ := runSanitizer([]kvList{srvEntity, srvRelay("r,AddOutput,OnUser1 srv:Command:say hi:0:-1,0,-1", "r")}, nil)
	assertOutputs(t, outputs, "r,AddOutput,OnUser1 srv:Command:say hi:0:-1,0,-1")
}

// addOutputFields reproduces the Python test's engine-field split: the added
// output is the third comma field, and CBaseEntity::InputAddOutput turns every
// ':' after the output name into ','.
func addOutputFields(t *testing.T, output string) []string {
	t.Helper()
	parts := strings.SplitN(output, ",", 5)
	if len(parts) < 3 {
		t.Fatalf("output %q has no AddOutput parameter", output)
	}
	_, after, found := strings.Cut(parts[2], " ")
	if !found {
		t.Fatalf("output %q has no output name", output)
	}
	return strings.Split(strings.ReplaceAll(after, ":", ","), ",")
}

func TestSanitizerAddOutputColonsInCommandMatchEngine(t *testing.T) {
	// The command is exactly the third engine field, so "say a" is all that
	// runs; the rest lands in the delay / times fields, never in the command.
	outputs, _ := runSanitizer([]kvList{srvEntity, srvRelay("r,AddOutput,OnUser1 srv:Command:say a:b;"+srvEvil+":0:-1,0,-1", "r")}, nil)
	if len(outputs) != 1 {
		t.Fatalf("outputs = %#v, want exactly one", outputs)
	}
	fields := addOutputFields(t, outputs[0])
	if len(fields) < 3 {
		t.Fatalf("engine fields = %#v", fields)
	}
	if fields[1] != "Command" {
		t.Fatalf("input = %q, want Command", fields[1])
	}
	if fields[2] != "say a" {
		t.Fatalf("command = %q, want %q", fields[2], "say a")
	}
}

func TestSanitizerNestedAddOutputCannotReachEngine(t *testing.T) {
	// The nested AddOutput only gets "OnTrigger srv": every later ':' was split
	// off by the outer one.
	outputs, _ := runSanitizer([]kvList{srvEntity, srvRelay("r,AddOutput,OnUser1 r2:AddOutput:OnTrigger srv:Command:"+srvEvil+":0:1,0,-1", "r")}, nil)
	for _, o := range outputs {
		fields := addOutputFields(t, o)
		if len(fields) > 2 && strings.Contains(fields[2], "rcon_password") {
			t.Fatalf("nested AddOutput reached the command field: %#v", fields)
		}
	}
}

func TestSanitizerNestedAddOutputKeyValueKept(t *testing.T) {
	// ze_paranoid_rezurrection uses this for delayed gravity / health changes.
	out := "r,AddOutput,OnUser1 !self:addoutput:gravity 0.25:0.00:1,0,-1"
	outputs, report := runSanitizer([]kvList{srvEntity, srvRelay(out, "r")}, nil)
	assertOutputs(t, outputs, out)
	if len(report.servercmdBlocked) != 0 {
		t.Fatalf("unexpected blocks: %#v", report.servercmdBlocked)
	}
}

func TestSanitizerNestedAddOutputVscripts(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvRelay("r,AddOutput,OnUser1 !self:AddOutput:vscripts evil.nut:0:1,0,-1", "r")}, nil)
	assertOutputs(t, outputs)
	if len(report.servercmdBlocked) == 0 {
		t.Fatal("expected the vscript AddOutput to be blocked")
	}
}

func TestSanitizerRunScriptCode(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvRelay(`!self,RunScriptCode,SendToServerConsole("`+srvEvil+`"),0,-1`, "r")}, nil)
	assertOutputs(t, outputs)
	if len(report.servercmdBlocked) == 0 {
		t.Fatal("expected RunScriptCode to be blocked")
	}
}

func TestSanitizerAddOutputRunScriptCode(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvRelay("r,AddOutput,OnUser1 !self:RunScriptCode:Foo():0:-1,0,-1", "r")}, nil)
	assertOutputs(t, outputs)
	if len(report.servercmdBlocked) == 0 {
		t.Fatal("expected the RunScriptCode AddOutput to be blocked")
	}
}

func TestSanitizerVscriptsKeyValue(t *testing.T) {
	ents := []kvList{{{Key: "classname", Val: "logic_script"}, {Key: "vscripts", Val: "evil.nut"}}}
	report := &portReport{}
	sanitizeServerCommands(ents, report, nil)
	if len(ents[0]) != 1 || getKV(ents[0], "classname") != "logic_script" {
		t.Fatalf("entity = %#v, want only the classname", ents[0])
	}
	if len(report.servercmdBlocked) == 0 {
		t.Fatal("expected the vscripts keyvalue to be blocked")
	}
}

func TestSanitizerAddOutputVscriptsKeyValue(t *testing.T) {
	outputs, report := runSanitizer([]kvList{srvRelay("x,AddOutput,vscripts evil.nut,0,-1", "r")}, nil)
	assertOutputs(t, outputs)
	if len(report.servercmdBlocked) == 0 {
		t.Fatal("expected the vscripts AddOutput to be blocked")
	}
}
