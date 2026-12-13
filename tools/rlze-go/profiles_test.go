package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Mirrors tools/test_validate_profiles.py.

func floatPtr(f float64) *float64 { return &f }

func TestCvarRangeMinAndMax(t *testing.T) {
	lo, hi := floatPtr(3), floatPtr(30)
	if p := cvarRangeProblem("20", lo, hi); p != "" {
		t.Errorf("20 should fit 3..30, got %q", p)
	}
	for _, v := range []string{"35", "1"} {
		p := cvarRangeProblem(v, lo, hi)
		if !strings.Contains(p, "3..30") {
			t.Errorf("%s should be out of 3..30, got %q", v, p)
		}
	}
}

func TestCvarRangeMinOnly(t *testing.T) {
	lo := floatPtr(0)
	if p := cvarRangeProblem("5000", lo, nil); p != "" {
		t.Errorf("5000 should fit >= 0, got %q", p)
	}
	p := cvarRangeProblem("-1", lo, nil)
	if !strings.Contains(p, ">= 0") {
		t.Errorf("-1 should be below >= 0, got %q", p)
	}
}

func TestCvarRangeMaxOnly(t *testing.T) {
	hi := floatPtr(10)
	if p := cvarRangeProblem("-50", nil, hi); p != "" {
		t.Errorf("-50 should fit <= 10, got %q", p)
	}
	p := cvarRangeProblem("11", nil, hi)
	if !strings.Contains(p, "<= 10") {
		t.Errorf("11 should be above <= 10, got %q", p)
	}
}

func TestCvarRangeNoBoundsAcceptsText(t *testing.T) {
	if p := cvarRangeProblem("ze_ladder", nil, nil); p != "" {
		t.Errorf("an unbounded cvar accepts anything, got %q", p)
	}
}

func TestCvarRangeBoundedNeedsNumber(t *testing.T) {
	if p := cvarRangeProblem("abc", floatPtr(0), floatPtr(1)); !strings.Contains(p, "needs a number") {
		t.Errorf("want a needs-a-number problem, got %q", p)
	}
}

func TestCvarBoundsParsedFromCreateConVar(t *testing.T) {
	src := "CreateConVar(\"a_both\", \"1\", \"d\", _, true, 0.0, true, 1.0);\n" +
		"CreateConVar(\"a_min\", \"1\", \"d\", _, true, 0.5);\n" +
		"CreateConVar(\"a_max\", \"1\", \"d\", _, false, 0.0, true, 9.0);\n" +
		"CreateConVar(\"a_none\", \"x\", \"d\");\n"

	got := map[string][]string{}
	for _, m := range cvarBoundsRE.FindAllStringSubmatch(src, -1) {
		got[m[1]] = m
	}
	for _, want := range []string{"a_both", "a_min", "a_max", "a_none"} {
		if _, ok := got[want]; !ok {
			t.Errorf("regex missed %s", want)
		}
	}
	if g := got["a_min"]; g[2] != "true" || g[4] != "" {
		t.Errorf("a_min: want (true, no max), got (%q, %q)", g[2], g[4])
	}
	if g := got["a_max"]; g[2] != "false" || g[5] != "9.0" {
		t.Errorf("a_max: want (false, 9.0), got (%q, %q)", g[2], g[5])
	}
}

func TestParseKVNestedAndComments(t *testing.T) {
	root, body, err := parseKV("// c\n\"MapProfile\"\n{\n \"a\" \"1\"\n \"items\" { \"x\" { \"type\" \"gun\" } }\n}\n")
	if err != nil {
		t.Fatalf("parseKV: %v", err)
	}
	if root != "MapProfile" {
		t.Errorf("root = %q", root)
	}
	if len(body) < 2 {
		t.Fatalf("want 2 entries, got %d", len(body))
	}
	if body[0].key != "a" || body[0].val.str != "1" {
		t.Errorf("entry 0 = %q/%q", body[0].key, body[0].val.str)
	}
	if body[1].key != "items" || !body[1].val.isBlk {
		t.Errorf("entry 1 should be the items block, got %q (block=%v)", body[1].key, body[1].val.isBlk)
	}
}

func TestParseKVError(t *testing.T) {
	if _, _, err := parseKV(`"MapProfile" { "a" `); err == nil {
		t.Fatal("want an error for a truncated file")
	}
}

// checkBody writes a hand-written profile with the given body and runs the
// checker the same way the Python tests do: no cvars known, no BSP.
func checkBody(t *testing.T, body string) (errs, warns []string) {
	t.Helper()
	dir := t.TempDir()
	path := filepath.Join(dir, "ze_test_tf2.cfg")
	content := "// hand-written\n\"MapProfile\"\n{\n" + body + "\n}\n"
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
	return checkProfile(path, map[string]cvarBounds{}, nil)
}

func TestProfileDefaultsNeedNoKeys(t *testing.T) {
	errs, warns := checkBody(t, "")
	if len(errs) != 0 || len(warns) != 0 {
		t.Fatalf("want no output, got errs=%v warns=%v", errs, warns)
	}
}

func TestProfileExtraButtonClasses(t *testing.T) {
	if errs, _ := checkBody(t, `"extra_button_classes" "momentary_rot_button, func_door"`); len(errs) != 0 {
		t.Errorf("want no errors, got %v", errs)
	}
	errs, _ := checkBody(t, `"extra_button_classes" "momentary rot button"`)
	if !hasSubstring(errs, "not a valid entity classname") {
		t.Errorf("want a classname error, got %v", errs)
	}
	errs, warns := checkBody(t, `"extra_button_classes" "func_button"`)
	if len(errs) != 0 {
		t.Errorf("want no errors, got %v", errs)
	}
	if !hasSubstring(warns, "always scanned") {
		t.Errorf("want an always-scanned warning, got %v", warns)
	}
}

func TestProfileHurtScale(t *testing.T) {
	for _, good := range []string{"1.0", "3", "0.5", ".25"} {
		if errs, _ := checkBody(t, `"hurt_scale" "`+good+`"`); len(errs) != 0 {
			t.Errorf("hurt_scale %q should pass, got %v", good, errs)
		}
	}
	for _, bad := range []string{"0", "0.0", "-2", "abc", ""} {
		errs, _ := checkBody(t, `"hurt_scale" "`+bad+`"`)
		if !hasSubstring(errs, "number above 0") {
			t.Errorf("hurt_scale %q should fail, got %v", bad, errs)
		}
	}
}

func TestProfilePlayerScaleNotPerMap(t *testing.T) {
	errs, _ := checkBody(t, `"convars" { "sm_rlze_player_scale" "0.70" }`)
	if !hasSubstring(errs, "same on every map") {
		t.Errorf("want a global-only error, got %v", errs)
	}
}

func TestProfileHomingTargets(t *testing.T) {
	if errs, _ := checkBody(t, `"homing_targets" "babyboss_hp, babyboss_hp2"`); len(errs) != 0 {
		t.Errorf("want no errors, got %v", errs)
	}
	errs, _ := checkBody(t, `"homing_targets" { "a" "b" }`)
	if !hasSubstring(errs, "comma-separated") {
		t.Errorf("want a comma-separated error, got %v", errs)
	}
}

func TestProfileDuplicateItemKey(t *testing.T) {
	item := `"items" { "gun1" { "type" "gun" "pickup_relay" "r" "templated" "0" %s } }`
	ok := strings.Replace(item, "%s", "", 1)
	if errs, _ := checkBody(t, ok); len(errs) != 0 {
		t.Errorf("want no errors, got %v", errs)
	}
	dup := strings.Replace(item, "%s", `"type" "ability"`, 1)
	errs, _ := checkBody(t, dup)
	if !hasSubstring(errs, "duplicate key 'type'") {
		t.Errorf("want a duplicate-key error, got %v", errs)
	}
}

func TestProfileRealRepoHasNoErrors(t *testing.T) {
	repo := filepath.Join("..", "..")
	known, err := pluginCvars(filepath.Join(repo, "addons", "sourcemod", "scripting"))
	if err != nil {
		t.Fatalf("pluginCvars: %v", err)
	}
	files, err := filepath.Glob(filepath.Join(repo, "addons", "sourcemod", "configs", "redline_ze", "maps", "*.cfg"))
	if err != nil {
		t.Fatalf("glob: %v", err)
	}
	if len(files) == 0 {
		t.Fatal("no profiles found")
	}
	for _, f := range files {
		errs, _ := checkProfile(f, known, nil)
		if len(errs) != 0 {
			t.Errorf("%s: %v", filepath.Base(f), errs)
		}
	}
}
