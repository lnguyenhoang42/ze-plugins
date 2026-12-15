package main

import (
	"compress/bzip2"
	"crypto/md5"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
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

	index, err := buildAuditIndex(o)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-collect: %v\n", err)
		return 1
	}
	defer index.close()

	for _, spec := range o.maps {
		fmt.Println(marshalPy(collectAuditDocumentBySpec(index, spec, o)))
	}
	return 0
}

// collectAuditDocumentBySpec splits a "ported.bsp[=original.bsp]" spec and
// collects that map.
func collectAuditDocumentBySpec(x *auditIndex, spec string, o auditCollectOptions) jObject {
	ported, original, _ := strings.Cut(spec, "=")
	return collectAuditDocument(x, ported, original, o)
}

// auditMissingFinding is one row of the "missing" list.
type auditMissingFinding struct {
	kind, asset, ref, note string
	inCSS                  bool
}

// collectAuditDocument reproduces one map's JSON object from bsp_extract.py,
// keys in the same order and values formatted the same way, so the file the
// report reads is byte-identical whichever implementation produced it.
func collectAuditDocument(x *auditIndex, ported, original string, o auditCollectOptions) jObject {
	name := strings.TrimSuffix(filepath.Base(ported), filepath.Ext(ported))
	var p []any
	add := func(k string, v any) { p = append(p, k, v) }
	add("map", name)
	add("bsp", filepath.Base(ported))

	bsp, err := parseBSPFile(ported)
	if err != nil {
		add("fatal", "BSP parse failed: "+err.Error())
		return jObject{pairs: p}
	}
	st, err := os.Stat(ported)
	if err != nil {
		add("fatal", "BSP parse failed: "+err.Error())
		return jObject{pairs: p}
	}
	add("bsp_size", st.Size())
	add("bsp_mtime", pyMtime(st))
	add("bsp_version", int64(bsp.version))
	add("map_revision", int64(bsp.mapRevision))

	lumpPairs := make([]any, 0, headerLumps)
	for i := 0; i < headerLumps; i++ {
		if bsp.lumps[i].fileLen != 0 {
			lumpPairs = append(lumpPairs, strconv.Itoa(i), int64(bsp.lumps[i].fileLen))
		}
	}
	add("lump_sizes", jObject{pairs: lumpPairs})

	rawEnts, err := bsp.readLumpUncompressed(lumpEntities)
	if err != nil {
		add("fatal", "entity lump parse failed: "+err.Error())
		return jObject{pairs: p}
	}
	ents := parseEntities(rawEnts)
	add("entities", auditEntityArray(ents))

	add("lighting", obj(
		"ldr", len(mustLump(bsp, 8)),
		"hdr", len(mustLump(bsp, 53)),
		"worldlights_ldr", len(mustLump(bsp, 15))/88,
		"worldlights_hdr", len(mustLump(bsp, 54))/88,
		"cubemaps", len(mustLump(bsp, 42))/16,
		"overlays", len(mustLump(bsp, 45))/352,
	))

	// ---- pakfile
	pak, pakErr := readPak(bsp.lumps[lumpPakfile].data)
	if pakErr != nil {
		add("pak_error", pakErr.Error())
		pak = newPakEntries()
	}
	add("pak_count", len(pak.order))
	add("pak_bytes", int64(bsp.lumps[lumpPakfile].fileLen))
	add("pak_dirs", auditPakDirs(pak.order))
	add("pak_named", auditPakNamed(pak.order))

	// Soundscript names the map ships override the stock ones.
	pakSS := map[string]struct{}{}
	pakScapes := map[string]struct{}{}
	var pakPCF [][]byte
	for _, pth := range pak.order {
		if strings.HasPrefix(pth, "scripts/") && strings.HasSuffix(pth, ".txt") {
			data := pak.get(pth)
			if data == nil {
				continue
			}
			if strings.Contains(pth, "soundscape") {
				for k := range parseSoundscriptNames(data) {
					pakScapes[k] = struct{}{}
				}
			} else {
				for k := range parseSoundscriptNames(data) {
					pakSS[k] = struct{}{}
				}
			}
		}
		if strings.HasSuffix(pth, ".pcf") {
			if data := pak.get(pth); data != nil {
				pakPCF = append(pakPCF, auditLowerBytes(data))
			}
		}
	}

	var missing []auditMissingFinding
	miss := func(kind, asset, ref, note string) {
		missing = append(missing, auditMissingFinding{kind, asset, ref, note, x.inCSS(asset)})
	}

	// ---- materials
	brushSet, _ := bsp.extractBrushMaterials()
	brushMats := sortedSet(brushSet)
	add("texdata_count", len(brushMats))
	ladder := []string{}
	for _, m := range brushMats {
		if strings.Contains(m, "ladder") {
			ladder = append(ladder, m)
		}
	}
	add("texdata_ladder", ladder)

	cfgPairs := []any{}
	for _, pth := range pak.order {
		if !strings.HasSuffix(pth, ".cfg") {
			continue
		}
		txt := latin1(pak.get(pth))
		if len(txt) > 6000 {
			txt = txt[:6000]
		}
		cfgPairs = append(cfgPairs, pth, txt)
	}
	add("pak_cfgs", jObject{pairs: cfgPairs})

	type queueItem struct{ vmt, ref string }
	queue := make([]queueItem, 0, 256)
	for _, m := range brushMats {
		queue = append(queue, queueItem{m, "world surface (texdata)"})
	}

	sky := ""
	for i, e := range ents {
		cls := strings.ToLower(getKV(e, "classname"))
		tn := getKV(e, "targetname")
		desc := fmt.Sprintf("%s#%d", cls, i)
		if tn != "" {
			desc += " '" + tn + "'"
		}
		if m := getKV(e, "model"); m != "" && !strings.HasPrefix(m, "*") {
			ml := strings.ToLower(m)
			if strings.HasSuffix(ml, ".vmt") || strings.HasSuffix(ml, ".spr") {
				queue = append(queue, queueItem{auditMatFromModelKey(m), desc})
			}
		}
		for _, kv := range e {
			kl := strings.ToLower(kv.Key)
			vl := strings.ToLower(strings.TrimSpace(kv.Val))
			if _, isMat := auditMaterialKeys[kl]; isMat && vl != "" && !strings.HasPrefix(vl, "!") && !auditAllDigits(vl) {
				queue = append(queue, queueItem{auditMatFromModelKey(kv.Val), desc + " [" + kv.Key + "]"})
			} else if kl == "skyname" && kv.Val != "" {
				sky = kv.Val
			} else if (strings.HasPrefix(kl, "on") || kl == "command") && strings.Contains(vl, "r_screenoverlay") {
				if m := auditScreenOverlayRe.FindStringSubmatch(kv.Val); m != nil {
					low := strings.ToLower(m[1])
					if low != "0" && low != "off" && low != `""` {
						queue = append(queue, queueItem{auditVMTPath(m[1]), desc + " [r_screenoverlay]"})
					}
				}
			}
		}
	}
	add("skyname", sky)

	skyPairs := []any{}
	for _, side := range []string{"up", "dn", "lf", "rt", "ft", "bk"} {
		ldr := auditVMTPath("skybox/" + sky + side)
		hdr := auditVMTPath("skybox/" + sky + "_hdr" + side)
		skyPairs = append(skyPairs, side, obj(
			"ldr", auditWhereOrNull(x.where(ldr, pak)),
			"hdr", auditWhereOrNull(x.where(hdr, pak)),
		))
		for _, v := range []string{ldr, hdr} {
			if x.where(v, pak) == "pak" {
				queue = append(queue, queueItem{v, "skybox face " + side})
			}
		}
	}
	add("sky", jObject{pairs: skyPairs})

	visited := map[string]struct{}{}
	shaderBad := []any{}
	noSurfProp := []string{}
	vmtCount := 0
	for len(queue) > 0 {
		item := queue[len(queue)-1]
		queue = queue[:len(queue)-1]
		vmt := normAssetPath(item.vmt)
		if _, done := visited[vmt]; done {
			continue
		}
		visited[vmt] = struct{}{}
		src := x.where(vmt, pak)
		if src == "" {
			miss("material", vmt, item.ref, "")
			continue
		}
		if src != "pak" {
			continue
		}
		vmtCount++
		shader, keys := parseVMTOrdered(pak.get(vmt))
		lowShader := strings.ToLower(shader)
		if _, ok := auditValidShaders[lowShader]; !ok {
			shaderBad = append(shaderBad, jArray{vmt, shader})
		}
		_, hasSurf := kvLookup(keys, "$surfaceprop")
		_, hasInclude := kvLookup(keys, "include")
		if (lowShader == "lightmappedgeneric" || lowShader == "worldvertextransition") && !hasSurf && !hasInclude {
			noSurfProp = append(noSurfProp, vmt)
		}
		for _, kv := range keys {
			v := kv.Val
			if v == "" || auditNoTexValue(v) {
				continue
			}
			if _, isVMT := auditVMTKeys[kv.Key]; isVMT {
				queue = append(queue, queueItem{auditVMTPath(v), vmt + " [" + kv.Key + "]"})
			} else if _, isTex := auditTexKeys[kv.Key]; isTex {
				if kv.Key == "$envmap" && strings.ToLower(v) == "env_cubemap" {
					continue
				}
				t := auditTexPath(v)
				if x.where(t, pak) == "" {
					miss("texture", t, vmt+" ["+kv.Key+"]", "")
				}
			}
		}
	}
	add("vmt_in_pak_checked", vmtCount)
	add("shader_bad", shaderBad)
	add("no_surfaceprop", noSurfProp)
	add("materials_checked", len(visited))

	// ---- models
	sprpVersion, spNames, spProps, sprpErr := bsp.auditStaticProps()
	if sprpErr != nil {
		add("sprp_error", "static prop lump unreadable: "+sprpErr.Error())
		sprpVersion, spNames, spProps = -1, nil, nil
	}
	if sprpVersion >= 0 {
		add("sprp_version", sprpVersion)
	} else {
		add("sprp_version", nil)
	}
	add("static_prop_count", len(spProps))
	add("static_prop_models", len(spNames))

	solidByModel := map[string]map[int]struct{}{}
	skinsByModel := map[string]map[int]struct{}{}
	for _, sp := range spProps {
		if sp.propType < 0 || sp.propType >= len(spNames) {
			continue
		}
		m := spNames[sp.propType]
		if solidByModel[m] == nil {
			solidByModel[m] = map[int]struct{}{}
		}
		solidByModel[m][sp.solid] = struct{}{}
		if skinsByModel[m] == nil {
			skinsByModel[m] = map[int]struct{}{}
		}
		skinsByModel[m][sp.skin] = struct{}{}
	}

	models := map[string][]string{}
	for _, m := range spNames {
		models[m] = append(models[m], "prop_static")
	}
	for i, e := range ents {
		cls := strings.ToLower(getKV(e, "classname"))
		for _, kv := range e {
			if !strings.HasSuffix(strings.ToLower(strings.TrimSpace(kv.Val)), ".mdl") {
				continue
			}
			skip := false
			for _, prefix := range []string{"info_", "logic_", "path_", "keyframe_", "game_", "filter_"} {
				if strings.HasPrefix(cls, prefix) {
					skip = true
					break
				}
			}
			if skip {
				continue
			}
			mdl := normAssetPath(kv.Val)
			skin := 0
			if s := getKVDefault(e, "skin", "0"); s != "" && auditSignedDigits(s) {
				if n, err := strconv.Atoi(s); err == nil {
					skin = n
				}
			}
			if skinsByModel[mdl] == nil {
				skinsByModel[mdl] = map[int]struct{}{}
			}
			skinsByModel[mdl][skin] = struct{}{}
			tn := getKV(e, "targetname")
			ref := fmt.Sprintf("%s#%d", cls, i)
			if tn != "" {
				ref += " '" + tn + "'"
			}
			if strings.ToLower(kv.Key) != "model" {
				ref += " [" + kv.Key + "]"
			}
			models[mdl] = append(models[mdl], ref)
		}
	}
	add("model_count", len(models))

	physClasses := []string{"prop_physics", "prop_physics_multiplayer", "prop_physics_override", "prop_ragdoll", "func_physbox"}
	mdlNames := make([]string, 0, len(models))
	for m := range models {
		mdlNames = append(mdlNames, m)
	}
	sort.Strings(mdlNames)
	for _, mdl := range mdlNames {
		refs := models[mdl]
		uniq := map[string]struct{}{}
		for _, r := range refs {
			uniq[r] = struct{}{}
		}
		refList := make([]string, 0, len(uniq))
		for r := range uniq {
			refList = append(refList, r)
		}
		sort.Strings(refList)
		ref := strings.Join(refList[:minInt(3, len(refList))], ", ")
		if len(refList) > 3 {
			ref += fmt.Sprintf(" (+%d more)", len(refList)-3)
		}

		src := x.where(mdl, pak)
		if src == "" {
			miss("model", mdl, ref, "")
			continue
		}
		stem := strings.TrimSuffix(mdl, ".mdl")
		for _, ext := range []string{".vvd", ".dx90.vtx"} {
			if x.where(stem+ext, pak) == "" {
				miss("model_part", stem+ext, ref, "")
			}
		}
		needsPHY := false
		for _, r := range refs {
			for _, c := range physClasses {
				if strings.HasPrefix(r, c) {
					needsPHY = true
					break
				}
			}
			if needsPHY {
				break
			}
		}
		if _, solid6 := solidByModel[mdl][6]; solid6 {
			needsPHY = true
		}
		if needsPHY && x.where(stem+".phy", pak) == "" {
			miss("model_phy", stem+".phy", ref, "prop_physics/solid static prop without collision model")
		}
		if src != "pak" {
			continue
		}
		data := pak.get(mdl)
		cands := parseMdlMaterials(data)
		per := map[string][]string{}
		perOrder := []string{}
		for _, c := range cands {
			base := c
			if i := strings.LastIndexByte(base, '/'); i >= 0 {
				base = base[i+1:]
			}
			if _, seen := per[base]; !seen {
				perOrder = append(perOrder, base)
			}
			per[base] = append(per[base], c)
		}
		skins := skinsByModel[mdl]
		if skins == nil {
			skins = map[int]struct{}{0: {}}
		}
		used := usedTextures(data, skins)
		for _, tex := range perOrder {
			cs := per[tex]
			if used != nil {
				if _, ok := used[strings.TrimSuffix(tex, ".vmt")]; !ok {
					continue
				}
			}
			found := make([]string, 0, len(cs))
			for _, c := range cs {
				if x.where(c, pak) != "" {
					found = append(found, c)
				}
			}
			if len(found) == 0 {
				miss("model_material", cs[0], fmt.Sprintf("%s (%d $cdmaterials dirs tried)", mdl, len(cs)), "")
				continue
			}
			for _, c := range found {
				if _, done := visited[c]; done {
					continue
				}
				visited[c] = struct{}{}
				if x.where(c, pak) != "pak" {
					continue
				}
				_, keys := parseVMTOrdered(pak.get(normAssetPath(c)))
				for _, kv := range keys {
					if _, isTex := auditTexKeys[kv.Key]; !isTex || kv.Val == "" || auditNoTexValue(kv.Val) {
						continue
					}
					t := auditTexPath(kv.Val)
					if x.where(t, pak) == "" {
						miss("texture", t, c+" ["+kv.Key+"] (model "+mdl+")", "")
					}
				}
			}
		}
	}

	// ---- sounds
	sndChecked := 0
	for _, ref := range auditSoundRefs(ents) {
		path, src := x.resolveSound(ref.value, pak, pakSS)
		if path == "" {
			continue
		}
		sndChecked++
		switch src {
		case "":
			miss("sound", path, ref.desc+" ["+ref.key+"]", "")
		case "unresolved":
			miss("sound_unresolved", path, ref.desc+" ["+ref.key+"]", "soundscript list unavailable")
		}
	}
	for i, e := range ents {
		cls := strings.ToLower(getKV(e, "classname"))
		if cls != "env_soundscape" && cls != "env_soundscape_triggerable" && cls != "env_soundscape_proxy" {
			continue
		}
		sc := strings.ToLower(strings.TrimSpace(getKV(e, "soundscape")))
		if sc == "" {
			continue
		}
		_, packed := pakScapes[sc]
		_, stock := x.scapeNames[sc]
		if packed || stock {
			continue
		}
		note := ""
		if !x.scapeOK {
			note = "stock soundscape list unavailable"
		}
		miss("soundscape", sc, fmt.Sprintf("%s#%d '%s'", cls, i, getKV(e, "targetname")), note)
	}
	for _, pth := range pak.order {
		if !strings.HasPrefix(pth, "scripts/soundscapes") || !strings.HasSuffix(pth, ".txt") {
			continue
		}
		txt := latin1(pak.get(pth))
		for _, m := range auditSoundscapeWaveRe.FindAllStringSubmatch(txt, -1) {
			path, src := x.resolveSound(m[1], pak, pakSS)
			sndChecked++
			if path != "" && src == "" {
				miss("sound", path, pth+" wave", "")
			}
		}
	}
	add("sounds_checked", sndChecked)

	// ---- particles
	partChecked := 0
	for i, e := range ents {
		if strings.ToLower(getKV(e, "classname")) != "info_particle_system" {
			continue
		}
		ef := strings.TrimSpace(getKV(e, "effect_name"))
		if ef == "" {
			continue
		}
		partChecked++
		needle := auditLowerBytes([]byte(ef))
		found := false
		for _, blob := range pakPCF {
			if bytesContains(blob, needle) {
				found = true
				break
			}
		}
		if !found {
			for _, blob := range x.pcfBlobs {
				if bytesContains(blob, needle) {
					found = true
					break
				}
			}
		}
		if found {
			continue
		}
		kind := "particle"
		note := ""
		if !x.pcfOK {
			kind = "particle_unresolved"
			note = "stock .pcf files unreadable on this server"
		}
		miss(kind, ef, fmt.Sprintf("info_particle_system#%d '%s'", i, getKV(e, "targetname")), note)
	}
	add("particles_checked", partChecked)

	missingPairs := make([]any, 0, len(missing))
	for _, m := range missing {
		missingPairs = append(missingPairs, obj(
			"kind", m.kind, "asset", m.asset, "ref", m.ref,
			"in_css", m.inCSS, "note", m.note,
		))
	}
	add("missing", jArray(missingPairs))

	// ---- FastDL
	if o.fastdl != "" {
		add("fastdl", auditFastDL(o, ported, st))
	}

	// ---- CS:S original
	if original != "" {
		add("orig", auditOriginal(original))
	}

	add("content_index", obj(
		"tf", len(x.tf.paths()),
		"hl2", len(x.hl2.paths()),
		"css", len(x.css),
		"loose", len(x.loose),
		"soundscripts", len(x.ssNames),
		"soundscripts_ok", x.ssOK,
		"soundscapes", len(x.scapeNames),
		"soundscapes_ok", x.scapeOK,
		"pcf_ok", x.pcfOK,
		"pcf_files", len(x.pcfBlobs),
	))
	return jObject{pairs: p}
}

// auditEntityArray renders the entity lump as [[["key","value"], ...], ...].
func auditEntityArray(ents []kvList) jArray {
	out := make(jArray, 0, len(ents))
	for _, ent := range ents {
		row := make(jArray, 0, len(ent))
		for _, kv := range ent {
			row = append(row, jArray{kv.Key, kv.Val})
		}
		out = append(out, row)
	}
	return out
}

func mustLump(b *bspFile, idx int) []byte {
	raw, err := b.readLumpUncompressed(idx)
	if err != nil {
		return nil
	}
	return raw
}

func auditWhereOrNull(src string) any {
	if src == "" {
		return nil
	}
	return src
}

// auditPakDirs is the set of materials/maps/<dir> prefixes the pak ships.
func auditPakDirs(names []string) []string {
	set := map[string]struct{}{}
	for _, p := range names {
		p = normAssetPath(p)
		if !strings.HasPrefix(p, "materials/maps/") {
			continue
		}
		parts := strings.Split(p, "/")
		if len(parts) > 3 {
			parts = parts[:3]
		}
		set[strings.Join(parts, "/")] = struct{}{}
	}
	out := make([]string, 0, len(set))
	for v := range set {
		out = append(out, v)
	}
	sort.Strings(out)
	return out
}

var auditPakNamedRe = regexp.MustCompile(`^(scripts/soundscapes_|maps/.*_(particles|level_sounds)\.txt|maps/.*\.nav|scripts/.*\.txt|particles/)`)

// auditPakNamed lists the pak entries whose names matter to the server.
func auditPakNamed(names []string) []string {
	out := []string{}
	for _, p := range names {
		p = normAssetPath(p)
		if auditPakNamedRe.MatchString(p) {
			out = append(out, p)
		}
	}
	sort.Strings(out)
	return out
}

func kvLookup(keys []kvPair, key string) (string, bool) {
	for _, kv := range keys {
		if kv.Key == key {
			return kv.Val, true
		}
	}
	return "", false
}

func auditNoTexValue(v string) bool {
	low := strings.ToLower(v)
	for _, prefix := range auditNoTexPrefixes {
		if strings.HasPrefix(low, prefix) {
			return true
		}
	}
	return false
}

func auditSignedDigits(s string) bool {
	s = strings.TrimPrefix(s, "-")
	return auditAllDigits(s)
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func bytesContains(haystack, needle []byte) bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(haystack) {
		return false
	}
	for i := 0; i+len(needle) <= len(haystack); i++ {
		if bytesEqual(haystack[i:i+len(needle)], needle) {
			return true
		}
	}
	return false
}

// pyMtime is st_mtime as CPython reports it on Windows: whole seconds as a
// float plus the sub-second part divided by 1e9. Doing it in one step
// (float64(UnixNano())/1e9) rounds differently for about a quarter of all
// timestamps, which changes the last digit of the value written to the JSON.
func pyMtime(info os.FileInfo) float64 {
	t := info.ModTime()
	return float64(t.Unix()) + float64(t.Nanosecond())/1e9
}

// auditFastDL checks the map's FastDL .bz2: presence, age against the BSP and,
// unless --no-bz2-hash, whether it unpacks to the same bytes.
func auditFastDL(o auditCollectOptions, ported string, bspInfo os.FileInfo) jObject {
	bz := filepath.Join(o.fastdl, "maps", filepath.Base(ported)+".bz2")
	info, err := os.Stat(bz)
	if err != nil {
		p := []any{"exists", false}
		return jObject{pairs: p}
	}
	p := []any{"exists", true}
	p = append(p, "mtime", pyMtime(info))
	p = append(p, "older_than_bsp", info.ModTime().Before(bspInfo.ModTime()))
	if !o.noBz2Hash {
		if h1, n1, err := md5OfBzip2(bz); err == nil {
			if h2, err := md5OfFile(ported); err == nil {
				p = append(p, "matches_bsp", h1 == h2)
				p = append(p, "bz2_unpacked_size", int64(n1))
			}
		}
	}
	return jObject{pairs: p}
}

func md5OfBzip2(path string) (string, int, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	h := md5.New()
	n, err := io.Copy(h, bzip2.NewReader(f))
	if err != nil {
		return "", 0, err
	}
	return hex.EncodeToString(h.Sum(nil)), int(n), nil
}

func md5OfFile(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := md5.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// auditOriginal re-reads the CS:S map the ported one came from, so the report
// can diff entity holes.
func auditOriginal(original string) jObject {
	op := filepath.Clean(original)
	info, err := os.Stat(op)
	if err != nil || info.IsDir() {
		return obj("bsp", filepath.Base(op), "error", "not found")
	}
	bsp, err := parseBSPFile(op)
	if err != nil {
		return obj("bsp", filepath.Base(op), "error", err.Error())
	}
	raw, err := bsp.readLumpUncompressed(lumpEntities)
	if err != nil {
		return obj("bsp", filepath.Base(op), "error", err.Error())
	}
	return obj(
		"bsp", filepath.Base(op),
		"entities", auditEntityArray(parseEntities(raw)),
		"bsp_size", info.Size(),
	)
}

func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
