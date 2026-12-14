package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// Port of the BSPFile container in tools/css2tf2_porter.py (section 1).
// Byte-for-byte parity matters: save() reproduces the Python layout exactly.

const (
	headerMagic   = "VBSP"
	headerLumps   = 64
	lumpEntities  = 0
	lumpGameLump  = 35
	lumpPakFile   = 40
	lumpTexString = 43 // LUMP_TEXDATA_STRING_DATA
	gameLumpSprp  = 0x73707270
)

// lumpEntry mirrors the Python dataclass, including the mutable data buffer.
type lumpEntry struct {
	fileOfs int32
	fileLen int32
	version int32
	fourCC  [4]byte
	data    []byte
}

func (l lumpEntry) empty() bool { return len(l.data) == 0 }

// bspFile is the whole container: 64 lumps plus the map revision.
type bspFile struct {
	version     int32
	mapRevision int32
	lumps       [headerLumps]lumpEntry
}

// parseBSP reads the header and slices every lump out of raw.
func parseBSP(raw []byte) (*bspFile, error) {
	minSize := 8 + headerLumps*16 + 4
	if len(raw) < minSize {
		return nil, fmt.Errorf("truncated BSP: %d bytes is shorter than the header", len(raw))
	}
	magic := string(raw[0:4])
	version := int32(binary.LittleEndian.Uint32(raw[4:8]))
	if magic != headerMagic || (version != 19 && version != 20) {
		return nil, fmt.Errorf("unsupported BSP header: magic=%q, version=%d", magic, version)
	}

	b := &bspFile{version: version}
	offset := 8
	for i := 0; i < headerLumps; i++ {
		e := lumpEntry{
			fileOfs: int32(binary.LittleEndian.Uint32(raw[offset:])),
			fileLen: int32(binary.LittleEndian.Uint32(raw[offset+4:])),
			version: int32(binary.LittleEndian.Uint32(raw[offset+8:])),
		}
		copy(e.fourCC[:], raw[offset+12:offset+16])
		if e.fileLen > 0 {
			if e.fileOfs < 0 || int(e.fileOfs)+int(e.fileLen) > len(raw) {
				return nil, fmt.Errorf("truncated or corrupt BSP: lump %d (%d+%d) is past the end of the file (%d bytes)",
					i, e.fileOfs, e.fileLen, len(raw))
			}
			e.data = raw[e.fileOfs : int(e.fileOfs)+int(e.fileLen)]
		}
		b.lumps[i] = e
		offset += 16
	}
	b.mapRevision = int32(binary.LittleEndian.Uint32(raw[offset:]))
	return b, nil
}

// parseBSPFile is the file-path convenience wrapper used by the CLI.
func parseBSPFile(path string) (*bspFile, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return parseBSP(raw)
}

// readLumpUncompressed returns the lump, unpacking Valve LZMA in place and
// clearing the fourCC the same way the Python does.
func (b *bspFile) readLumpUncompressed(idx int) ([]byte, error) {
	l := &b.lumps[idx]
	unpacked, wasLZMA, err := maybeDecompressValveLZMA(l.data)
	if err != nil {
		return nil, err
	}
	if wasLZMA {
		l.data = unpacked
		l.fourCC = [4]byte{}
	}
	return l.data, nil
}

// relocateGamelump shifts the absolute offsets of lump-35 children.
func (b *bspFile) relocateGamelump(oldBase, newBase int32) {
	l := &b.lumps[lumpGameLump]
	if len(l.data) < 4 || oldBase == newBase {
		return
	}
	raw := append([]byte(nil), l.data...)
	count := int(int32(binary.LittleEndian.Uint32(raw[0:4])))
	delta := newBase - oldBase
	pos := 4
	for i := 0; i < count; i++ {
		if pos+16 > len(raw) {
			break
		}
		fileOfs := int32(binary.LittleEndian.Uint32(raw[pos+8 : pos+12]))
		if fileOfs > 0 {
			binary.LittleEndian.PutUint32(raw[pos+8:pos+12], uint32(fileOfs+delta))
		}
		pos += 16
	}
	l.data = raw
}

// extractSprpModels reads the StaticPropDictLump fixed 128-byte names.
func (b *bspFile) extractSprpModels() (map[string]struct{}, error) {
	models := make(map[string]struct{})
	l := b.lumps[lumpGameLump]
	raw := l.data
	if len(raw) < 4 {
		return models, nil
	}
	oldBase := l.fileOfs
	count := int(int32(binary.LittleEndian.Uint32(raw[0:4])))

	type glEntry struct {
		gid     int32
		flags   uint16
		fileOfs int32
		fileLen int32
	}
	entries := make([]glEntry, 0, count)
	pos := 4
	for i := 0; i < count; i++ {
		if pos+16 > len(raw) {
			break
		}
		entries = append(entries, glEntry{
			gid:     int32(binary.LittleEndian.Uint32(raw[pos:])),
			flags:   binary.LittleEndian.Uint16(raw[pos+4:]),
			fileOfs: int32(binary.LittleEndian.Uint32(raw[pos+8:])),
			fileLen: int32(binary.LittleEndian.Uint32(raw[pos+12:])),
		})
		pos += 16
	}

	for i, e := range entries {
		if e.gid != gameLumpSprp || e.fileOfs <= 0 {
			continue
		}
		relStart := int(e.fileOfs - oldBase)
		if relStart < 0 || relStart > len(raw) {
			continue
		}
		var sprp []byte
		if e.flags&1 != 0 {
			nextOfs := int32(len(raw)) + oldBase
			for _, n := range entries[i+1:] {
				if n.fileOfs > e.fileOfs {
					nextOfs = n.fileOfs
					break
				}
			}
			end := int(nextOfs - oldBase)
			if end > len(raw) {
				end = len(raw)
			}
			if end < relStart {
				end = len(raw)
			}
			var derr error
			sprp, _, derr = maybeDecompressValveLZMA(raw[relStart:end])
			if derr != nil {
				return nil, derr
			}
		} else {
			end := relStart + int(e.fileLen)
			if end > len(raw) {
				end = len(raw)
			}
			sprp = raw[relStart:end]
		}

		if len(sprp) >= 4 {
			dictEntries := int(int32(binary.LittleEndian.Uint32(sprp[0:4])))
			for d := 0; d < dictEntries; d++ {
				start := 4 + d*128
				if start+128 > len(sprp) {
					break
				}
				if name := cstr(sprp[start : start+128]); name != "" {
					models[normAssetPath(name)] = struct{}{}
				}
			}
		}
	}
	return models, nil
}

// extractBrushMaterials turns the texdata string table into material paths.
func (b *bspFile) extractBrushMaterials() (map[string]struct{}, error) {
	mats := make(map[string]struct{})
	raw, err := b.readLumpUncompressed(lumpTexString)
	if err != nil {
		return nil, err
	}
	if len(raw) == 0 {
		return mats, nil
	}
	for _, item := range bytes.Split(raw, []byte{0}) {
		if len(item) == 0 {
			continue
		}
		p := normAssetPath(latin1(item))
		if !strings.HasPrefix(p, "materials/") {
			p = "materials/" + p
		}
		if !strings.HasSuffix(p, ".vmt") {
			p += ".vmt"
		}
		mats[p] = struct{}{}
	}
	return mats, nil
}

// save serialises the container with the Python's exact layout: 1036-byte
// header, then each non-empty lump 4-byte aligned in index order.
func (b *bspFile) save() []byte {
	headerSize := 8 + headerLumps*16 + 4
	out := make([]byte, headerSize)
	oldGlOfs := b.lumps[lumpGameLump].fileOfs

	for idx := 0; idx < headerLumps; idx++ {
		l := &b.lumps[idx]
		if l.empty() {
			l.fileOfs = 0
			l.fileLen = 0
			continue
		}
		if pad := (-len(out)) & 3; pad != 0 {
			out = append(out, make([]byte, pad)...)
		}
		newOfs := int32(len(out))
		if idx == lumpGameLump {
			b.relocateGamelump(oldGlOfs, newOfs)
		}
		l.fileOfs = newOfs
		l.fileLen = int32(len(l.data))
		out = append(out, l.data...)
	}

	copy(out[0:4], []byte(headerMagic))
	binary.LittleEndian.PutUint32(out[4:8], uint32(b.version))
	pos := 8
	for idx := 0; idx < headerLumps; idx++ {
		l := b.lumps[idx]
		binary.LittleEndian.PutUint32(out[pos:], uint32(l.fileOfs))
		binary.LittleEndian.PutUint32(out[pos+4:], uint32(l.fileLen))
		binary.LittleEndian.PutUint32(out[pos+8:], uint32(l.version))
		copy(out[pos+12:pos+16], l.fourCC[:])
		pos += 16
	}
	binary.LittleEndian.PutUint32(out[pos:], uint32(b.mapRevision))
	return out
}

// saveTo writes save() to disk, creating parent directories.
func (b *bspFile) saveTo(path string) error {
	if dir := filepath.Dir(path); dir != "" && dir != "." {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	return os.WriteFile(path, b.save(), 0o644)
}

// cstr returns the bytes before the first NUL, as latin-1.
func cstr(blob []byte) string {
	if i := bytes.IndexByte(blob, 0); i >= 0 {
		return latin1(blob[:i])
	}
	return latin1(blob)
}

// latin1 maps bytes 1:1 to runes, matching Python's decode("latin1").
func latin1(b []byte) string {
	var sb strings.Builder
	sb.Grow(len(b))
	for _, c := range b {
		sb.WriteRune(rune(c))
	}
	return sb.String()
}

// normAssetPath lower-cases and normalises separator noise like the Python.
func normAssetPath(p string) string {
	p = strings.ReplaceAll(p, "\\", "/")
	p = strings.TrimSpace(p)
	for strings.Contains(p, "//") {
		p = strings.ReplaceAll(p, "//", "/")
	}
	for strings.HasPrefix(p, "./") || strings.HasPrefix(p, "/") {
		if strings.HasPrefix(p, "./") {
			p = p[2:]
		} else {
			p = p[1:]
		}
	}
	return strings.ToLower(p)
}

// sortedSet is a test helper: deterministic iteration over a set.
func sortedSet(m map[string]struct{}) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}
