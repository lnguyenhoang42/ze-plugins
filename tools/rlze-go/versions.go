// versions.go - Go port of tools/check_versions.py.
//
// RLZE_VERSION in include/redline_ze.inc is the one source of truth:
//   - every rlze_*.sp plugin must use `version = RLZE_VERSION` in its myinfo,
//   - the README version badge must name the same version,
//   - CHANGELOG.md must have a `## v<version>` section.
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

// The Python regexes, translated one for one. (?m) is re.M, (?s) is re.S.
var (
	incVersionRE = regexp.MustCompile(`(?m)^\s*#define\s+RLZE_VERSION\s+"([^"]+)"`)
	myinfoRE     = regexp.MustCompile(`(?s)\bmyinfo\b.*?\{(.*?)\};`)
	myinfoVerRE  = regexp.MustCompile(`\bversion\s*=\s*([^,\n]+)`)
	badgeRE      = regexp.MustCompile(`badge/Release-v([0-9][^-)]*)-`)
)

// checkVersions mirrors check_versions.check(). It returns the same ERROR
// strings (without the "ERROR: " prefix). The error result is only for I/O
// problems, which Python reports as a traceback.
func checkVersions(repo string) ([]string, error) {
	scripting := filepath.Join(repo, "addons", "sourcemod", "scripting")

	inc, err := readFileString(filepath.Join(scripting, "include", "redline_ze.inc"))
	if err != nil {
		return nil, err
	}
	m := incVersionRE.FindStringSubmatch(inc)
	if m == nil {
		return []string{`redline_ze.inc: no #define RLZE_VERSION "x.y.z"`}, nil
	}
	version := m[1]

	var errs []string

	plugins, err := filepath.Glob(filepath.Join(scripting, "rlze_*.sp"))
	if err != nil {
		return nil, err
	}
	sort.Strings(plugins)
	if len(plugins) == 0 {
		errs = append(errs, "no rlze_*.sp plugins under "+scripting)
	}
	for _, sp := range plugins {
		base := filepath.Base(sp)
		src, err := readFileString(sp)
		if err != nil {
			return nil, err
		}
		mi := myinfoRE.FindStringSubmatch(src)
		if mi == nil {
			errs = append(errs, base+": no myinfo block")
			continue
		}
		mv := myinfoVerRE.FindStringSubmatch(mi[1])
		switch {
		case mv == nil:
			errs = append(errs, base+": myinfo has no version")
		case strings.TrimSpace(mv[1]) != "RLZE_VERSION":
			errs = append(errs, fmt.Sprintf("%s: myinfo version is %s, use RLZE_VERSION (%s)",
				base, strings.TrimSpace(mv[1]), version))
		}
	}

	readme, err := readFileString(filepath.Join(repo, "README.md"))
	if err != nil {
		return nil, err
	}
	if badge := badgeRE.FindStringSubmatch(readme); badge == nil {
		errs = append(errs, "README.md: no Release-vX.Y.Z version badge")
	} else if badge[1] != version {
		errs = append(errs, fmt.Sprintf("README.md: version badge says v%s, RLZE_VERSION is %s", badge[1], version))
	}

	changelog, err := readFileString(filepath.Join(repo, "CHANGELOG.md"))
	if err != nil {
		return nil, err
	}
	section := regexp.MustCompile(`(?m)^## v` + regexp.QuoteMeta(version) + `\s*$`)
	if !section.MatchString(changelog) {
		errs = append(errs, fmt.Sprintf("CHANGELOG.md: no '## v%s' section", version))
	}

	return errs, nil
}

func cmdCheckVersions(args []string) int {
	repo, err := os.Getwd()
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze: %v\n", err)
		return 2
	}
	for i := 0; i < len(args); i++ {
		switch {
		case args[i] == "-h" || args[i] == "--help":
			fmt.Print(usageText)
			return 0
		default:
			if v, n, ok := splitFlag(args, i, "--repo"); ok {
				repo = v
				i += n - 1
				continue
			}
			fmt.Fprintf(os.Stderr, "rlze check-versions: unexpected argument %q\n", args[i])
			return 2
		}
	}

	errs, err := checkVersions(repo)
	if err != nil {
		fmt.Fprintf(os.Stderr, "ERROR: %v\n", err)
		return 1
	}
	for _, e := range errs {
		fmt.Printf("ERROR: %s\n", e)
	}
	if len(errs) == 0 {
		fmt.Println("Versions consistent.")
		return 0
	}
	return 1
}
