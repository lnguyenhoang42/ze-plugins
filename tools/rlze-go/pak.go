package main

// pak.go - port of the asset crawler and LUMP_PAKFILE packer from
// css2tf2_porter.py (section 3).

import (
	"archive/zip"
	"bytes"
	"compress/bzip2"
	"encoding/binary"
	"fmt"
	"hash/crc32"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/unxed/xz/lzma"
)

const (
	lumpPakfile = 40
)

var (
	vmtTexKeys = map[string]struct{}{
		"$basetexture": {}, "$basetexture2": {}, "$bumpmap": {}, "$bumpmap2": {},
		"$normalmap": {}, "$envmapmask": {}, "$detail": {}, "$blendmodulatetexture": {},
		"$lightwarptexture": {}, "$phongexponenttexture": {}, "$refracttinttexture": {},
		"$envmap": {}, "$selfillummask": {}, "$dudvmap": {},
		"$crackmaterial": {}, "$bottommaterial": {}, "$underwateroverlay": {},
		"include": {},
	}
	vmtMaterialKeys = map[string]struct{}{
		"include": {}, "$crackmaterial": {}, "$bottommaterial": {}, "$underwateroverlay": {},
	}
	vmtNonFileValues = []string{"env_cubemap", "_rt_"}
	vmtTokenRe       = regexp.MustCompile(`//[^\n]*|"([^"]*)"|([{}])|([^ \t\r\n\f\v{}"]+)`)
	cubemapFileRe    = regexp.MustCompile(`^(c-?\d+_-?\d+_-?\d+|cubemapdefault)(\.hdr)?\.vtf$`)
	screenOverlayRe  = regexp.MustCompile(`(?i)r_screenoverlay\s+([^\s;",]+)`)

	materialKeys = map[string]struct{}{
		"material": {}, "texture": {}, "smokematerial": {}, "overlaymaterial": {},
		"lightglowmaterial": {}, "spritename": {}, "halomaterial": {},
		"trailmaterial": {}, "decalmaterial": {},
	}
	soundKeys = map[string]struct{}{
		"message": {}, "noise1": {}, "noise2": {}, "startclosesound": {},
		"closesound": {}, "movesound": {}, "stopsound": {},
	}
)

const soundPrefixChars = "*#@><^)(~$!?"

// pakEntries keeps zip order for listing while allowing fast lookup.
type pakEntries struct {
	order []string
	data  map[string][]byte
}

func newPakEntries() *pakEntries {
	return &pakEntries{data: make(map[string][]byte)}
}

func (p *pakEntries) put(name string, data []byte) {
	k := normAssetPath(name)
	if _, seen := p.data[k]; !seen {
		p.order = append(p.order, k)
	}
	p.data[k] = data
}

func (p *pakEntries) has(name string) bool {
	_, ok := p.data[normAssetPath(name)]
	return ok
}

func (p *pakEntries) get(name string) []byte { return p.data[normAssetPath(name)] }

// decompressZipEntry reproduces Python zipfile's method support: STORED,
// DEFLATE, BZIP2 and LZMA. CS:S maps pack their pak with LZMA (method 14),
// which Go's archive/zip does not decode on its own.
func decompressZipEntry(f *zip.File) ([]byte, error) {
	switch f.Method {
	case zip.Store, zip.Deflate:
		// f.Open() also verifies the entry's CRC, so a corrupt pak fails here
		// instead of producing a silently broken map.
		rc, err := f.Open()
		if err != nil {
			return nil, err
		}
		defer rc.Close()
		var buf bytes.Buffer
		_, err = buf.ReadFrom(rc)
		return buf.Bytes(), err

	case 12: // ZIP_BZIP2
		raw, err := f.OpenRaw()
		if err != nil {
			return nil, err
		}
		zr := bzip2.NewReader(raw)
		out, err := io.ReadAll(zr)
		if err != nil {
			return nil, err
		}
		if err := verifyZipCRC(f, out); err != nil {
			return nil, err
		}
		return out, nil

	case 14: // ZIP_LZMA
		raw, err := f.OpenRaw()
		if err != nil {
			return nil, err
		}
		blob, err := io.ReadAll(raw)
		if err != nil {
			return nil, err
		}
		if len(blob) < 4 {
			return nil, fmt.Errorf("zip lzma: truncated header")
		}
		propSize := int(binary.LittleEndian.Uint16(blob[2:4]))
		if len(blob) < 4+propSize {
			return nil, fmt.Errorf("zip lzma: truncated properties")
		}
		// Rebuild a classic .lzma stream: properties, uint64 size, payload.
		hdr := make([]byte, 0, propSize+8+len(blob))
		hdr = append(hdr, blob[4:4+propSize]...)
		var sizeBuf [8]byte
		binary.LittleEndian.PutUint64(sizeBuf[:], f.UncompressedSize64)
		hdr = append(hdr, sizeBuf[:]...)
		hdr = append(hdr, blob[4+propSize:]...)
		lr, err := lzma.NewReader(bytes.NewReader(hdr))
		if err != nil {
			return nil, err
		}
		out, err := io.ReadAll(lr)
		if err != nil {
			return nil, err
		}
		if err := verifyZipCRC(f, out); err != nil {
			return nil, err
		}
		return out, nil
	}
	return nil, fmt.Errorf("zip: unsupported compression algorithm %d", f.Method)
}

// verifyZipCRC checks a hand-decoded entry against the CRC32 stored in the zip
// header. archive/zip does this for STORED and DEFLATE via f.Open(); the BZIP2
// and LZMA paths decode the raw payload themselves, so without this a decoder
// bug would produce a silently corrupt asset instead of an error.
func verifyZipCRC(f *zip.File, out []byte) error {
	if got := crc32.ChecksumIEEE(out); got != f.CRC32 {
		return fmt.Errorf("zip: %s: crc32 mismatch: got %08x, want %08x", f.Name, got, f.CRC32)
	}
	return nil
}

// readPak decodes the zip stored in LUMP_PAKFILE.
//
// CS:S packs its assets with LZMA, which the pure-Go decoder decodes one entry
// at a time and which dominates a port (21 s of a 24 s run on a 2 100-entry
// pak). Entries are independent, so they are decoded by a small worker pool and
// reassembled in zip order; that keeps the result identical while the work is
// spread over the cores.
func readPak(raw []byte) (*pakEntries, error) {
	p := newPakEntries()
	if len(raw) == 0 {
		return p, nil
	}
	zr, err := zip.NewReader(bytes.NewReader(raw), int64(len(raw)))
	if err != nil {
		return nil, err
	}
	files := make([]*zip.File, 0, len(zr.File))
	for _, f := range zr.File {
		if f.FileInfo().IsDir() {
			continue
		}
		files = append(files, f)
	}

	data := make([][]byte, len(files))
	errs := make([]error, len(files))

	workers := runtime.GOMAXPROCS(0)
	if workers > len(files) {
		workers = len(files)
	}
	if workers < 1 {
		workers = 1
	}
	var next atomic.Int64
	var wg sync.WaitGroup
	wg.Add(workers)
	for w := 0; w < workers; w++ {
		go func() {
			defer wg.Done()
			for {
				i := int(next.Add(1)) - 1
				if i >= len(files) {
					return
				}
				data[i], errs[i] = decompressZipEntry(files[i])
			}
		}()
	}
	wg.Wait()

	for i, f := range files {
		if errs[i] != nil {
			// Report the lowest failing entry so the message does not depend
			// on which worker happened to finish first.
			return nil, errs[i]
		}
		p.put(f.Name, data[i])
	}
	return p, nil
}

// writePak serialises the entries as a STORED zip, sorted by name. CreateRaw
// writes sizes and CRCs into the local header (no data descriptor), which keeps
// the pak as small as Python's and avoids 16 extra bytes per entry.
func writePak(p *pakEntries) ([]byte, error) {
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	names := make([]string, 0, len(p.data))
	for name := range p.data {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		data := p.data[name]
		hdr := &zip.FileHeader{Name: name, Method: zip.Store}
		// Match Python's zipfile defaults (create/extract version 2.0, mode
		// 0600) so the container metadata is identical apart from the mtime,
		// which Python stamps from the wall clock and Go leaves at 1980.
		hdr.CreatorVersion = 20
		hdr.ReaderVersion = 20
		hdr.ExternalAttrs = 0o600 << 16
		hdr.CRC32 = crc32.ChecksumIEEE(data)
		hdr.CompressedSize64 = uint64(len(data))
		hdr.UncompressedSize64 = uint64(len(data))
		w, err := zw.CreateRaw(hdr)
		if err != nil {
			return nil, err
		}
		if _, err := w.Write(data); err != nil {
			return nil, err
		}
	}
	if err := zw.Close(); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

// listPackedCfgs returns .cfg names inside the map pak, in zip order.
func listPackedCfgs(rawPak []byte) []string {
	if len(rawPak) == 0 {
		return make([]string, 0, 2)
	}
	zr, err := zip.NewReader(bytes.NewReader(rawPak), int64(len(rawPak)))
	if err != nil {
		return nil
	}
	out := make([]string, 0, 2)
	seen := make(map[string]struct{}, len(zr.File))
	for _, f := range zr.File {
		if f.FileInfo().IsDir() {
			continue
		}
		name := normAssetPath(f.Name)
		if _, ok := seen[name]; ok {
			continue
		}
		seen[name] = struct{}{}
		if strings.HasSuffix(strings.ToLower(name), ".cfg") {
			out = append(out, name)
		}
	}
	return out
}

// parseMdlMaterials extracts material candidates from an IDST model.
func parseMdlMaterials(mdl []byte) []string {
	if len(mdl) < 220 || string(mdl[:4]) != "IDST" {
		return nil
	}
	le := func(off int) int32 {
		return int32(uint32(mdl[off]) | uint32(mdl[off+1])<<8 | uint32(mdl[off+2])<<16 | uint32(mdl[off+3])<<24)
	}
	numTex := le(204)
	texIdx := int(le(208))
	numCd := le(212)
	cdIdx := int(le(216))

	clamp := func(n int32, max int) int {
		if n < 0 {
			return 0
		}
		if int(n) > max {
			return max
		}
		return int(n)
	}

	texNames := make([]string, 0, 8)
	for i := 0; i < clamp(numTex, 128); i++ {
		base := texIdx + i*64
		if base < 0 || base+4 > len(mdl) {
			break
		}
		nameOfs := int(le(base))
		sPos := base + nameOfs
		if sPos >= 0 && sPos < len(mdl) {
			if t := cstr(mdl[sPos:]); t != "" {
				texNames = append(texNames, normAssetPath(t))
			}
		}
	}

	cdDirs := make([]string, 0, 4)
	for i := 0; i < clamp(numCd, 64); i++ {
		ptrPos := cdIdx + i*4
		if ptrPos < 0 || ptrPos+4 > len(mdl) {
			break
		}
		strOfs := int(le(ptrPos))
		if strOfs >= 0 && strOfs < len(mdl) {
			cdDirs = append(cdDirs, normAssetPath(cstr(mdl[strOfs:])))
		}
	}

	dirs := cdDirs
	if len(dirs) == 0 {
		dirs = []string{""}
	}
	out := make([]string, 0, len(dirs)*len(texNames))
	for _, d := range dirs {
		for _, t := range texNames {
			rel := t
			if d != "" {
				rel = strings.TrimSuffix(d, "/") + "/" + t
			}
			p := "materials/" + strings.TrimPrefix(rel, "/")
			if !strings.HasSuffix(p, ".vmt") {
				p += ".vmt"
			}
			out = append(out, normAssetPath(p))
		}
	}
	return out
}

// tokenizeVMT mirrors tokenize_vmt(). Quoted and bare words both become
// strings; comments and [$WIN32]-style conditionals are skipped.
func tokenizeVMT(text string) []string {
	tokens := make([]string, 0, 64)
	for _, m := range vmtTokenRe.FindAllStringSubmatch(text, -1) {
		switch {
		case m[1] != "": // quoted string (an empty quoted string is dropped, like Python)
			tokens = append(tokens, m[1])
		case m[2] != "":
			tokens = append(tokens, m[2])
		case m[3] != "":
			if strings.HasPrefix(m[3], "[") && strings.HasSuffix(m[3], "]") {
				continue
			}
			tokens = append(tokens, m[3])
		}
	}
	return tokens
}

// parseVMTPairs returns every key/value pair at any nesting depth, lower keys.
func parseVMTPairs(vmt []byte) []kvPair {
	pairs := make([]kvPair, 0, 32)
	pending := ""
	hasPending := false
	for _, tok := range tokenizeVMT(latin1(vmt)) {
		switch tok {
		case "{", "}":
			pending, hasPending = "", false
		default:
			if !hasPending {
				pending, hasPending = tok, true
			} else {
				pairs = append(pairs, kvPair{strings.ToLower(pending), tok})
				pending, hasPending = "", false
			}
		}
	}
	return pairs
}

// parseVMTDependencies turns a VMT into the files it needs.
func parseVMTDependencies(vmt []byte) map[string]struct{} {
	deps := make(map[string]struct{}, 8)
	for _, p := range parseVMTPairs(vmt) {
		if _, isTex := vmtTexKeys[p.Key]; !isTex {
			continue
		}
		val := normAssetPath(p.Val)
		if val == "" {
			continue
		}
		skip := false
		for _, nf := range vmtNonFileValues {
			if strings.HasPrefix(val, nf) {
				skip = true
				break
			}
		}
		if skip {
			continue
		}
		if p.Key == "include" {
			if !strings.HasSuffix(val, ".vmt") {
				val += ".vmt"
			}
			deps[val] = struct{}{}
		} else if _, isMat := vmtMaterialKeys[p.Key]; isMat {
			q := val
			if !strings.HasPrefix(q, "materials/") {
				q = "materials/" + q
			}
			if !strings.HasSuffix(q, ".vmt") {
				q += ".vmt"
			}
			deps[q] = struct{}{}
		} else {
			q := val
			if !strings.HasPrefix(q, "materials/") {
				q = "materials/" + q
			}
			if !strings.HasSuffix(q, ".vtf") {
				q += ".vtf"
			}
			deps[q] = struct{}{}
		}
	}
	return deps
}

// collectEntityAssets walks the entity lump for model/material/sound paths.
func collectEntityAssets(entities []kvList) (models, mats, sounds map[string]struct{}) {
	models = map[string]struct{}{}
	mats = map[string]struct{}{}
	sounds = map[string]struct{}{}
	for _, ent := range entities {
		cls := strings.ToLower(getKV(ent, "classname"))
		if m := getKV(ent, "model"); m != "" {
			ml := strings.ToLower(m)
			switch {
			case strings.HasSuffix(ml, ".mdl"):
				models[normAssetPath(m)] = struct{}{}
			case strings.HasSuffix(ml, ".vmt") || strings.HasSuffix(ml, ".spr"):
				p := normAssetPath(m)
				if strings.HasSuffix(p, ".spr") {
					p = p[:len(p)-4] + ".vmt"
				}
				if !strings.HasPrefix(p, "materials/") {
					p = "materials/" + p
				}
				mats[p] = struct{}{}
			}
		}
		for _, kv := range ent {
			kl := strings.ToLower(kv.Key)
			vl := strings.ToLower(strings.TrimSpace(kv.Val))
			if _, isMatKey := materialKeys[kl]; isMatKey && vl != "" &&
				!strings.HasPrefix(vl, "!") && !allDigits(vl) {
				mp := normAssetPath(kv.Val)
				if !strings.HasPrefix(mp, "materials/") {
					mp = "materials/" + mp
				}
				if strings.HasSuffix(mp, ".spr") {
					mp = mp[:len(mp)-4]
				}
				if !strings.HasSuffix(mp, ".vmt") {
					mp += ".vmt"
				}
				mats[mp] = struct{}{}
			} else if strings.HasSuffix(vl, ".mdl") && kl != "model" {
				models[normAssetPath(kv.Val)] = struct{}{}
			} else if strings.HasSuffix(vl, ".vmt") && kl != "model" {
				mp := normAssetPath(kv.Val)
				if !strings.HasPrefix(mp, "materials/") {
					mp = "materials/" + mp
				}
				mats[mp] = struct{}{}
			}
			if _, isSoundKey := soundKeys[kl]; isSoundKey && kv.Val != "" {
				clean := strings.TrimLeft(kv.Val, soundPrefixChars)
				cl := strings.ToLower(clean)
				if strings.HasSuffix(cl, ".wav") || strings.HasSuffix(cl, ".mp3") {
					p := normAssetPath(clean)
					if !strings.HasPrefix(p, "sound/") {
						p = "sound/" + p
					}
					sounds[p] = struct{}{}
				}
			}
			if (cls == "point_clientcommand" || cls == "point_servercommand") &&
				strings.Contains(strings.ToLower(kv.Val), "r_screenoverlay") {
				if om := screenOverlayRe.FindStringSubmatch(kv.Val); om != nil {
					low := strings.ToLower(om[1])
					if low != "0" && low != "off" && low != `""` {
						ov := normAssetPath(om[1])
						if !strings.HasPrefix(ov, "materials/") {
							ov = "materials/" + ov
						}
						if !strings.HasSuffix(ov, ".vmt") {
							ov += ".vmt"
						}
						mats[ov] = struct{}{}
					}
				}
			}
		}
		if cls == "env_sky" || cls == "worldspawn" {
			if sky := getKV(ent, "skyname"); sky != "" {
				for _, side := range []string{"up", "dn", "lf", "rt", "ft", "bk"} {
					mats[normAssetPath("materials/skybox/"+sky+side+".vmt")] = struct{}{}
					mats[normAssetPath("materials/skybox/"+sky+"_hdr"+side+".vmt")] = struct{}{}
				}
			}
		}
	}
	return models, mats, sounds
}

func allDigits(s string) bool {
	if s == "" {
		return false
	}
	for _, r := range s {
		if r < '0' || r > '9' {
			return false
		}
	}
	return true
}

// renameMapKeyedFiles renames the map-named particle/soundscape files and
// copies the cubemaps, keeping the originals the BSP still points at.
func renameMapKeyedFiles(existing *pakEntries, srcMap, dstMap string, report *portReport) {
	dst := strings.ToLower(dstMap)
	srcs := []string{}
	if srcMap != "" {
		srcs = append(srcs, strings.ToLower(srcMap))
	}
	names := make([]string, 0, len(existing.order))
	names = append(names, existing.order...)
	sort.Strings(names)
	for _, p := range names {
		parts := strings.Split(p, "/")
		if len(parts) >= 4 && parts[0] == "materials" && parts[1] == "maps" {
			found := false
			for _, s := range srcs {
				if s == parts[2] {
					found = true
					break
				}
			}
			if !found {
				srcs = append(srcs, parts[2])
			}
		}
	}
	filtered := srcs[:0]
	for _, s := range srcs {
		if s != "" && s != dst {
			filtered = append(filtered, s)
		}
	}
	srcs = filtered
	if dst == "" || len(srcs) == 0 {
		return
	}

	for _, src := range srcs {
		for _, pair := range [][2]string{
			{"maps/" + src + "_particles.txt", "maps/" + dst + "_particles.txt"},
			{"scripts/soundscapes_" + src + ".txt", "scripts/soundscapes_" + dst + ".txt"},
		} {
			old, new := pair[0], pair[1]
			if existing.has(old) && !existing.has(new) {
				data := existing.get(old)
				delete(existing.data, old)
				existing.put(new, data)
				report.renamedMapFiles++
			}
		}
	}

	newDir := "materials/maps/" + dst + "/"
	for _, src := range srcs {
		oldDir := "materials/maps/" + src + "/"
		for _, p := range sortedStrings(existing.order) {
			if !strings.HasPrefix(p, oldDir) {
				continue
			}
			rel := p[len(oldDir):]
			if !cubemapFileRe.MatchString(rel) {
				continue
			}
			newName := newDir + rel
			if !existing.has(newName) {
				existing.put(newName, existing.get(p))
				report.renamedMapFiles++
			}
		}
	}
}

func sortedStrings(in []string) []string {
	out := append([]string(nil), in...)
	sort.Strings(out)
	return out
}

// ensurePacked returns the bytes for relPath, packing them when a source has
// them. The HL2 fallback reproduces the Python exactly, including the quirk
// that an unshadowed file is returned but not stored.
func ensurePacked(relPath string, existing *pakEntries, css *assetSource, tfVpks, hl2Vpks *vpkSet, report *portReport) []byte {
	p := normAssetPath(relPath)
	if existing.has(p) {
		return existing.get(p)
	}
	if blob := css.read(p); blob != nil {
		existing.put(p, blob)
		report.packedFiles++
		return blob
	}
	if hl2Vpks == nil {
		return nil
	}
	hl2Blob := hl2Vpks.read(p)
	if hl2Blob == nil {
		return nil
	}
	if tfVpks != nil && tfVpks.has(p) && !strings.HasPrefix(p, "materials/tools/") {
		if !bytes.Equal(tfVpks.read(p), hl2Blob) {
			existing.put(p, hl2Blob)
			report.unshadowedFiles++
		}
	}
	return hl2Blob
}

// packMissingAssets crawls the map's dependencies and rewrites LUMP_PAKFILE.
func packMissingAssets(bsp *bspFile, entities []kvList, css *assetSource, report *portReport,
	tfVpks, hl2Vpks *vpkSet, srcMap, dstMap string) error {

	existing, err := readPak(bsp.lumps[lumpPakfile].data)
	if err != nil {
		return err
	}

	// HDR cubemap aliases: CS:S stores LDR only, TF2 looks for the HDR name.
	hdrKeys := make([]string, 0, len(existing.order))
	for _, p := range existing.order {
		if strings.HasPrefix(p, "materials/maps/") && strings.HasSuffix(p, ".vtf") &&
			!strings.HasSuffix(p, ".hdr.vtf") {
			hdrKeys = append(hdrKeys, p)
		}
	}
	for _, p := range hdrKeys {
		hdrP := p[:len(p)-4] + ".hdr.vtf"
		if !existing.has(hdrP) {
			existing.put(hdrP, existing.get(p))
			report.hdrCubemapAliases++
		}
	}

	entModels, entMats, entSounds := collectEntityAssets(entities)
	sprpModels, err := bsp.extractSprpModels()
	if err != nil {
		return err
	}
	allModels := make(map[string]struct{}, len(sprpModels)+len(entModels))
	for m := range sprpModels {
		allModels[m] = struct{}{}
	}
	for m := range entModels {
		allModels[m] = struct{}{}
	}
	brushMats, err := bsp.extractBrushMaterials()
	if err != nil {
		return err
	}
	vmtQueue := make([]string, 0, len(brushMats)+len(entMats))
	for m := range brushMats {
		vmtQueue = append(vmtQueue, m)
	}
	for m := range entMats {
		vmtQueue = append(vmtQueue, m)
	}
	visitedVMts := map[string]struct{}{}

	for _, mdl := range sortedSet(allModels) {
		mdlBytes := ensurePacked(mdl, existing, css, tfVpks, hl2Vpks, report)
		stem := strings.TrimSuffix(mdl, ".mdl")
		for _, ext := range []string{".vvd", ".dx90.vtx", ".dx80.vtx", ".sw.vtx", ".phy"} {
			ensurePacked(stem+ext, existing, css, tfVpks, hl2Vpks, report)
		}
		if mdlBytes != nil {
			vmtQueue = append(vmtQueue, parseMdlMaterials(mdlBytes)...)
		}
	}

	for len(vmtQueue) > 0 {
		vmtPath := normAssetPath(vmtQueue[len(vmtQueue)-1])
		vmtQueue = vmtQueue[:len(vmtQueue)-1]
		if _, seen := visitedVMts[vmtPath]; seen {
			continue
		}
		visitedVMts[vmtPath] = struct{}{}
		vmtBytes := ensurePacked(vmtPath, existing, css, tfVpks, hl2Vpks, report)
		if vmtBytes == nil {
			continue
		}
		for dep := range parseVMTDependencies(vmtBytes) {
			if strings.HasSuffix(dep, ".vmt") {
				vmtQueue = append(vmtQueue, dep)
			} else {
				ensurePacked(dep, existing, css, tfVpks, hl2Vpks, report)
			}
		}
	}

	for _, snd := range sortedSet(entSounds) {
		ensurePacked(snd, existing, css, tfVpks, hl2Vpks, report)
	}

	renameMapKeyedFiles(existing, srcMap, dstMap, report)

	raw, err := writePak(existing)
	if err != nil {
		return err
	}
	bsp.lumps[lumpPakfile].data = raw
	bsp.lumps[lumpPakfile].fourCC = [4]byte{}
	return nil
}

// loadShadowSources opens TF2's own tf/ VPKs and the hl2/ VPKs CS:S also mounts.
func loadShadowSources(tf2Root string) (tf, hl2 *vpkSet, closeAll func(), err error) {
	if tf2Root == "" {
		return nil, nil, func() {}, nil
	}
	glob := func(dir string) ([]string, error) {
		matches, err := filepath.Glob(filepath.Join(dir, "*_dir.vpk"))
		if err != nil {
			return nil, err
		}
		sort.Strings(matches)
		return matches, nil
	}
	tfDirs, err := glob(filepath.Join(tf2Root, "tf"))
	if err != nil {
		return nil, nil, func() {}, err
	}
	hl2Dirs, err := glob(filepath.Join(tf2Root, "hl2"))
	if err != nil {
		return nil, nil, func() {}, err
	}
	tfSet, err := openVPKSet(tfDirs)
	if err != nil {
		return nil, nil, func() {}, err
	}
	hl2Set, err := openVPKSet(hl2Dirs)
	if err != nil {
		tfSet.close()
		return nil, nil, func() {}, err
	}
	closeAll = func() {
		tfSet.close()
		hl2Set.close()
	}
	return tfSet, hl2Set, closeAll, nil
}

// statFile is a tiny helper used by audit_missing for loose files.
func statFile(path string) bool {
	st, err := os.Stat(path)
	return err == nil && !st.IsDir()
}

var _ = fmt.Sprintf
