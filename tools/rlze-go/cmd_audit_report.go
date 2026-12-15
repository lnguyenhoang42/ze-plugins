package main

// cmd_audit_report.go - `rlze audit-report`: the Go port of tools/audit/report.py.
//
// Reads audit/raw/<map>.json (from audit-collect) and writes the per-map
// static audit, its playtest checklist, results.csv and SUMMARY.md. The Python
// is the oracle: the files this writes are byte-identical to report.py's.

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"unicode/utf16"
)

// decodeAuditJSON strips the BOM a PowerShell redirect leaves behind: UTF-16LE
// (always, for `>`/`Out-File`) or UTF-8.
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
				fmt.Fprintf(os.Stderr, "rlze audit-report: --repo needs a path\n%s", usageAuditReport())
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
			fmt.Fprintf(os.Stderr, "rlze audit-report: unknown argument %q\n%s", a, usageAuditReport())
			return 2
		}
	}

	rawDir := filepath.Join(repo, "audit", "raw")
	outDir := filepath.Join(repo, "audit")

	var files []string
	if statusOnly && len(status) > 0 {
		for _, n := range status {
			files = append(files, filepath.Join(rawDir, n+".json"))
		}
	} else {
		files, err = filepath.Glob(filepath.Join(rawDir, "*.json"))
		if err != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-report: %v\n", err)
			return 2
		}
		sort.Strings(files)
	}

	reports := []*auditReport{}
	for _, f := range files {
		data, readErr := os.ReadFile(f)
		if readErr != nil {
			name := strings.TrimSuffix(filepath.Base(f), filepath.Ext(f))
			fmt.Printf("%s: no data collected\n", name)
			continue
		}
		doc, parseErr := parseJSON(decodeAuditJSON(data))
		if parseErr != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-report: %s: %v\n", filepath.Base(f), parseErr)
			continue
		}
		R := auditMap(doc, repo)
		writeAuditMapReport(outDir, R, doc)
		reports = append(reports, R)
		c := R.counts()
		fmt.Printf("%s: %s (BLOCKER %d, MAJOR %d, MINOR %d)\n", R.Map, R.status(), c["BLOCKER"], c["MAJOR"], c["MINOR"])
	}

	if statusOnly && len(status) > 0 {
		return 0
	}
	if err := os.MkdirAll(outDir, 0o755); err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-report: %v\n", err)
		return 1
	}
	if err := writeAuditResults(outDir, reports); err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-report: %v\n", err)
		return 1
	}
	if err := writeAuditSummary(outDir, reports); err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-report: %v\n", err)
		return 1
	}
	return 0
}

// auditSectionNames are the headings for the eight checks.
var auditSectionNames = map[string]string{
	"A": "Inventory",
	"B": "Profile ↔ BSP",
	"C": "CS:S leftovers, teams, commands",
	"D": "Textures, models, sounds, lighting",
	"E": "Gameplay geometry",
	"F": "Engine limits and I/O integrity",
	"G": "Round flow",
	"H": "Plugin-side",
}

func writeAuditMapReport(outDir string, R *auditReport, d *jsonVal) {
	c := R.counts()
	lines := []string{
		fmt.Sprintf("# %s — static audit", R.Map),
		"",
		fmt.Sprintf("Status: **%s** · BLOCKER %d · MAJOR %d · MINOR %d", R.status(), c["BLOCKER"], c["MAJOR"], c["MINOR"]),
		"",
		fmt.Sprintf("Source: `tf/maps/%s` on the VPS (%s MB, BSP v%s). ", jS(d.member("bsp")),
			pyF0(jnum(d.member("bsp_size")).float()/1e6), jS(d.member("bsp_version"))) +
			"Read-only static analysis; tags: [STATIC-VERIFIED] = proven from files, [NEEDS-INGAME] = needs a playtest. " +
			"This report never calls a map clean: see *Unresolved* under each check.",
		"",
	}
	for _, check := range []string{"A", "B", "C", "D", "E", "F", "G", "H"} {
		lines = append(lines, fmt.Sprintf("## %s. %s", check, auditSectionNames[check]), "")
		fs := []auditFinding{}
		for _, f := range R.Findings {
			if f.Check == check {
				fs = append(fs, f)
			}
		}
		sort.SliceStable(fs, func(i, j int) bool {
			return auditSevOrder[fs[i].Severity] < auditSevOrder[fs[j].Severity]
		})
		if len(fs) > 0 {
			lines = append(lines, "| Sev | Finding | Evidence | Tag | Suggested fix |", "|---|---|---|---|---|")
			for _, f := range fs {
				ev := f.Evidence
				if len([]rune(ev)) > 600 {
					ev = truncate(ev, 600) + " … (full list in results.csv)"
				}
				lines = append(lines, fmt.Sprintf("| %s | %s | %s | [%s] | %s |",
					f.Severity, mdEsc(f.Title), mdEsc(ev), f.Confidence, mdEsc(f.Fix)))
			}
			lines = append(lines, "")
		} else {
			lines = append(lines, "No findings.", "")
		}
		if notes := R.Notes[check]; len(notes) > 0 {
			lines = append(lines, "Checked:", "")
			for _, n := range notes {
				lines = append(lines, "- "+mdEsc(n))
			}
			lines = append(lines, "")
		}
		if un := R.Unresolved[check]; len(un) > 0 {
			lines = append(lines, "Unresolved:", "")
			for _, n := range un {
				lines = append(lines, "- "+mdEsc(n))
			}
			lines = append(lines, "")
		}
	}
	_ = os.MkdirAll(outDir, 0o755)
	_ = os.WriteFile(filepath.Join(outDir, R.Map+".md"), []byte(strings.Join(lines, "\n")), 0o644)

	pt := []string{
		fmt.Sprintf("# %s — playtest checklist", R.Map),
		"",
		"Only what the static audit cannot prove. Tick in game.",
		"",
	}
	seen := map[string]bool{}
	for _, p := range R.Playtest {
		if seen[p] {
			continue
		}
		seen[p] = true
		pt = append(pt, "- [ ] "+p)
	}
	flagged := []auditFinding{}
	for _, f := range R.Findings {
		if f.Confidence == auditNI && (f.Severity == "BLOCKER" || f.Severity == "MAJOR") {
			flagged = append(flagged, f)
		}
	}
	if len(flagged) > 0 {
		pt = append(pt, "", "Confirm these flagged findings:", "")
		for _, f := range flagged {
			pt = append(pt, fmt.Sprintf("- [ ] %s: %s — %s", f.Severity, f.Title, truncate(f.Evidence, 160)))
		}
	}
	_ = os.WriteFile(filepath.Join(outDir, R.Map+"_playtest.md"), []byte(strings.Join(pt, "\n")+"\n"), 0o644)
}

// writeCSVRow writes one csv.DictWriter row: QUOTE_MINIMAL fields, CRLF.
func writeCSVRow(b *strings.Builder, fields []string) {
	for i, f := range fields {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(pyCSVField(f))
	}
	b.WriteString("\r\n")
}

func writeAuditResults(outDir string, reports []*auditReport) error {
	all := []auditFinding{}
	for _, R := range reports {
		all = append(all, R.Findings...)
	}
	sort.SliceStable(all, func(i, j int) bool {
		if all[i].Map != all[j].Map {
			return all[i].Map < all[j].Map
		}
		if all[i].Check != all[j].Check {
			return all[i].Check < all[j].Check
		}
		return auditSevOrder[all[i].Severity] < auditSevOrder[all[j].Severity]
	})
	var b strings.Builder
	writeCSVRow(&b, []string{"map", "check", "severity", "title", "evidence", "confidence", "fix"})
	for _, f := range all {
		writeCSVRow(&b, []string{f.Map, f.Check, f.Severity, f.Title, f.Evidence, f.Confidence, f.Fix})
	}
	return os.WriteFile(filepath.Join(outDir, "results.csv"), []byte(b.String()), 0o644)
}

func writeAuditSummary(outDir string, reports []*auditReport) error {
	tot := map[string]int{"BLOCKER": 0, "MAJOR": 0, "MINOR": 0}
	for _, R := range reports {
		for k, v := range R.counts() {
			tot[k] += v
		}
	}
	lines := []string{
		"# Redline ZE — ported map audit (static)",
		"",
		fmt.Sprintf("%d maps audited · BLOCKER %d · MAJOR %d · MINOR %d", len(reports), tot["BLOCKER"], tot["MAJOR"], tot["MINOR"]),
		"",
		"Generated by `tools/audit/run_audit.sh` (read-only; data from the VPS). PASS means no BLOCKER/MAJOR was found by " +
			"static checks — not that the map is clean: every report lists what stayed unresolved.",
		"",
		"| Map | Status | BLOCKER | MAJOR | MINOR | Report | Playtest |",
		"|---|---|---|---|---|---|---|",
	}
	order := append([]*auditReport{}, reports...)
	sort.SliceStable(order, func(i, j int) bool {
		si, sj := order[i].score(), order[j].score()
		if si != sj {
			return si > sj
		}
		return order[i].Map < order[j].Map
	})
	for _, R := range order {
		c := R.counts()
		lines = append(lines, fmt.Sprintf("| %s | %s | %d | %d | %d | [%s.md](%s.md) | [checklist](%s_playtest.md) |",
			R.Map, R.status(), c["BLOCKER"], c["MAJOR"], c["MINOR"], R.Map, R.Map, R.Map))
	}
	lines = append(lines, "", "## Top cross-map issues", "")

	type titleKey struct{ sev, title string }
	type titleAgg struct {
		count int
		maps  map[string]bool
	}
	agg := map[titleKey]*titleAgg{}
	keyOrder := []titleKey{}
	for _, R := range reports {
		for _, f := range R.Findings {
			k := titleKey{f.Severity, f.Title}
			if agg[k] == nil {
				agg[k] = &titleAgg{maps: map[string]bool{}}
				keyOrder = append(keyOrder, k)
			}
			agg[k].count++
			agg[k].maps[R.Map] = true
		}
	}
	sort.SliceStable(keyOrder, func(i, j int) bool {
		a, b := keyOrder[i], keyOrder[j]
		if auditSevOrder[a.sev] != auditSevOrder[b.sev] {
			return auditSevOrder[a.sev] < auditSevOrder[b.sev]
		}
		if len(agg[a].maps) != len(agg[b].maps) {
			return len(agg[a].maps) > len(agg[b].maps)
		}
		return agg[a].count > agg[b].count
	})
	lines = append(lines, "| Sev | Issue | Maps | Findings |", "|---|---|---|---|")
	for _, k := range firstN(keyOrder, 25) {
		lines = append(lines, fmt.Sprintf("| %s | %s | %d | %d |", k.sev, mdEsc(k.title), len(agg[k].maps), agg[k].count))
	}
	if notes, err := os.ReadFile(filepath.Join(outDir, "summary_notes.md")); err == nil {
		lines = append(lines, "", strings.TrimSpace(string(notes)))
	}
	return os.WriteFile(filepath.Join(outDir, "SUMMARY.md"), []byte(strings.Join(lines, "\n")+"\n"), 0o644)
}
