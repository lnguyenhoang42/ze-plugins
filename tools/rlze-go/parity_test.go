package main

// The parity gate: run the Go port and the Python reference on the same input
// and require identical stdout and identical exit code. This is what makes the
// port trustworthy - a rewrite that "looks right" but drifts on one message is
// worse than no rewrite, because the output is what CI and humans read.

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"testing"
)

var (
	buildOnce sync.Once
	toolPath  string
	toolErr   error
)

func TestMain(m *testing.M) {
	code := m.Run()
	if toolPath != "" {
		os.RemoveAll(filepath.Dir(toolPath))
	}
	os.Exit(code)
}

// rlzeBinary builds the CLI once per test run and returns its path.
func rlzeBinary(t *testing.T) string {
	t.Helper()
	buildOnce.Do(func() {
		dir, err := os.MkdirTemp("", "rlze-parity-")
		if err != nil {
			toolErr = err
			return
		}
		exe := filepath.Join(dir, "rlze")
		if runtime.GOOS == "windows" {
			exe += ".exe"
		}
		cmd := exec.Command("go", "build", "-o", exe, ".")
		if out, err := cmd.CombinedOutput(); err != nil {
			toolErr = fmt.Errorf("go build: %v\n%s", err, out)
			return
		}
		toolPath = exe
	})
	if toolErr != nil {
		t.Fatalf("cannot build the CLI: %v", toolErr)
	}
	return toolPath
}

// pythonExe finds an interpreter for the reference implementation. The parity
// gate needs it; without one the test is skipped rather than failed, so a
// Go-only checkout still runs.
func pythonExe(t *testing.T) string {
	t.Helper()
	for _, candidate := range []string{"python3", "python", "py"} {
		if p, err := exec.LookPath(candidate); err == nil {
			return p
		}
	}
	t.Skip("parity gate: no python interpreter on PATH")
	return ""
}

type runResult struct {
	output string
	code   int
}

func runCmd(t *testing.T, args ...string) runResult {
	t.Helper()
	cmd := exec.Command(args[0], args[1:]...)
	var buf bytes.Buffer
	cmd.Stdout = &buf
	cmd.Stderr = &buf
	err := cmd.Run()

	code := 0
	if err != nil {
		var exitErr *exec.ExitError
		if !errors.As(err, &exitErr) {
			t.Fatalf("run %s: %v", strings.Join(args, " "), err)
		}
		code = exitErr.ExitCode()
	}
	return runResult{output: normalizeNewlines(buf.String()), code: code}
}

// normalizeNewlines removes the console's line-ending translation so the gate
// compares what the tools mean, not which platform they ran on: Python's text
// mode writes CRLF on Windows, Go writes LF. On Linux both already emit LF.
func normalizeNewlines(s string) string {
	return strings.ReplaceAll(s, "\r\n", "\n")
}

// assertParity runs both implementations with the arguments given and fails on
// any difference, showing the first mismatching line.
func assertParity(t *testing.T, name string, pythonScript string, pyArgs, goArgs []string) {
	t.Helper()

	py := runCmd(t, append([]string{pythonExe(t), pythonScript}, pyArgs...)...)
	bfs := runCmd(t, append([]string{rlzeBinary(t)}, goArgs...)...)

	// Python's stdout is opened in text mode, so on Windows its "\n" arrives as
	// "\r\n" while Go writes "\n" verbatim. The line endings are the console's,
	// not the tool's, so normalise before comparing.
	pyOut := strings.ReplaceAll(py.output, "\r\n", "\n")
	goOut := strings.ReplaceAll(bfs.output, "\r\n", "\n")

	if pyOut == goOut && py.code == bfs.code {
		return
	}

	t.Errorf("%s: Go and Python disagree (go exit %d, python exit %d)\n%s",
		name, bfs.code, py.code, diffOutput(pyOut, goOut))
}

func diffOutput(py, goOut string) string {
	pyLines := strings.Split(py, "\n")
	goLines := strings.Split(goOut, "\n")
	limit := len(pyLines)
	if len(goLines) < limit {
		limit = len(goLines)
	}
	for i := 0; i < limit; i++ {
		if pyLines[i] != goLines[i] {
			return fmt.Sprintf("line %d:\n  python: %q\n  go:     %q\n", i+1, pyLines[i], goLines[i])
		}
	}
	if len(pyLines) != len(goLines) {
		return fmt.Sprintf("line count: python %d, go %d\n  extra python: %q\n  extra go:     %q",
			len(pyLines), len(goLines),
			strings.Join(pyLines[limit:], "\n"), strings.Join(goLines[limit:], "\n"))
	}
	// Same text, different exit code (assertParity has already checked the code).
	return "identical output, differing exit code\n"
}

// profileCorpus is the fixture set both implementations are run against. Every
// message the validator can print is reachable from here, including the block
// values that render through Python's repr().
var profileCorpus = map[string]string{
	"ze_clean_tf2.cfg": `// hand-written
"MapProfile"
{
    "ignore_buttons" "btn_a, btn_b"
    "stage_autowin" "1"
    "hurt_scale" "1.5"
}
`,
	"ze_Upper_tf2.cfg": `// hand-written
"MapProfile"
{
}
`,
	"ze_noheader_tf2.cfg": `"MapProfile"
{
}
`,
	"ze_badtoken_tf2.cfg": `"MapProfile"
{
    "a" "unterminated
}
`,
	"ze_novalue_tf2.cfg": `"MapProfile"
{
    "a"
}
`,
	"ze_open_tf2.cfg": `// hand-written
"MapProfile"
{
    "a" "1"
`,
	"ze_root_tf2.cfg": `// hand-written
"WrongRoot"
{
}
`,
	"ze_csv_tf2.cfg": "// hand-written\n\"MapProfile\"\n{\n" +
		"    \"boss_counters\" \"" + strings.Join(manyNames("boss", 200), ",") + "\"\n" +
		"    \"boss_breakables\" {\n        \"a\" \"b\"\n    }\n}\n",
	"ze_scalars_tf2.cfg": `// hand-written
"MapProfile"
{
    "stage_autowin" "2"
    "human_only_buttons" "x"
    "hurt_scale" "0"
    "nonsense_key" "1"
}
`,
	"ze_dups_tf2.cfg": `// hand-written
"MapProfile"
{
    "stage_autowin" "0"
    "hurt_scale" "1"
    "stage_autowin" "1"
    "hurt_scale" "2"
    "stage_autowin" "1"
}
`,
	"ze_classes_tf2.cfg": `// hand-written
"MapProfile"
{
    "extra_button_classes" "momentary_rot_button, func_door"
}
`,
	"ze_classes_bad_tf2.cfg": `// hand-written
"MapProfile"
{
    "extra_button_classes" "momentary rot button"
}
`,
	"ze_classes_default_tf2.cfg": `// hand-written
"MapProfile"
{
    "extra_button_classes" "func_button, func_rot_button"
}
`,
	"ze_convars_tf2.cfg": `// hand-written
"MapProfile"
{
    "convars"
    {
        "sm_rlze_player_scale" "0.70"
        "sm_rlze_no_such_cvar" "1"
        "sm_rlze_mine_radius" "1000"
        "sm_rlze_engi_metal_regen" "abc"
        "sm_rlze_spy_mines" { "a" "b" }
        "sv_gravity" "800"
        "sm_rlze_mine_freeze_dur" "2.5"
    }
}
`,
	"ze_blocks_tf2.cfg": `// hand-written
"MapProfile"
{
    "convars" "1"
    "items" "1"
}
`,
	"ze_items_tf2.cfg": "// hand-written\n\"MapProfile\"\n{\n" +
		"    \"ignore_buttons\" \"btn_a, btn_b\"\n" +
		"    \"items\"\n    {\n" +
		"        \"gun1\" { \"type\" \"gun\" \"pickup_relay\" \"relay1\" \"templated\" \"0\" \"buttons\" \"btn_a\" }\n" +
		"        \"gun1\" { \"type\" \"gun\" \"pickup_relay\" \"relay2\" \"templated\" \"0\" }\n" +
		"        \"emptyitem\" { }\n" +
		"        \"typ\" { \"type\" \"laser\" \"pickup_relay\" \"r\" \"templated\" \"2\" \"cooldown\" \"x\" \"wat\" \"1\" }\n" +
		"        \"ability\" { \"type\" \"ability\" \"pickup_relay\" \"r\" \"templated\" \"0\" }\n" +
		"        \"notignored\" { \"type\" \"gun\" \"pickup_relay\" \"r\" \"templated\" \"0\" \"buttons\" \"btn_c\" }\n" +
		"        \"dupfield\" { \"type\" \"gun\" \"type\" \"ability\" \"pickup_relay\" \"r\" \"templated\" \"0\" }\n" +
		"        \"blocktype\" { \"type\" { \"a\" \"b\" } \"pickup_relay\" \"r\" \"templated\" \"0\" }\n" +
		"        \"notablock\" \"1\"\n" +
		"        \"templated_bad\" { \"type\" \"gun\" \"pickup_relay\" \"r\" \"templated\" \"yes\" \"buttons\" \"btn_a\" }\n" +
		"        \"long\" { \"type\" \"gun\" \"pickup_relay\" \"r\" \"templated\" \"0\" \"buttons\" \"" +
		strings.Join(manyNames("zzzzzzzzzzzz", 30), ",") + "\" }\n" +
		"    }\n}\n",
	"ze_toomanyitems_tf2.cfg": "// hand-written\n\"MapProfile\"\n{\n    \"items\"\n    {\n" +
		manyItems(65) + "    }\n}\n",
	"ze_longname_tf2.cfg": "// hand-written\n\"MapProfile\"\n{\n    \"items\"\n    {\n" +
		"        \"" + strings.Repeat("x", 70) +
		"\" { \"type\" \"gun\" \"pickup_relay\" \"r\" \"templated\" \"0\" }\n    }\n}\n",
	"ze_blockvalues_tf2.cfg": `// hand-written
"MapProfile"
{
    "hurt_scale" { "a" "b" }
    "stage_autowin" { "c" "d" }
    "boss_counters" "ok"
}
`,
	"ze_entities_tf2.cfg": `// hand-written
"MapProfile"
{
    "ignore_buttons" "btn_a"
    "boss_counters" "Counter1, ADMIN_things"
    "items"
    {
        "tpl1" { "type" "gun" "pickup_relay" "relay1" "templated" "1" "buttons" "btn_a" }
        "tpl0" { "type" "gun" "pickup_relay" "relay2" "templated" "0" "buttons" "btn_a" }
    }
}
`,
}

func manyNames(prefix string, n int) []string {
	out := make([]string, n)
	for i := range out {
		out[i] = fmt.Sprintf("%s%d", prefix, i)
	}
	return out
}

func manyItems(n int) string {
	var b strings.Builder
	for i := 0; i < n; i++ {
		fmt.Fprintf(&b, "        \"it%02d\" { \"type\" \"gun\" \"pickup_relay\" \"r\" \"templated\" \"0\" }\n", i)
	}
	return b.String()
}

func writeCorpus(t *testing.T, dir string) []string {
	t.Helper()
	names := make([]string, 0, len(profileCorpus))
	for name := range profileCorpus {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte(profileCorpus[name]), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return names
}

// TestParityValidateProfilesFixtures is the main gate: every fixture, both
// implementations, byte-identical output.
func TestParityValidateProfilesFixtures(t *testing.T) {
	repo, err := filepath.Abs(filepath.Join("..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	script := filepath.Join(repo, "tools", "validate_profiles.py")

	dir := t.TempDir()
	names := writeCorpus(t, dir)
	files := make([]string, len(names))
	for i, n := range names {
		files[i] = filepath.Join(dir, n)
	}

	assertParity(t, "profile fixtures", script, files, append([]string{"validate-profiles", "--repo", repo}, files...))
}

// TestParityValidateProfilesRealRepo runs both over the 27 committed profiles.
func TestParityValidateProfilesRealRepo(t *testing.T) {
	repo, err := filepath.Abs(filepath.Join("..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	script := filepath.Join(repo, "tools", "validate_profiles.py")

	assertParity(t, "real profiles", script, nil, []string{"validate-profiles", "--repo", repo})
}

// TestParityValidateProfilesMapsDir compares entity-name checks in Go and Python.
func TestParityValidateProfilesMapsDir(t *testing.T) {
	py := pythonExe(t)
	rlze := rlzeBinary(t)
	repoRoot := filepathAbs(t, "../..")
	base := t.TempDir()
	mapsDir := filepath.Join(base, "maps")
	if err := os.MkdirAll(mapsDir, 0o755); err != nil {
		t.Fatal(err)
	}
	buildFixtureMap(t, filepath.Join(mapsDir, "fixture.bsp"), filepath.Join(base, "cstrike"))

	fixtureProfile := filepath.Join(base, "fixture.cfg")
	if err := os.WriteFile(fixtureProfile, []byte(`// Auto-generated by parity test
"MapProfile"
{
    "stage_autowin" "1"
    "ignore_buttons" "nested,missing_button"
}
`), 0o644); err != nil {
		t.Fatal(err)
	}

	pyRes := runCmdDir(t, base, py,
		filepath.Join(repoRoot, "tools", "validate_profiles.py"),
		"--maps-dir", mapsDir, fixtureProfile)
	goRes := runCmdDir(t, base, rlze,
		"validate-profiles", "--repo", repoRoot, "--maps-dir", mapsDir, fixtureProfile)
	if pyRes.output != goRes.output || pyRes.code != goRes.code {
		t.Fatalf("maps-dir output disagrees (py %d, go %d)\n%s",
			pyRes.code, goRes.code, diffOutput(pyRes.output, goRes.output))
	}
}

// TestParityCheckVersionsFixtures covers every branch of the version check.
func TestParityCheckVersionsFixtures(t *testing.T) {
	repo, err := filepath.Abs(filepath.Join("..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	script := filepath.Join(repo, "tools", "check_versions.py")

	cases := []struct {
		name string
		repo versionRepo
	}{
		{"consistent", versionRepo{}},
		{"hardcoded plugin version", versionRepo{sp: strings.Replace(testSPOK, "RLZE_VERSION,", `"2.0.0",`, 1)}},
		{"badge mismatch", versionRepo{readme: strings.Replace(testREADME, "v2.0.0", "v1.9.9", 1)}},
		{"missing changelog", versionRepo{changelog: "# Changelog\n\n## Unreleased\n"}},
		{"missing myinfo", versionRepo{sp: "public void OnPluginStart() {}\n"}},
		{"no plugins", versionRepo{noPlugins: true}},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			dir := makeVersionRepo(t, tc.repo)
			assertParity(t, tc.name, script,
				[]string{"--repo", dir},
				[]string{"check-versions", "--repo", dir})
		})
	}
}

// TestParityCheckVersionsRealRepo runs both over the actual repository.
func TestParityCheckVersionsRealRepo(t *testing.T) {
	repo, err := filepath.Abs(filepath.Join("..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	script := filepath.Join(repo, "tools", "check_versions.py")

	assertParity(t, "real repo", script,
		[]string{"--repo", repo},
		[]string{"check-versions", "--repo", repo})
}
