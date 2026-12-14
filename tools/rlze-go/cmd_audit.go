package main

// cmd_audit.go - "audit-missing" subcommand, a port of tools/audit_missing.py.

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

var skySides = []string{"up", "dn", "lf", "rt", "ft", "bk"}

func skyFacePairs(ents []kvList) [][2]string {
	pairs := make([][2]string, 0, 12)
	for _, e := range ents {
		cls := strings.ToLower(getKV(e, "classname"))
		if cls != "env_sky" && cls != "worldspawn" {
			continue
		}
		if sky := getKV(e, "skyname"); sky != "" {
			for _, side := range skySides {
				pairs = append(pairs, [2]string{
					normAssetPath("materials/skybox/" + sky + side + ".vmt"),
					normAssetPath("materials/skybox/" + sky + "_hdr" + side + ".vmt"),
				})
			}
		}
	}
	return pairs
}

// missingMaterials reports materials no source provides. A skybox face is
// missing only when neither its LDR nor HDR material exists.
func missingMaterials(mats map[string]struct{}, have func(string) bool, skyPairs [][2]string) []string {
	skyPaths := map[string]struct{}{}
	for _, p := range skyPairs {
		skyPaths[p[0]] = struct{}{}
		skyPaths[p[1]] = struct{}{}
	}
	out := make([]string, 0, len(mats))
	for _, m := range sortedSet(mats) {
		m = normAssetPath(m)
		if !strings.HasSuffix(m, ".vmt") {
			m += ".vmt"
		}
		if _, isSky := skyPaths[m]; !isSky && !have(m) {
			out = append(out, m)
		}
	}

	seen := map[[2]string]struct{}{}
	uniq := make([][2]string, 0, len(skyPairs))
	for _, p := range skyPairs {
		if _, dup := seen[p]; dup {
			continue
		}
		seen[p] = struct{}{}
		uniq = append(uniq, p)
	}
	sort.Slice(uniq, func(i, j int) bool {
		if uniq[i][0] != uniq[j][0] {
			return uniq[i][0] < uniq[j][0]
		}
		return uniq[i][1] < uniq[j][1]
	})
	for _, p := range uniq {
		if !have(p[0]) && !have(p[1]) {
			out = append(out, p[0])
		}
	}
	return out
}

func usageAudit() string {
	return "usage: rlze audit-missing <bsp> --tf2 <tf2server root> [--css-vpk path]\n"
}

func cmdAuditMissing(args []string) int {
	var bspPath, tf2Root, cssVpk string
	var positional []string
	i := 0
	fail := func(msg string) int {
		fmt.Fprintf(os.Stderr, "rlze audit-missing: %s\n%s", msg, usageAudit())
		return 2
	}
	for i < len(args) {
		a := args[i]
		switch {
		case a == "--tf2" || strings.HasPrefix(a, "--tf2="):
			v, n, ok := splitFlag(args, i, "--tf2")
			if !ok {
				return fail("--tf2 needs a path")
			}
			tf2Root = v
			i += n
		case a == "--css-vpk" || strings.HasPrefix(a, "--css-vpk="):
			v, n, ok := splitFlag(args, i, "--css-vpk")
			if !ok {
				return fail("--css-vpk needs a path")
			}
			cssVpk = v
			i += n
		case strings.HasPrefix(a, "-"):
			return fail("unknown option " + a)
		default:
			positional = append(positional, a)
			i++
		}
	}
	if len(positional) != 1 || tf2Root == "" {
		return fail("expected a .bsp and --tf2")
	}
	bspPath = positional[0]

	bsp, err := parseBSPFile(bspPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-missing: %v\n", err)
		return 1
	}
	rawEnts, err := bsp.readLumpUncompressed(lumpEntities)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-missing: %v\n", err)
		return 1
	}
	ents := parseEntities(rawEnts)

	pakRaw, err := bsp.readLumpUncompressed(lumpPakfile)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-missing: %v\n", err)
		return 1
	}
	pak := map[string]struct{}{}
	if pe, err := readPak(pakRaw); err != nil {
		fmt.Printf("pak read failed: %v\n", err)
	} else {
		for _, n := range pe.order {
			pak[n] = struct{}{}
		}
	}

	// TF2 and HL2 VPK indexes.
	var dirs []string
	idx := map[string]struct{}{}
	globs := []string{filepath.Join(tf2Root, "tf"), filepath.Join(tf2Root, "hl2")}
	for _, d := range globs {
		matches, _ := filepath.Glob(filepath.Join(d, "*_dir.vpk"))
		sort.Strings(matches)
		dirs = append(dirs, matches...)
	}
	if len(dirs) > 0 {
		set, err := openVPKSet(dirs)
		if err != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-missing: %v\n", err)
			return 1
		}
		defer set.close()
		for _, p := range set.paths() {
			idx[p] = struct{}{}
		}
	}

	css := map[string]struct{}{}
	if cssVpk != "" {
		pak, err := openVPK(cssVpk)
		if err != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-missing: %v\n", err)
			return 1
		}
		defer pak.close()
		for _, p := range pak.paths() {
			css[p] = struct{}{}
		}
	}

	have := func(p string) bool {
		p = normAssetPath(p)
		if _, ok := pak[p]; ok {
			return true
		}
		if _, ok := idx[p]; ok {
			return true
		}
		return statFile(filepath.Join(tf2Root, "tf", filepath.FromSlash(p)))
	}

	entModels, entMats, _ := collectEntityAssets(ents)
	brushMats, err := bsp.extractBrushMaterials()
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-missing: %v\n", err)
		return 1
	}
	sprpModels, err := bsp.extractSprpModels()
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-missing: %v\n", err)
		return 1
	}
	mats := map[string]struct{}{}
	for m := range brushMats {
		mats[m] = struct{}{}
	}
	for m := range entMats {
		mats[m] = struct{}{}
	}
	models := map[string]struct{}{}
	for m := range sprpModels {
		models[m] = struct{}{}
	}
	for m := range entModels {
		models[m] = struct{}{}
	}

	type flagged struct {
		path  string
		inCSS bool
	}
	miss := map[string][]flagged{
		"materials":       {},
		"models":          {},
		"textures":        {},
		"model materials": {},
	}

	for _, m := range missingMaterials(mats, have, skyFacePairs(ents)) {
		_, inCSS := css[m]
		miss["materials"] = append(miss["materials"], flagged{m, inCSS})
	}
	for _, m := range sortedSet(models) {
		if !have(m) {
			_, inCSS := css[normAssetPath(m)]
			miss["models"] = append(miss["models"], flagged{m, inCSS})
		}
	}

	// Second pass: textures inside packed materials, materials from packed models.
	if pakZip, err := readPak(pakRaw); err == nil {
		names := map[string]string{}
		for _, n := range pakZip.order {
			names[n] = n
		}
		keys := make([]string, 0, len(names))
		for k := range names {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, nNorm := range keys {
			n := names[nNorm]
			if strings.HasSuffix(nNorm, ".vmt") {
				for _, dep := range sortedSet(parseVMTDependencies(pakZip.get(n))) {
					if !have(dep) {
						_, inCSS := css[normAssetPath(dep)]
						miss["textures"] = append(miss["textures"], flagged{nNorm + " -> " + dep, inCSS})
					}
				}
			} else if strings.HasSuffix(nNorm, ".mdl") {
				cands := parseMdlMaterials(pakZip.get(n))
				perTex := map[string][]string{}
				order := []string{}
				for _, c := range cands {
					base := c
					if i := strings.LastIndex(c, "/"); i >= 0 {
						base = c[i+1:]
					}
					if _, seen := perTex[base]; !seen {
						order = append(order, base)
					}
					perTex[base] = append(perTex[base], c)
				}
				for _, tex := range order {
					cs := perTex[tex]
					found := false
					inCSS := false
					for _, c := range cs {
						if have(c) {
							found = true
							break
						}
						if _, ok := css[normAssetPath(c)]; ok {
							inCSS = true
						}
					}
					if !found {
						miss["model materials"] = append(miss["model materials"],
							flagged{fmt.Sprintf("%s: %s (tried %d dirs)", nNorm, tex, len(cs)), inCSS})
					}
				}
			}
		}
	}

	for _, k := range []string{"materials", "models", "textures", "model materials"} {
		v := miss[k]
		fmt.Printf("== missing %s: %d\n", k, len(v))
		for _, f := range v {
			suffix := ""
			if f.inCSS {
				suffix = "   [in CS:S VPK but NOT packed]"
			}
			fmt.Printf("  %s%s\n", f.path, suffix)
		}
	}
	return 0
}
