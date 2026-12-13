// rlze - Go port of the Redline ZE repository tooling (proof of concept).
//
// Only the two CI checks are ported: check_versions.py and validate_profiles.py.
// The Python scripts stay in the tree as the reference implementation, and
// parity_test.go runs both and diffs the output byte for byte.
//
// Build:  go build -o rlze .
// Test:   go test ./...
package main

import (
	"fmt"
	"os"
	"strings"
)

const usageText = `rlze - Redline ZE repository tooling (Go proof of concept)

usage:
  rlze check-versions    [--repo PATH]
  rlze validate-profiles [--repo PATH] [profile.cfg ...]

  check-versions      RLZE_VERSION vs every rlze_*.sp myinfo, the README badge
                      and the CHANGELOG heading   (port of tools/check_versions.py)
  validate-profiles   map profile keys, types and ranges
                                                  (port of tools/validate_profiles.py)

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
