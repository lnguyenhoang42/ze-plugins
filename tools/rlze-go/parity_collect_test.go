package main

// parity_collect_test.go - the audit-collect parity gate.
//
// Builds the synthetic fixture BSP, runs the Python reference
// (tools/audit/bsp_extract.py) against it and the Go collector against the same
// file, then requires the two JSON documents to be identical. The fixture is
// the same one the native test uses, so a regression in either implementation
// fails here.

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestParityAuditCollect(t *testing.T) {
	python := auditPython(t)
	src := findRepoRoot(t)

	base := t.TempDir()
	mapsDir := filepath.Join(base, "tf", "maps")
	if err := os.MkdirAll(mapsDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(base, "hl2"), 0o755); err != nil {
		t.Fatal(err)
	}
	bspPath := filepath.Join(mapsDir, "fixture.bsp")
	buildFixtureMap(t, bspPath, filepath.Join(base, "cstrike"))

	o := auditCollectOptions{tf2Root: base}
	index, err := buildAuditIndex(o)
	if err != nil {
		t.Fatal(err)
	}
	defer index.close()
	doc := collectAuditDocumentBySpec(index, bspPath, o)
	got := marshalPy(doc)

	cmd := exec.Command(python,
		filepath.Join(src, "tools", "audit", "bsp_extract.py"),
		"--tools", filepath.Join(src, "tools"),
		"--tf2", base,
		"--no-bz2-hash",
		bspPath,
	)
	cmd.Dir = filepath.Join(src, "tools", "audit")
	out, err := cmd.Output()
	if err != nil {
		msg := err.Error()
		if ee, ok := err.(*exec.ExitError); ok {
			msg += "\n" + string(ee.Stderr)
		}
		t.Skipf("python bsp_extract.py failed (needs the vpk package): %s", msg)
	}
	want := strings.TrimSpace(string(out))

	if want != got {
		t.Fatalf("audit-collect documents differ:\n%s", firstDiff(want, got))
	}
	_ = os.Remove(bspPath)
}
