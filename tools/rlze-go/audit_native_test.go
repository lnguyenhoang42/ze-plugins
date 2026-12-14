package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestNativeAuditCollectAndReport(t *testing.T) {
	base := t.TempDir()
	mapsDir := filepath.Join(base, "maps")
	if err := os.MkdirAll(mapsDir, 0o755); err != nil {
		t.Fatal(err)
	}
	buildFixtureMap(t, filepath.Join(mapsDir, "fixture.bsp"), filepath.Join(base, "cstrike"))

	out, err := collectAuditMap(
		filepath.Join(mapsDir, "fixture.bsp"),
		"",
		auditCollectOptions{tf2Root: base},
	)
	if err != nil {
		t.Fatal(err)
	}
	if out["map"] != "fixture" || out["bsp"] != "fixture.bsp" {
		t.Fatalf("unexpected audit identity: %#v", out)
	}
	if _, err := json.Marshal(out); err != nil {
		t.Fatal(err)
	}

	repo := filepath.Join(base, "repo")
	rawDir := filepath.Join(repo, "audit", "raw")
	if err := os.MkdirAll(rawDir, 0o755); err != nil {
		t.Fatal(err)
	}
	blob, err := json.Marshal(out)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(rawDir, "fixture.json"), blob, 0o644); err != nil {
		t.Fatal(err)
	}
	if code := cmdAuditReport([]string{"--repo", repo}); code != 0 {
		t.Fatalf("audit-report exit %d", code)
	}
	for _, name := range []string{"SUMMARY.md", "results.csv", "fixture.md", "fixture_playtest.md"} {
		if _, err := os.Stat(filepath.Join(repo, "audit", name)); err != nil {
			t.Fatalf("missing report %s: %v", name, err)
		}
	}
}
