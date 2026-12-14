package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type auditEntityKV [2]string

type auditCollectOptions struct {
	tf2Root   string
	cssVpk    string
	fastdl    string
	noBz2Hash bool
	maps      []string
}

func usageAuditCollect() string {
	return "usage: rlze audit-collect --tf2 <tf2server root> [--css-vpk path] [--fastdl tf-web-root] [--no-bz2-hash] <ported.bsp[=original.bsp] ...>\n"
}

func cmdAuditCollect(args []string) int {
	o := auditCollectOptions{}
	var positional []string
	fail := func(msg string) int {
		fmt.Fprintf(os.Stderr, "rlze audit-collect: %s\n%s", msg, usageAuditCollect())
		return 2
	}
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a == "--tf2" || strings.HasPrefix(a, "--tf2="):
			v, n, ok := splitFlag(args, i, "--tf2")
			if !ok {
				return fail("--tf2 needs a path")
			}
			o.tf2Root = v
			i += n - 1
		case a == "--css-vpk" || strings.HasPrefix(a, "--css-vpk="):
			v, n, ok := splitFlag(args, i, "--css-vpk")
			if !ok {
				return fail("--css-vpk needs a path")
			}
			o.cssVpk = v
			i += n - 1
		case a == "--fastdl" || strings.HasPrefix(a, "--fastdl="):
			v, n, ok := splitFlag(args, i, "--fastdl")
			if !ok {
				return fail("--fastdl needs a path")
			}
			o.fastdl = v
			i += n - 1
		case a == "--no-bz2-hash":
			o.noBz2Hash = true
		case strings.HasPrefix(a, "-"):
			return fail("unknown option " + a)
		default:
			positional = append(positional, a)
		}
	}
	if len(positional) == 0 {
		return fail("expected at least one ported BSP")
	}
	o.maps = positional

	for _, spec := range o.maps {
		ported, original, _ := strings.Cut(spec, "=")
		out, err := collectAuditMap(ported, original, o)
		if err != nil {
			out = map[string]any{"map": strings.TrimSuffix(filepath.Base(ported), filepath.Ext(ported)), "bsp": filepath.Base(ported), "fatal": err.Error()}
		}
		enc, err := json.Marshal(out)
		if err != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-collect: %v\n", err)
			return 1
		}
		fmt.Println(string(enc))
	}
	return 0
}

func collectAuditMap(ported, original string, o auditCollectOptions) (map[string]any, error) {
	name := strings.TrimSuffix(filepath.Base(ported), filepath.Ext(ported))
	out := map[string]any{"map": name, "bsp": filepath.Base(ported)}
	bsp, err := parseBSPFile(ported)
	if err != nil {
		return nil, fmt.Errorf("BSP parse failed: %w", err)
	}
	st, err := os.Stat(ported)
	if err != nil {
		return nil, err
	}
	out["bsp_size"] = st.Size()
	out["bsp_mtime"] = float64(st.ModTime().Unix())
	out["bsp_version"] = bsp.version
	out["map_revision"] = bsp.mapRevision

	lumpSizes := map[string]int{}
	for i, l := range bsp.lumps {
		if len(l.data) > 0 {
			lumpSizes[fmt.Sprintf("%d", i)] = len(l.data)
		}
	}
	out["lump_sizes"] = lumpSizes

	rawEnts, err := bsp.readLumpUncompressed(lumpEntities)
	if err != nil {
		return nil, fmt.Errorf("entity lump parse failed: %w", err)
	}
	ents := parseEntities(rawEnts)
	entityJSON := make([][]auditEntityKV, 0, len(ents))
	for _, ent := range ents {
		row := make([]auditEntityKV, 0, len(ent))
		for _, kv := range ent {
			row = append(row, auditEntityKV{kv.Key, kv.Val})
		}
		entityJSON = append(entityJSON, row)
	}
	out["entities"] = entityJSON

	lighting := map[string]any{}
	for _, x := range []struct {
		name string
		idx  int
	}{
		{"ldr", 8}, {"hdr", 53}, {"worldlights_ldr", 15}, {"worldlights_hdr", 54},
		{"cubemaps", 42}, {"overlays", 45},
	} {
		raw, e := bsp.readLumpUncompressed(x.idx)
		if e != nil {
			raw = nil
		}
		n := len(raw)
		if x.name == "worldlights_ldr" || x.name == "worldlights_hdr" {
			n /= 88
		} else if x.name == "cubemaps" {
			n /= 16
		} else if x.name == "overlays" {
			n /= 352
		}
		lighting[x.name] = n
	}
	out["lighting"] = lighting

	pakRaw := bsp.lumps[lumpPakfile].data
	pakNames := []string{}
	pakBytes := len(pakRaw)
	pakMap, pakErr := readPak(pakRaw)
	if pakErr == nil {
		pakNames = append(pakNames, pakMap.order...)
	} else {
		out["pak_error"] = pakErr.Error()
	}
	sort.Strings(pakNames)
	out["pak_count"] = len(pakNames)
	out["pak_bytes"] = pakBytes
	out["pak_dirs"] = uniquePakDirs(pakNames)
	out["pak_named"] = filterPakNamed(pakNames)

	missing := collectBasicMissing(ents, bsp, pakMap, o.tf2Root)
	out["missing"] = missing
	out["texdata_count"] = 0
	out["model_count"] = len(uniqueEntityAndSprpModels(ents, bsp))
	out["static_prop_count"] = 0
	out["sounds_checked"] = 0
	out["particles_checked"] = 0
	out["shader_bad"] = []any{}
	out["no_surfaceprop"] = []any{}
	out["materials_checked"] = 0
	out["pak_cfgs"] = map[string]string{}
	out["sky"] = map[string]any{}
	out["skyname"] = ""

	if o.fastdl != "" {
		bz := filepath.Join(o.fastdl, "maps", filepath.Base(ported)+".bz2")
		fd := map[string]any{"exists": false}
		if info, e := os.Stat(bz); e == nil {
			fd["exists"] = true
			fd["mtime"] = float64(info.ModTime().Unix())
			fd["older_than_bsp"] = info.ModTime().Before(st.ModTime())
		}
		out["fastdl"] = fd
	}

	if original != "" {
		op := filepath.Clean(original)
		if info, e := os.Stat(op); e == nil {
			origMap, parseErr := parseBSPFile(op)
			origOut := map[string]any{"bsp": filepath.Base(op), "bsp_size": info.Size()}
			if parseErr == nil {
				raw, re := origMap.readLumpUncompressed(lumpEntities)
				if re == nil {
					oents := parseEntities(raw)
					origEntityJSON := make([][]auditEntityKV, 0, len(oents))
					for _, ent := range oents {
						row := make([]auditEntityKV, 0, len(ent))
						for _, kv := range ent {
							row = append(row, auditEntityKV{kv.Key, kv.Val})
						}
						origEntityJSON = append(origEntityJSON, row)
					}
					origOut["entities"] = origEntityJSON
				}
			} else {
				origOut["error"] = parseErr.Error()
			}
			out["orig"] = origOut
		} else {
			out["orig"] = map[string]any{"bsp": filepath.Base(op), "error": "not found"}
		}
	}

	out["content_index"] = map[string]any{}
	return out, nil
}

func uniquePakDirs(names []string) []string {
	set := map[string]struct{}{}
	for _, p := range names {
		p = normAssetPath(p)
		if strings.HasPrefix(p, "materials/maps/") {
			parts := strings.Split(p, "/")
			if len(parts) >= 3 {
				set[strings.Join(parts[:3], "/")] = struct{}{}
			}
		}
	}
	out := make([]string, 0, len(set))
	for v := range set {
		out = append(out, v)
	}
	sort.Strings(out)
	return out
}

func filterPakNamed(names []string) []string {
	out := []string{}
	for _, p := range names {
		p = normAssetPath(p)
		if strings.HasPrefix(p, "scripts/soundscapes_") ||
			strings.HasPrefix(p, "maps/") && strings.HasSuffix(p, "_particles.txt") ||
			strings.HasPrefix(p, "particles/") {
			out = append(out, p)
		}
	}
	sort.Strings(out)
	return out
}

type auditMissing struct {
	Kind  string `json:"kind"`
	Asset string `json:"asset"`
	Ref   string `json:"ref"`
	InCSS bool   `json:"in_css"`
	Note  string `json:"note"`
}

func collectBasicMissing(ents []kvList, bsp *bspFile, pak *pakEntries, tf2Root string) []auditMissing {
	have := map[string]struct{}{}
	if pak != nil {
		for _, p := range pak.order {
			have[normAssetPath(p)] = struct{}{}
		}
	}
	if tf2Root != "" {
		dirs := []string{}
		for _, sub := range []string{"tf", "hl2"} {
			matches, _ := filepath.Glob(filepath.Join(tf2Root, sub, "*_dir.vpk"))
			sort.Strings(matches)
			dirs = append(dirs, matches...)
		}
		if len(dirs) > 0 {
			set, err := openVPKSet(dirs)
			if err == nil {
				defer set.close()
				for _, p := range set.paths() {
					have[normAssetPath(p)] = struct{}{}
				}
			}
		}
		base := filepath.Join(tf2Root, "tf")
		_ = filepath.Walk(base, func(path string, info os.FileInfo, err error) error {
			if err == nil && info != nil && !info.IsDir() {
				rel, relErr := filepath.Rel(base, path)
				if relErr == nil {
					have[normAssetPath(filepath.ToSlash(rel))] = struct{}{}
				}
			}
			return nil
		})
	}
	brush, _ := bsp.extractBrushMaterials()
	entModels, entMats, _ := collectEntityAssets(ents)
	sprp, _ := bsp.extractSprpModels()
	mats := map[string]struct{}{}
	for p := range brush {
		mats[normAssetPath(p)] = struct{}{}
	}
	for p := range entMats {
		mats[normAssetPath(p)] = struct{}{}
	}
	models := map[string]struct{}{}
	for p := range entModels {
		models[normAssetPath(p)] = struct{}{}
	}
	for p := range sprp {
		models[normAssetPath(p)] = struct{}{}
	}
	out := []auditMissing{}
	for p := range mats {
		if !strings.HasSuffix(p, ".vmt") {
			p += ".vmt"
		}
		if _, ok := have[p]; !ok {
			out = append(out, auditMissing{Kind: "material", Asset: p, Ref: "world/entity", InCSS: false})
		}
	}
	for p := range models {
		if _, ok := have[p]; !ok {
			out = append(out, auditMissing{Kind: "model", Asset: p, Ref: "entity/static prop", InCSS: false})
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Kind != out[j].Kind {
			return out[i].Kind < out[j].Kind
		}
		return out[i].Asset < out[j].Asset
	})
	return out
}

func uniqueEntityAndSprpModels(ents []kvList, bsp *bspFile) []string {
	set := map[string]struct{}{}
	em, _, _ := collectEntityAssets(ents)
	sm, _ := bsp.extractSprpModels()
	for p := range em {
		set[normAssetPath(p)] = struct{}{}
	}
	for p := range sm {
		set[normAssetPath(p)] = struct{}{}
	}
	out := make([]string, 0, len(set))
	for p := range set {
		out = append(out, p)
	}
	sort.Strings(out)
	return out
}
