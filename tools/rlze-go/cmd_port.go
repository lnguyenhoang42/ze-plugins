package main

// cmd_port.go - the "port" subcommand: a CLI-compatible port of
// tools/css2tf2_porter.py.

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

// pythonFloatStr renders a float like Python's str() for the CLI report:
// 0.72 -> "0.72", 1.0 -> "1.0", 2 -> "2.0".
func pythonFloatStr(f float64) string {
	s := strconv.FormatFloat(f, 'g', -1, 64)
	if !strings.ContainsAny(s, ".eE") {
		s += ".0"
	}
	return s
}

type portOptions struct {
	input       string
	output      string
	cssAssets   string
	cfgOut      string
	scale       float64
	zLift       float64
	noFallDmg   bool
	tf2Root     string
	allowServer []string
}

func usagePort() string {
	return `usage: rlze port <input.bsp> [-o OUT.bsp] [--css-assets PATH] [--cfg-out DIR]
                  [--scale N] [--z-lift N] [--no-fall-dmg] [--tf2-root DIR]
                  [--allow-servercmd VERB ...]
`
}

func parsePortArgs(args []string) (*portOptions, int) {
	o := &portOptions{scale: 0.72, zLift: 8.0}
	var positional []string
	i := 0
	fail := func(msg string) (*portOptions, int) {
		fmt.Fprintf(os.Stderr, "rlze port: %s\n%s", msg, usagePort())
		return nil, 2
	}
	for i < len(args) {
		a := args[i]
		switch {
		case a == "-o" || a == "--output-bsp" || strings.HasPrefix(a, "--output-bsp="):
			v, n, ok := splitFlag(args, i, "--output-bsp")
			if !ok && a == "-o" {
				if i+1 >= len(args) {
					return fail("-o needs a path")
				}
				v, n = args[i+1], 2
			} else if !ok {
				return fail("--output-bsp needs a path")
			}
			o.output = v
			i += n
		case a == "--css-assets" || strings.HasPrefix(a, "--css-assets="):
			v, n, ok := splitFlag(args, i, "--css-assets")
			if !ok {
				return fail("--css-assets needs a path")
			}
			o.cssAssets = v
			i += n
		case a == "--cfg-out" || strings.HasPrefix(a, "--cfg-out="):
			v, n, ok := splitFlag(args, i, "--cfg-out")
			if !ok {
				return fail("--cfg-out needs a directory")
			}
			o.cfgOut = v
			i += n
		case a == "--scale" || strings.HasPrefix(a, "--scale="):
			v, n, ok := splitFlag(args, i, "--scale")
			if !ok {
				return fail("--scale needs a number")
			}
			f, err := strconv.ParseFloat(v, 64)
			if err != nil {
				return fail("--scale: invalid float")
			}
			o.scale = f
			i += n
		case a == "--z-lift" || strings.HasPrefix(a, "--z-lift="):
			v, n, ok := splitFlag(args, i, "--z-lift")
			if !ok {
				return fail("--z-lift needs a number")
			}
			f, err := strconv.ParseFloat(v, 64)
			if err != nil {
				return fail("--z-lift: invalid float")
			}
			o.zLift = f
			i += n
		case a == "--no-fall-dmg":
			o.noFallDmg = true
			i++
		case a == "--tf2-root" || strings.HasPrefix(a, "--tf2-root="):
			v, n, ok := splitFlag(args, i, "--tf2-root")
			if !ok {
				return fail("--tf2-root needs a path")
			}
			o.tf2Root = v
			i += n
		case a == "--allow-servercmd" || strings.HasPrefix(a, "--allow-servercmd="):
			v, n, ok := splitFlag(args, i, "--allow-servercmd")
			if !ok {
				return fail("--allow-servercmd needs a verb")
			}
			o.allowServer = append(o.allowServer, v)
			i += n
		case strings.HasPrefix(a, "-"):
			return fail("unknown option " + a)
		default:
			positional = append(positional, a)
			i++
		}
	}
	if len(positional) != 1 {
		return fail("expected exactly one input .bsp")
	}
	o.input = positional[0]
	if o.output == "" {
		ext := filepath.Ext(o.input)
		o.output = strings.TrimSuffix(o.input, ext) + "_tf2" + ext
	}
	return o, 0
}

// cmdPort runs the porter and prints the same report as the Python.
func cmdPort(args []string) int {
	o, code := parsePortArgs(args)
	if o == nil {
		return code
	}
	return runPort(o)
}

func runPort(o *portOptions) int {
	scale := o.scale
	if scale <= 0 {
		scale = 0 // "disabled" in the Python: scale = args.scale if args.scale and args.scale > 0 else None
	}

	fmt.Printf("[*] Loading %s...\n", filepath.Base(o.input))
	bsp, err := parseBSPFile(o.input)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze port: %v\n", err)
		return 1
	}
	fmt.Printf("    BSP Version: v%d | Map Revision: %d\n", bsp.version, bsp.mapRevision)

	rawEnts, err := bsp.readLumpUncompressed(lumpEntities)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze port: %v\n", err)
		return 1
	}
	entities := parseEntities(rawEnts)
	entities, report := rewriteEntities(entities, o.zLift, scale, o.noFallDmg)
	sanitizeServerCommands(entities, report, o.allowServer)
	report.packedCfgs = listPackedCfgs(bsp.lumps[lumpPakfile].data)
	bsp.lumps[lumpEntities].data = serializeEntities(entities)

	css, err := openAssetSource(o.cssAssets)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze port: %v\n", err)
		return 1
	}
	tfVpks, hl2Vpks, closeVpks, err := loadShadowSources(o.tf2Root)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze port: %v\n", err)
		return 1
	}
	defer closeVpks()
	if err := packMissingAssets(bsp, entities, css, report, tfVpks, hl2Vpks,
		strings.TrimSuffix(filepath.Base(o.input), filepath.Ext(o.input)),
		strings.TrimSuffix(filepath.Base(o.output), filepath.Ext(o.output))); err != nil {
		fmt.Fprintf(os.Stderr, "rlze port: %v\n", err)
		return 1
	}

	if err := bsp.saveTo(o.output); err != nil {
		fmt.Fprintf(os.Stderr, "rlze port: %v\n", err)
		return 1
	}
	cfgDir := o.cfgOut
	if cfgDir == "" {
		cfgDir = filepath.Dir(o.output)
	}
	if err := os.MkdirAll(cfgDir, 0o755); err != nil {
		fmt.Fprintf(os.Stderr, "rlze port: %v\n", err)
		return 1
	}
	cfgName := strings.TrimSuffix(filepath.Base(o.output), filepath.Ext(o.output)) + ".cfg"
	cfgPath := filepath.Join(cfgDir, cfgName)
	cfgText := generateMapProfile(strings.TrimSuffix(filepath.Base(o.output), filepath.Ext(o.output)), report, scale)
	if err := os.WriteFile(cfgPath, []byte(cfgText), 0o644); err != nil {
		fmt.Fprintf(os.Stderr, "rlze port: %v\n", err)
		return 1
	}

	tierLabel := "TIER 1 (Pure Run / Hold / Boss)"
	if len(report.materiaItems) > 0 {
		tierLabel = "TIER 2 (Materia / Weapon Logic Detected)"
	}
	scaleShown := "1.0"
	if scale != 0 {
		scaleShown = pythonFloatStr(scale)
	}

	fmt.Printf("\n[+] Port Complete -> %s\n", o.output)
	fmt.Printf("    Classification        : %s\n", tierLabel)
	fmt.Printf("    Spawns (BLU / RED)    : %d / %d\n", report.bluSpawns, report.redSpawns)
	fmt.Printf("    Team Filters Ported   : %d\n", report.teamFiltersPorted)
	fmt.Printf("    Round-Win I/Os Ported : %d (Finale Nuke Hurts: %d)\n", report.roundWinIOsPorted, report.nukeHurtsFound)
	fmt.Printf("    Player Scale Active   : %s (logic_timer + %d spawn zones)\n", scaleShown, report.scaleTriggers)
	fmt.Printf("    Stripped CS:S Ents    : %d\n", report.strippedEntities)
	fmt.Printf("    Packed CS:S Assets    : %d (+%d HDR cubemap aliases)\n", report.packedFiles, report.hdrCubemapAliases)
	fmt.Printf("    HL2 Assets Kept       : %d (TF2 has a different file of the same name)\n", report.unshadowedFiles)
	fmt.Printf("    Map-Named Pak Files   : %d renamed/copied to %s\n", report.renamedMapFiles,
		strings.TrimSuffix(filepath.Base(o.output), filepath.Ext(o.output)))
	fmt.Printf("    Redline MapProfile    : %s\n", cfgPath)
	fmt.Printf("    Setup Time Estimate   : %ds (from: %s)\n", report.estimatedSetupTime, report.setupSource)
	fmt.Printf("    Server Commands       : %d kept, %d mp_roundtime -> roundtime_new, %d CS:S-only dropped, %d BLOCKED\n",
		report.servercmdKept, report.servercmdTranslated, report.servercmdInert, len(report.servercmdBlocked))

	if len(report.servercmdBlocked) > 0 {
		fmt.Print("\n[!] point_servercommand statements REMOVED (not on the allowlist) - review before re-allowing:\n")
		blocked := append([]string(nil), report.servercmdBlocked...)
		sort.Strings(blocked)
		last := ""
		for i, stmt := range blocked {
			if i > 0 && stmt == last {
				continue
			}
			last = stmt
			fmt.Printf("    - %s\n", stmt)
		}
	}
	if len(report.packedCfgs) > 0 {
		fmt.Print("\n[!] Map packs its own .cfg files (anything that execs them runs them as server config):\n")
		for _, name := range report.packedCfgs {
			fmt.Printf("    - %s\n", name)
		}
	}
	if len(report.items) > 0 {
		nAb := 0
		nTpl := 0
		for _, it := range report.items {
			if it.typ == "ability" {
				nAb++
			}
			if it.templated {
				nTpl++
			}
		}
		fmt.Printf("    Map Items Translated  : %d (%d ability, %d gun-only, %d templated/unsupported)\n",
			len(report.items), nAb, len(report.items)-nAb, nTpl)
	}
	if len(report.materiaItems) > 0 {
		fmt.Print("\n[!] Special Weapon / Materia Entities Detected:\n")
		for _, it := range report.materiaItems {
			fmt.Printf("    - %s ('%s') | children=%s | templated=%s\n",
				it.classname, it.targetname, it.children, it.templated)
		}
	}
	return 0
}
