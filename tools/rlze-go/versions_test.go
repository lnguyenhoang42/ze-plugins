package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The fixtures are the ones in tools/test_check_versions.py, so both
// implementations are held to the same behaviour.
const (
	testINC       = "#define RLZE_VERSION        \"2.0.0\"\n"
	testSPOK      = "public Plugin myinfo =\n{\n    name        = \"X\",\n    version     = RLZE_VERSION,\n    url         = \"\"\n};\n"
	testREADME    = "[![Version](https://img.shields.io/badge/Release-v2.0.0-brightgreen)](x)\n"
	testChangelog = "# Changelog\n\n## Unreleased\n\n## v2.0.0\n"
)

type versionRepo struct {
	sp        string
	readme    string
	changelog string
	noPlugins bool
}

func makeVersionRepo(t *testing.T, v versionRepo) string {
	t.Helper()
	root := t.TempDir()
	scripting := filepath.Join(root, "addons", "sourcemod", "scripting")
	if err := os.MkdirAll(filepath.Join(scripting, "include"), 0o755); err != nil {
		t.Fatal(err)
	}
	write := func(path, content string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(scripting, "include", "redline_ze.inc"), testINC)
	if !v.noPlugins {
		write(filepath.Join(scripting, "rlze_a.sp"), testSPOK)
		sp := v.sp
		if sp == "" {
			sp = testSPOK
		}
		write(filepath.Join(scripting, "rlze_b.sp"), sp)
	}
	readme := v.readme
	if readme == "" {
		readme = testREADME
	}
	changelog := v.changelog
	if changelog == "" {
		changelog = testChangelog
	}
	write(filepath.Join(root, "README.md"), readme)
	write(filepath.Join(root, "CHANGELOG.md"), changelog)
	return root
}

func runVersionCheck(t *testing.T, v versionRepo) []string {
	t.Helper()
	errs, err := checkVersions(makeVersionRepo(t, v))
	if err != nil {
		t.Fatalf("checkVersions: %v", err)
	}
	return errs
}

func TestCheckVersionsConsistent(t *testing.T) {
	if errs := runVersionCheck(t, versionRepo{}); len(errs) != 0 {
		t.Fatalf("want no errors, got %v", errs)
	}
}

func TestCheckVersionsHardcodedPluginVersion(t *testing.T) {
	literal := strings.Replace(testSPOK, "RLZE_VERSION,", `"2.0.0",`, 1)
	errs := runVersionCheck(t, versionRepo{sp: literal})
	if len(errs) != 1 {
		t.Fatalf("want exactly 1 error, got %v", errs)
	}
	if !strings.Contains(errs[0], "rlze_b.sp") {
		t.Errorf("error does not name the plugin: %q", errs[0])
	}
}

func TestCheckVersionsBadgeMismatch(t *testing.T) {
	readme := strings.Replace(testREADME, "v2.0.0", "v1.9.9", 1)
	errs := runVersionCheck(t, versionRepo{readme: readme})
	if !hasSubstring(errs, "badge") {
		t.Fatalf("want a badge error, got %v", errs)
	}
}

func TestCheckVersionsMissingChangelogSection(t *testing.T) {
	errs := runVersionCheck(t, versionRepo{changelog: "# Changelog\n\n## Unreleased\n"})
	if !hasSubstring(errs, "CHANGELOG") {
		t.Fatalf("want a CHANGELOG error, got %v", errs)
	}
}

func TestCheckVersionsMissingMyinfo(t *testing.T) {
	errs := runVersionCheck(t, versionRepo{sp: "public void OnPluginStart() {}\n"})
	if !hasSubstring(errs, "no myinfo block") {
		t.Fatalf("want a myinfo error, got %v", errs)
	}
}

func TestCheckVersionsMissingMyinfoVersion(t *testing.T) {
	sp := "public Plugin myinfo =\n{\n    name = \"X\",\n    url = \"\"\n};\n"
	errs := runVersionCheck(t, versionRepo{sp: sp})
	if !hasSubstring(errs, "myinfo has no version") {
		t.Fatalf("want a myinfo version error, got %v", errs)
	}
}

func TestCheckVersionsNoPlugins(t *testing.T) {
	errs := runVersionCheck(t, versionRepo{noPlugins: true})
	if !hasSubstring(errs, "no rlze_*.sp plugins") {
		t.Fatalf("want a no-plugins error, got %v", errs)
	}
}

// The real repo must stay consistent; this is the same assertion the Python
// suite makes.
func TestCheckVersionsRealRepo(t *testing.T) {
	errs, err := checkVersions(filepath.Join("..", ".."))
	if err != nil {
		t.Fatalf("checkVersions: %v", err)
	}
	if len(errs) != 0 {
		t.Fatalf("real repo is inconsistent: %v", errs)
	}
}

func hasSubstring(lines []string, want string) bool {
	for _, l := range lines {
		if strings.Contains(l, want) {
			return true
		}
	}
	return false
}
