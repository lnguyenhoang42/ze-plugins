package main

// audit_content.go - the content index and asset readers behind
// `rlze audit-collect`, ported from tools/audit/bsp_extract.py.
//
// The Python collector keeps a module-level index of the TF2 and HL2 pak
// trees, the CS:S pak, loose files under tf/ and the stock soundscript,
// soundscape and particle data, then checks every material, model, sound and
// particle the map references against it. This file is the same index; the
// checks themselves live in audit_collect.go.

import (
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

// auditTexKeys is VMT_TEX_KEYS in bsp_extract.py: the porter's set, minus
// "include" (that one names another .vmt), plus the extra texture keys the
// audit looks at beyond what the porter packs.
var auditTexKeys = map[string]struct{}{
	"$basetexture": {}, "$basetexture2": {}, "$bumpmap": {}, "$bumpmap2": {},
	"$normalmap": {}, "$envmapmask": {}, "$detail": {}, "$blendmodulatetexture": {},
	"$lightwarptexture": {}, "$phongexponenttexture": {}, "$refracttinttexture": {},
	"$envmap": {}, "$selfillummask": {}, "$dudvmap": {},
	"$crackmaterial": {}, "$bottommaterial": {}, "$underwateroverlay": {},
	"$texture2": {}, "$iris": {}, "$ambientoccltexture": {}, "$corneatexture": {},
	"$phongwarptexture": {}, "$tintmasktexture": {}, "$flowmap": {}, "$normalmap2": {},
	"$detail2": {}, "$blendmodulatetexture2": {}, "$selfillumtexture": {},
	"$emissiveblendtexture": {}, "$emissiveblendbasetexture": {}, "$emissiveblendflowtexture": {},
	"$fleshinteriortexture": {}, "$fleshbordertexture1d": {}, "$fleshnormaltexture": {},
	"$fleshsubsurfacetexture": {}, "$fleshcubetexture": {}, "$sheenmap": {},
	"$sheenmapmask": {}, "$compress": {}, "$stretch": {}, "$basetexturetransform_tex": {},
}

// auditVMTKeys name another .vmt rather than a .vtf ($fallbackmaterial is
// DX7-only and deliberately absent, like in the Python).
var auditVMTKeys = map[string]struct{}{
	"include": {}, "$bottommaterial": {}, "$underwateroverlay": {}, "$crackmaterial": {},
}

// auditNoTexPrefixes are values that are not asset paths.
var auditNoTexPrefixes = []string{"env_cubemap", "_rt_"}

// auditMaterialKeys are the entity keyvalues that hold a material path.
var auditMaterialKeys = map[string]struct{}{
	"material": {}, "texture": {}, "smokematerial": {}, "overlaymaterial": {},
	"lightglowmaterial": {}, "spritename": {}, "halomaterial": {}, "trailmaterial": {},
	"decalmaterial": {},
}

// auditSoundPrefixChars is SOUND_PREFIX_CHARS: the "play this raw" prefixes
// Valve sound values can carry.
const auditSoundPrefixChars = "*#@><^)(~$!?"

// auditSoundKeys are the entity keyvalues that hold a sound name.
var auditSoundKeys = map[string]struct{}{
	"message": {}, "noise1": {}, "noise2": {}, "startclosesound": {}, "closesound": {},
	"movesound": {}, "stopsound": {}, "startsound": {}, "locked_sound": {},
	"unlocked_sound": {}, "sound": {}, "breaksound": {}, "movesoundmaxpitch": {},
}

// auditValidShaders is VALID_SHADERS, lowercased.
var auditValidShaders = func() map[string]struct{} {
	const list = `LightmappedGeneric VertexLitGeneric UnlitGeneric WorldVertexTransition Water Refract Sprite SpriteCard
Sky Cable Modulate DecalModulate Patch UnlitTwoTexture LightmappedTwoTexture WorldTwoTextureBlend
Eyes EyeRefract Teeth MonitorScreen Wireframe WireFrame Shadow ShadowBuild ShatteredGlass Decal
Lightmapped_4WayBlend VertexLitGeneric_DX6 LightmappedGeneric_DX9 VertexLitGeneric_DX9
UnlitGeneric_DX9 Water_DX9_HDR Refract_DX90 Core Character SplineRope ParticleSphere
Subrect Black Volumetricfog DepthWrite Infected Engine_Post Screenspace_General WorldGGX
LightmappedReflective UnlitGeneric_DX8 Sky_HDR_DX9 Sky_DX9 SDK_LightmappedGeneric Cloud
AfterShock Teeth_DX9 JellyFish TreeLeaf Writez WriteStencil Hsv Hsl BlurFilterX BlurFilterY
Downsample Downsample_nohdr Bloom Bloomadd Colorcorrection Volumeclouds Introscreenspaceeffect
Portal PortalRefract Weapondecal Customweapon Lightmappedgeneric_decal`
	m := map[string]struct{}{}
	for _, s := range strings.Fields(list) {
		m[strings.ToLower(s)] = struct{}{}
	}
	return m
}()

var (
	auditSoundscriptNameRe = regexp.MustCompile(`(?m)^\s*"([^"\s{}]+)"\s*(?://[^\n]*)?\n\s*\{`)
	auditSoundIORe         = regexp.MustCompile(`(?i)\b(?:play|playgamesound|playvol)\s+"?([^\s;",\x1b]+)`)
	auditScreenOverlayRe   = regexp.MustCompile(`(?i)r_screenoverlay\s+([^\s;",\x1b]+)`)
	auditSoundscapeWaveRe  = regexp.MustCompile(`"(?i:wave)"\s+"([^"]+)"`)
)

// auditIndex is the per-run content index.
type auditIndex struct {
	tf    *vpkSet
	hl2   *vpkSet
	css   map[string]struct{}
	loose map[string]struct{}

	ssNames    map[string]struct{}
	ssOK       bool
	scapeNames map[string]struct{}
	scapeOK    bool
	pcfBlobs   [][]byte
	pcfOK      bool
}

func globSorted(pattern string) []string {
	m, _ := filepath.Glob(pattern)
	sort.Strings(m)
	return m
}

// buildAuditIndex opens the pak trees and reads the stock data once, which is
// what the Python does at import time.
func buildAuditIndex(o auditCollectOptions) (*auditIndex, error) {
	x := &auditIndex{
		css:        map[string]struct{}{},
		loose:      map[string]struct{}{},
		ssNames:    map[string]struct{}{},
		scapeNames: map[string]struct{}{},
	}
	tfDir := filepath.Join(o.tf2Root, "tf")
	hl2Dir := filepath.Join(o.tf2Root, "hl2")

	for _, spec := range []struct {
		dst  **vpkSet
		dir  string
		name string
	}{{&x.tf, tfDir, "tf"}, {&x.hl2, hl2Dir, "hl2"}} {
		set, err := openVPKSet(globSorted(filepath.Join(spec.dir, "*_dir.vpk")))
		if err != nil {
			return nil, err
		}
		*spec.dst = set
	}

	if o.cssVpk != "" {
		pak, err := openVPK(o.cssVpk)
		if err != nil {
			return nil, err
		}
		defer pak.close()
		for _, p := range pak.paths() {
			x.css[normAssetPath(p)] = struct{}{}
		}
	}

	for _, sub := range []string{"materials", "models", "sound", "particles", "scripts"} {
		base := filepath.Join(tfDir, sub)
		if st, err := os.Stat(base); err == nil && st.IsDir() {
			x.addLoose(base, tfDir)
		}
	}
	custom := filepath.Join(tfDir, "custom")
	if entries, err := os.ReadDir(custom); err == nil {
		for _, e := range entries {
			if e.IsDir() {
				x.addLoose(filepath.Join(custom, e.Name()), filepath.Join(custom, e.Name()))
			}
		}
	}

	x.readStockSoundData()
	x.readStockParticles()
	return x, nil
}

func (x *auditIndex) close() {
	if x == nil {
		return
	}
	x.tf.close()
	x.hl2.close()
}

// addLoose indexes every file under root, named relative to base.
func (x *auditIndex) addLoose(root, base string) {
	_ = filepath.Walk(root, func(path string, info os.FileInfo, err error) error {
		if err != nil || info == nil || info.IsDir() {
			return nil
		}
		rel, relErr := filepath.Rel(base, path)
		if relErr == nil {
			x.loose[normAssetPath(filepath.ToSlash(rel))] = struct{}{}
		}
		return nil
	})
}

// readStockSoundData collects soundscript and soundscape names from the pak
// trees. A dedicated server may ship the index without the archives, so this is
// best effort and ssOK/scapeOK record whether anything was readable.
func (x *auditIndex) readStockSoundData() {
	for _, p := range x.allPaths() {
		if !strings.HasSuffix(p, ".txt") {
			continue
		}
		switch {
		case strings.HasPrefix(p, "scripts/") &&
			(strings.HasPrefix(p, "scripts/game_sounds") || strings.HasPrefix(p, "scripts/level_sounds")):
			if data := x.readAny(p); data != nil {
				x.ssOK = true
				for k := range parseSoundscriptNames(data) {
					x.ssNames[k] = struct{}{}
				}
			}
		case strings.HasPrefix(p, "scripts/soundscapes"):
			if data := x.readAny(p); data != nil {
				x.scapeOK = true
				for k := range parseSoundscriptNames(data) {
					x.scapeNames[k] = struct{}{}
				}
			}
		}
	}
}

func (x *auditIndex) readStockParticles() {
	for _, p := range x.tf.paths() {
		if !strings.HasPrefix(p, "particles/") || !strings.HasSuffix(p, ".pcf") {
			continue
		}
		if data := x.tf.read(p); data != nil {
			x.pcfOK = true
			x.pcfBlobs = append(x.pcfBlobs, auditLowerBytes(data))
		}
	}
}

func (x *auditIndex) allPaths() []string {
	out := make([]string, 0, len(x.tf.paths())+len(x.hl2.paths()))
	out = append(out, x.tf.paths()...)
	return append(out, x.hl2.paths()...)
}

func (x *auditIndex) readAny(p string) []byte {
	if data := x.tf.read(p); data != nil {
		return data
	}
	return x.hl2.read(p)
}

// where reports which source holds p: "pak", "tf", "hl2", "loose" or "".
func (x *auditIndex) where(p string, pak *pakEntries) string {
	p = normAssetPath(p)
	if pak != nil && pak.has(p) {
		return "pak"
	}
	if x.tf.has(p) {
		return "tf"
	}
	if x.hl2.has(p) {
		return "hl2"
	}
	if _, ok := x.loose[p]; ok {
		return "loose"
	}
	return ""
}

func (x *auditIndex) inCSS(asset string) bool {
	_, ok := x.css[normAssetPath(asset)]
	return ok
}

func auditLowerBytes(b []byte) []byte {
	out := make([]byte, len(b))
	for i, c := range b {
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		out[i] = c
	}
	return out
}

// parseSoundscriptNames pulls the entry names out of a soundscript/soundscape
// text file.
func parseSoundscriptNames(data []byte) map[string]struct{} {
	txt := latin1(data)
	out := map[string]struct{}{}
	for _, m := range auditSoundscriptNameRe.FindAllStringSubmatch(txt, -1) {
		out[strings.ToLower(m[1])] = struct{}{}
	}
	return out
}

// ---------------------------------------------------------------- paths

func auditTexPath(v string) string {
	v = normAssetPath(v)
	v = strings.TrimSuffix(v, ".vtf")
	if !strings.HasPrefix(v, "materials/") {
		v = "materials/" + v
	}
	return v + ".vtf"
}

func auditVMTPath(v string) string {
	v = normAssetPath(v)
	if !strings.HasPrefix(v, "materials/") {
		v = "materials/" + v
	}
	if !strings.HasSuffix(v, ".vmt") {
		v += ".vmt"
	}
	return v
}

func auditMatFromModelKey(m string) string {
	p := normAssetPath(m)
	p = strings.TrimSuffix(p, ".spr")
	if !strings.HasPrefix(p, "materials/") {
		p = "materials/" + p
	}
	if !strings.HasSuffix(p, ".vmt") {
		p += ".vmt"
	}
	return p
}

// ---------------------------------------------------------------- VMT

// parseVMTOrdered returns the shader name and the keyvalues in file order with
// first-wins semantics, which is what the Python dict does.
func parseVMTOrdered(b []byte) (string, []kvPair) {
	text := strings.TrimSpace(stripVMTComments(latin1(b)))
	shader := ""
	if m := auditShaderRe.FindStringSubmatch(text); m != nil {
		shader = m[1]
	}
	keys := make([]kvPair, 0, 16)
	seen := map[string]struct{}{}
	for _, m := range auditKVRe.FindAllStringSubmatch(text, -1) {
		k := m[1]
		v := m[2]
		if k == "" {
			k = m[3]
			v = m[4]
		}
		k = strings.ToLower(k)
		if k == "" {
			continue
		}
		if _, dup := seen[k]; dup {
			continue
		}
		seen[k] = struct{}{}
		keys = append(keys, kvPair{Key: k, Val: v})
	}
	return shader, keys
}

var (
	auditShaderRe = regexp.MustCompile(`^"?([A-Za-z0-9_]+)"?`)
	auditKVRe     = regexp.MustCompile(`"?(\$?[A-Za-z0-9_]+)"?\s+"([^"]*)"|"?(\$[A-Za-z0-9_]+)"?\s+([^\s"{}]+)`)
)

func stripVMTComments(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < len(s); i++ {
		if s[i] == '/' && i+1 < len(s) && s[i+1] == '/' {
			for i < len(s) && s[i] != '\n' {
				i++
			}
			if i < len(s) {
				b.WriteByte('\n')
			}
			continue
		}
		b.WriteByte(s[i])
	}
	return b.String()
}

// ---------------------------------------------------------------- static props

type auditStaticProp struct {
	propType int
	solid    int
	skin     int
}

// auditStaticProps decodes the sprp game lump: version, the model name table and
// one entry per placed prop.
func (b *bspFile) auditStaticProps() (int, []string, []auditStaticProp, error) {
	l := b.lumps[lumpGameLump]
	raw := l.data
	if len(raw) < 4 {
		return -1, nil, nil, nil
	}
	base := int(l.fileOfs)
	count := int(int32(binary.LittleEndian.Uint32(raw[0:4])))

	type glEnt struct {
		gid, flags, ver, ofs, ln int
	}
	ents := make([]glEnt, 0, count)
	pos := 4
	for i := 0; i < count; i++ {
		if pos+16 > len(raw) {
			return -1, nil, nil, nil
		}
		ents = append(ents, glEnt{
			gid:   int(int32(binary.LittleEndian.Uint32(raw[pos:]))),
			flags: int(binary.LittleEndian.Uint16(raw[pos+4:])),
			ver:   int(binary.LittleEndian.Uint16(raw[pos+6:])),
			ofs:   int(int32(binary.LittleEndian.Uint32(raw[pos+8:]))),
			ln:    int(int32(binary.LittleEndian.Uint32(raw[pos+12:]))),
		})
		pos += 16
	}
	for i, e := range ents {
		if e.gid != gameLumpSprp || e.ofs <= 0 {
			continue
		}
		rel := e.ofs - base
		var sp []byte
		if e.flags&1 != 0 {
			nxt := len(raw) + base
			for _, other := range ents[i+1:] {
				if other.ofs > e.ofs {
					nxt = other.ofs
					break
				}
			}
			end := nxt - base
			if rel < 0 || end > len(raw) || rel > end {
				return -1, nil, nil, fmt.Errorf("static prop lump out of range")
			}
			out, _, err := maybeDecompressValveLZMA(raw[rel:end])
			if err != nil {
				return -1, nil, nil, err
			}
			sp = out
		} else {
			if rel < 0 || rel+e.ln > len(raw) {
				return -1, nil, nil, fmt.Errorf("static prop lump out of range")
			}
			sp = raw[rel : rel+e.ln]
		}
		if len(sp) < 4 {
			return -1, nil, nil, fmt.Errorf("truncated static prop lump")
		}
		nd := int(int32(binary.LittleEndian.Uint32(sp[0:4])))
		names := make([]string, 0, nd)
		for j := 0; j < nd; j++ {
			start := 4 + j*128
			if start+128 > len(sp) {
				return -1, nil, nil, fmt.Errorf("truncated static prop names")
			}
			names = append(names, normAssetPath(cstr(sp[start:start+128])))
		}
		p2 := 4 + nd*128
		if p2+4 > len(sp) {
			return -1, nil, nil, fmt.Errorf("truncated static prop leaves")
		}
		nl := int(int32(binary.LittleEndian.Uint32(sp[p2:])))
		p2 += 4 + nl*2
		if p2+4 > len(sp) {
			return -1, nil, nil, fmt.Errorf("truncated static prop collisions")
		}
		np := int(int32(binary.LittleEndian.Uint32(sp[p2:])))
		p2 += 4
		props := make([]auditStaticProp, 0, np)
		if np > 0 {
			size := (len(sp) - p2) / np
			for j := 0; j < np; j++ {
				off := p2 + j*size
				if off+33 > len(sp) {
					return -1, nil, nil, fmt.Errorf("truncated static prop entry")
				}
				p := auditStaticProp{
					propType: int(binary.LittleEndian.Uint16(sp[off+24:])),
					solid:    int(sp[off+30]),
				}
				if size >= 36 {
					if off+36 > len(sp) {
						return -1, nil, nil, fmt.Errorf("truncated static prop entry")
					}
					p.skin = int(int32(binary.LittleEndian.Uint32(sp[off+32:])))
				}
				props = append(props, p)
			}
		}
		return e.ver, names, props, nil
	}
	return -1, nil, nil, nil
}

// ---------------------------------------------------------------- MDL skins

// usedTextures returns the texture basenames the given skin families use, or
// nil when the model header cannot be read (the Python returns None).
func usedTextures(mdl []byte, skins map[int]struct{}) map[string]struct{} {
	ok := func(off, n int) bool { return off >= 0 && n >= 0 && off+n <= len(mdl) }
	if !ok(204, 8) || !ok(220, 12) {
		return nil
	}
	numTex := int(int32(binary.LittleEndian.Uint32(mdl[204:])))
	texIdx := int(int32(binary.LittleEndian.Uint32(mdl[208:])))
	nref := int(int32(binary.LittleEndian.Uint32(mdl[220:])))
	nfam := int(int32(binary.LittleEndian.Uint32(mdl[224:])))
	sidx := int(int32(binary.LittleEndian.Uint32(mdl[228:])))

	names := make([]string, 0, numTex)
	for i := 0; i < numTex; i++ {
		base := texIdx + i*64
		if !ok(base, 4) {
			return nil
		}
		nameOfs := int(int32(binary.LittleEndian.Uint32(mdl[base:])))
		sPos := base + nameOfs
		if sPos < 0 || sPos >= len(mdl) {
			return nil
		}
		full := normAssetPath(cstr(mdl[sPos:]))
		if i := strings.LastIndexByte(full, '/'); i >= 0 {
			full = full[i+1:]
		}
		names = append(names, full)
	}

	cols := map[int]struct{}{}
	if !ok(232, 8) {
		return nil
	}
	nbp := int(int32(binary.LittleEndian.Uint32(mdl[232:])))
	bpi := int(int32(binary.LittleEndian.Uint32(mdl[236:])))
	for bp := 0; bp < nbp; bp++ {
		bpo := bpi + bp*16
		if !ok(bpo, 16) {
			return nil
		}
		nmodels := int(int32(binary.LittleEndian.Uint32(mdl[bpo+4:])))
		mi := int(int32(binary.LittleEndian.Uint32(mdl[bpo+12:])))
		for mm := 0; mm < nmodels; mm++ {
			mo := bpo + mi + mm*148
			if !ok(mo+72, 8) {
				return nil
			}
			nmesh := int(int32(binary.LittleEndian.Uint32(mdl[mo+72:])))
			meshi := int(int32(binary.LittleEndian.Uint32(mdl[mo+76:])))
			for k := 0; k < nmesh; k++ {
				if !ok(mo+meshi+k*116, 4) {
					return nil
				}
				cols[int(int32(binary.LittleEndian.Uint32(mdl[mo+meshi+k*116:])))] = struct{}{}
			}
		}
	}

	rows := make([]int, 0, len(cols))
	if len(cols) > 0 {
		for c := range cols {
			rows = append(rows, c)
		}
		sort.Ints(rows)
	} else {
		for r := 0; r < nref; r++ {
			rows = append(rows, r)
		}
	}

	out := map[string]struct{}{}
	for sk := range skins {
		fam := 0
		if sk >= 0 && sk < nfam {
			fam = sk
		}
		for _, r := range rows {
			if r >= nref {
				continue
			}
			at := sidx + (fam*nref+r)*2
			if !ok(at, 2) {
				return nil
			}
			ti := int(int16(binary.LittleEndian.Uint16(mdl[at:])))
			if ti >= 0 && ti < len(names) {
				out[names[ti]] = struct{}{}
			}
		}
	}
	return out
}

// ---------------------------------------------------------------- sounds

type auditSoundRef struct {
	value string
	desc  string
	key   string
}

// auditSoundRefs lists every sound reference an entity makes, with the
// "class#index 'targetname' hammerid N" description the report quotes.
func auditSoundRefs(ents []kvList) []auditSoundRef {
	out := []auditSoundRef{}
	for i, e := range ents {
		cls := strings.ToLower(getKV(e, "classname"))
		tn := getKV(e, "targetname")
		hammer := getKV(e, "hammerid")
		desc := fmt.Sprintf("%s#%d", cls, i)
		if tn != "" {
			desc += " '" + tn + "'"
		}
		if hammer != "" {
			desc += " hammerid " + hammer
		}
		for _, kv := range e {
			k, v := kv.Key, kv.Val
			kl := strings.ToLower(k)
			if v == "" {
				continue
			}
			if kl == "message" && cls != "ambient_generic" {
				continue
			}
			if _, isSound := auditSoundKeys[kl]; isSound && !auditAllDigits(strings.TrimSpace(v)) {
				out = append(out, auditSoundRef{value: strings.TrimSpace(v), desc: desc, key: k})
			}
			if strings.HasPrefix(kl, "on") || kl == "command" {
				for _, m := range auditSoundIORe.FindAllStringSubmatch(v, -1) {
					out = append(out, auditSoundRef{value: m[1], desc: desc, key: k})
				}
			}
		}
	}
	return out
}

func auditAllDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// resolveSound maps a sound value to an asset path. src is "", "pak", "tf",
// "hl2", "loose", "soundscript" or "unresolved" (soundscript list unavailable).
func (x *auditIndex) resolveSound(v string, pak *pakEntries, pakSS map[string]struct{}) (string, string) {
	raw := strings.TrimSpace(strings.TrimLeft(v, auditSoundPrefixChars))
	if raw == "" {
		return "", ""
	}
	low := strings.ToLower(raw)
	if strings.HasSuffix(low, ".wav") || strings.HasSuffix(low, ".mp3") || strings.HasSuffix(low, ".ogg") {
		p := normAssetPath(raw)
		if !strings.HasPrefix(p, "sound/") {
			p = "sound/" + p
		}
		return p, x.where(p, pak)
	}
	if strings.Contains(raw, ".") || strings.Contains(raw, "_") {
		if _, ok := x.ssNames[low]; ok {
			return "soundscript:" + raw, "soundscript"
		}
		if _, ok := pakSS[low]; ok {
			return "soundscript:" + raw, "soundscript"
		}
		if !x.ssOK {
			return "soundscript:" + raw, "unresolved"
		}
		return "soundscript:" + raw, ""
	}
	return "", ""
}
