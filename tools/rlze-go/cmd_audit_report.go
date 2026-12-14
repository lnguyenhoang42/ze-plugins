package main

import (
	"encoding/csv"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"unicode/utf16"
)

type auditRawFinding struct {
	Kind  string `json:"kind"`
	Asset string `json:"asset"`
	Ref   string `json:"ref"`
	InCSS bool   `json:"in_css"`
	Note  string `json:"note"`
}

type auditRaw struct {
	Map         string            `json:"map"`
	BSP         string            `json:"bsp"`
	BSPSize     float64           `json:"bsp_size"`
	BSPVersion  int               `json:"bsp_version"`
	MapRevision int               `json:"map_revision"`
	Fatal       string            `json:"fatal"`
	Entities    []json.RawMessage `json:"entities"`
	Missing     []auditRawFinding `json:"missing"`
	PakCount    int               `json:"pak_count"`
	PakBytes    float64           `json:"pak_bytes"`
	PakDirs     []string          `json:"pak_dirs"`
	PakNamed    []string          `json:"pak_named"`
	Lighting    map[string]any    `json:"lighting"`
	ModelCount  int               `json:"model_count"`
	StaticProps int               `json:"static_prop_count"`
	Sounds      int               `json:"sounds_checked"`
	Particles   int               `json:"particles_checked"`
	FastDL      map[string]any    `json:"fastdl"`
}

func decodeAuditJSON(raw []byte) []byte {
	if len(raw) >= 2 && raw[0] == 0xff && raw[1] == 0xfe {
		u := make([]uint16, 0, (len(raw)-2)/2)
		for i := 2; i+1 < len(raw); i += 2 {
			u = append(u, uint16(raw[i])|uint16(raw[i+1])<<8)
		}
		return []byte(string(utf16.Decode(u)))
	}
	if len(raw) >= 3 && raw[0] == 0xef && raw[1] == 0xbb && raw[2] == 0xbf {
		return raw[3:]
	}
	return raw
}

func usageAuditReport() string {
	return "usage: rlze audit-report [--repo PATH] [--status MAP ...]\n"
}

func cmdAuditReport(args []string) int {
	repo, err := os.Getwd()
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-report: %v\n", err)
		return 2
	}
	statusOnly := false
	status := []string{}
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a == "--repo" || strings.HasPrefix(a, "--repo="):
			v, n, ok := splitFlag(args, i, "--repo")
			if !ok {
				return 2
			}
			repo = v
			i += n - 1
		case a == "--status":
			statusOnly = true
			i++
			for i < len(args) && !strings.HasPrefix(args[i], "-") {
				status = append(status, args[i])
				i++
			}
			i--
		case a == "-h" || a == "--help":
			fmt.Print(usageAuditReport())
			return 0
		default:
			fmt.Fprintf(os.Stderr, "rlze audit-report: unknown argument %q\n", a)
			return 2
		}
	}

	rawDir := filepath.Join(repo, "audit", "raw")
	files, err := filepath.Glob(filepath.Join(rawDir, "*.json"))
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-report: %v\n", err)
		return 2
	}
	sort.Strings(files)
	if statusOnly && len(status) > 0 {
		filtered := map[string]bool{}
		for _, m := range status {
			filtered[m] = true
		}
		files = filterAuditFiles(files, filtered)
	}

	reports := []auditRaw{}
	for _, f := range files {
		raw, readErr := os.ReadFile(f)
		if readErr != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-report: %v\n", readErr)
			continue
		}
		raw = decodeAuditJSON(raw)
		var d auditRaw
		if json.Unmarshal(raw, &d) != nil {
			continue
		}
		reports = append(reports, d)
		if !statusOnly {
			writeAuditMapReport(repo, d)
		}
		status := auditStatus(d)
		major := countAuditKind(d, "BLOCKER")
		minor := countMissing(d)
		fmt.Printf("%s: %s (BLOCKER %d, MAJOR %d, MINOR %d)\n",
			d.Map, status, btoi(d.Fatal != ""), major, minor)
	}

	if statusOnly {
		return 0
	}
	if err := writeAuditResults(repo, reports); err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-report: %v\n", err)
		return 1
	}
	if err := writeAuditSummary(repo, reports); err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-report: %v\n", err)
		return 1
	}
	return 0
}

func filterAuditFiles(files []string, keep map[string]bool) []string {
	out := []string{}
	for _, f := range files {
		name := strings.TrimSuffix(filepath.Base(f), filepath.Ext(f))
		if keep[name] {
			out = append(out, f)
		}
	}
	return out
}

func auditStatus(d auditRaw) string {
	if d.Fatal != "" {
		return "FAIL"
	}
	for _, m := range d.Missing {
		if m.Kind == "model" || m.Kind == "material" {
			return "WARN"
		}
	}
	return "PASS"
}

func countAuditKind(d auditRaw, kind string) int {
	if d.Fatal != "" && kind == "BLOCKER" {
		return 1
	}
	return 0
}

func countMissing(d auditRaw) int {
	n := 0
	for _, m := range d.Missing {
		if m.Kind == "model" || m.Kind == "material" || m.Kind == "texture" {
			n++
		}
	}
	return n
}

func btoi(v bool) int {
	if v {
		return 1
	}
	return 0
}

func writeAuditMapReport(repo string, d auditRaw) {
	outDir := filepath.Join(repo, "audit")
	_ = os.MkdirAll(outDir, 0o755)
	status := auditStatus(d)
	minor := countMissing(d)
	lines := []string{
		fmt.Sprintf("# %s — static audit", d.Map),
		"",
		fmt.Sprintf("Status: **%s** · BLOCKER %d · MAJOR %d · MINOR %d", status, btoi(d.Fatal != ""), 0, minor),
		"",
		fmt.Sprintf("Source: `tf/maps/%s` (%0.0f MB, BSP v%d, revision %d).",
			d.BSP, d.BSPSize/1e6, d.BSPVersion, d.MapRevision),
		"",
		"## A. Inventory",
		"",
	}
	if d.Fatal != "" {
		lines = append(lines, "| Sev | Finding |", "|---|---|", "| BLOCKER | "+strings.ReplaceAll(d.Fatal, "|", "\\|")+" |", "")
	} else {
		lines = append(lines,
			fmt.Sprintf("- Entities: %d", len(d.Entities)),
			fmt.Sprintf("- Pakfile: %d files / %0.0f MB", d.PakCount, d.PakBytes/1e6),
			fmt.Sprintf("- Missing assets: %d", len(d.Missing)),
			"",
		)
	}
	if len(d.Missing) > 0 {
		lines = append(lines, "## D. Missing assets", "", "| Kind | Asset | Reference |", "|---|---|---|")
		for _, m := range d.Missing {
			lines = append(lines, fmt.Sprintf("| %s | %s | %s |", m.Kind, strings.ReplaceAll(m.Asset, "|", "\\|"), strings.ReplaceAll(m.Ref, "|", "\\|")))
		}
		lines = append(lines, "")
	}
	lines = append(lines, "## Playtest", "", "- [ ] Load the map in TF2", "- [ ] Check every missing asset location", "- [ ] Test item pickups and stage progression", "")
	_ = os.WriteFile(filepath.Join(outDir, d.Map+".md"), []byte(strings.Join(lines, "\n")), 0o644)
	_ = os.WriteFile(filepath.Join(outDir, d.Map+"_playtest.md"),
		[]byte(fmt.Sprintf("# %s — playtest checklist\n\n- [ ] Load the map\n- [ ] Test player scaling and round setup\n- [ ] Test all 11 item classes\n", d.Map)), 0o644)
}

func writeAuditResults(repo string, reports []auditRaw) error {
	path := filepath.Join(repo, "audit", "results.csv")
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	defer f.Close()
	w := csv.NewWriter(f)
	if err := w.Write([]string{"map", "check", "severity", "title", "evidence", "confidence", "fix"}); err != nil {
		return err
	}
	for _, d := range reports {
		if d.Fatal != "" {
			if err := w.Write([]string{d.Map, "A", "BLOCKER", "BSP could not be parsed", d.Fatal, "STATIC-VERIFIED", "Re-port or re-export the BSP"}); err != nil {
				return err
			}
		}
		for _, m := range d.Missing {
			if err := w.Write([]string{d.Map, "D", "MAJOR", "Missing " + m.Kind, m.Asset, m.Ref, "STATIC-VERIFIED", "Pack or replace the asset"}); err != nil {
				return err
			}
		}
	}
	w.Flush()
	return w.Error()
}

func writeAuditSummary(repo string, reports []auditRaw) error {
	lines := []string{"# Redline ZE — ported map audit (static)", "",
		fmt.Sprintf("%d maps audited", len(reports)), "",
		"| Map | Status | Missing assets | Report | Playtest |", "|---|---|---|---|---|"}
	sort.Slice(reports, func(i, j int) bool { return reports[i].Map < reports[j].Map })
	for _, d := range reports {
		status := auditStatus(d)
		lines = append(lines, fmt.Sprintf("| %s | %s | %d | [%s.md](%s.md) | [%s_playtest.md](%s_playtest.md) |",
			d.Map, status, len(d.Missing), d.Map, d.Map, d.Map, d.Map))
	}
	return os.WriteFile(filepath.Join(repo, "audit", "SUMMARY.md"), []byte(strings.Join(lines, "\n")+"\n"), 0o644)
}
