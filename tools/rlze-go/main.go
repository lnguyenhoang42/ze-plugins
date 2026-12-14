// rlze - Go ports of the Redline ZE repository tools.
//
// The Python scripts stay in the tree as the reference implementations, and
// the parity tests compare their output with the Go commands.
//
// Build:  go build -o rlze .
// Test:   go test ./...
package main

import (
	"fmt"
	"os"
	"strings"
)

const usageText = `rlze - Redline ZE repository tooling

usage:
  rlze check-versions    [--repo PATH]
  rlze validate-profiles [--repo PATH] [profile.cfg ...]
  rlze port <input.bsp> [port options]
  rlze audit-missing <bsp> --tf2 <root> [--css-vpk path]
  rlze patch-entities <in.bsp> <patch.json> [-o OUT.bsp | --check]
  rlze audit-collect [options] <ported.bsp[=original.bsp> ...]
  rlze audit-report [--repo PATH] [--status MAP ...]
  rlze audit-run [--repo PATH] [--tf2 root] [--css-vpk path] [--fastdl tf-web-root] [--collect|--report] [maps...]

  check-versions      RLZE_VERSION vs every rlze_*.sp myinfo, the README badge
                      and the CHANGELOG heading   (port of tools/check_versions.py)
  validate-profiles   map profile keys, types and ranges
                                                  (port of tools/validate_profiles.py)
  port                binary CS:S -> TF2 ZE map porter
                                                  (port of tools/css2tf2_porter.py)
  audit-missing       list assets a ported map needs and no source provides
                                                  (port of tools/audit_missing.py)
  patch-entities      apply a reviewed JSON entity-lump patch
                                                  (port of tools/bsp_entity_patch.py)
  audit-collect       collect native audit JSON for one or more ported BSPs
  audit-report        rebuild audit Markdown, CSV and summary from raw JSON
  audit-run           collect and report local BSPs without Python

--repo defaults to the current directory. Exit codes match the Python scripts:
0 ok, 1 problems found, 2 usage error.
`

func main() {
	os.Exit(run(os.Args[1:]))
}

func run(args []string) int {
	if len(args) == 0 {
		fmt.Fprint(os.Stderr, usageText)
		return 2
	}
	switch args[0] {
	case "check-versions":
		return cmdCheckVersions(args[1:])
	case "validate-profiles":
		return cmdValidateProfiles(args[1:])
	case "port":
		return cmdPort(args[1:])
	case "audit-missing":
		return cmdAuditMissing(args[1:])
	case "patch-entities":
		return cmdPatchEntities(args[1:])
	case "audit-collect":
		return cmdAuditCollect(args[1:])
	case "audit-report":
		return cmdAuditReport(args[1:])
	case "audit-run":
		return cmdAuditRun(args[1:])
	case "-h", "--help", "help":
		fmt.Print(usageText)
		return 0
	default:
		fmt.Fprintf(os.Stderr, "rlze: unknown command %q\n\n%s", args[0], usageText)
		return 2
	}
}

// splitFlag takes "--name value" or "--name=value" starting at args[i] and
// reports the value and how many arguments were consumed.
func splitFlag(args []string, i int, name string) (value string, consumed int, ok bool) {
	a := args[i]
	if a == name {
		if i+1 >= len(args) {
			return "", 1, false
		}
		return args[i+1], 2, true
	}
	if strings.HasPrefix(a, name+"=") {
		return strings.TrimPrefix(a, name+"="), 1, true
	}
	return "", 0, false
}

func readFileString(path string) (string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	return string(b), nil
}
