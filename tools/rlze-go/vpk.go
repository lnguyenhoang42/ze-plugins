package main

// vpk.go - a small read-only VPK reader.
//
// The Python tools use the third-party "vpk" package; a static Go binary cannot
// depend on that, so the format is read here directly. v1 and v2 directory
// files are supported, including entries embedded in the directory file and
// entries stored in numbered <pak>_NNN.vpk siblings.

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

const vpkSignature = 0x55aa1234

// vpkEntry is one tree entry.
type vpkEntry struct {
	path         string
	preload      []byte
	archiveIndex uint16
	offset       uint32
	length       uint32
}

// vpkArchive is an opened *_dir.vpk.
type vpkArchive struct {
	dir      string
	prefix   string // "<pak>" of "<pak>_dir.vpk", used for the numbered siblings
	file     *os.File
	dataBase int64
	entries  map[string]*vpkEntry
	order    []string
}

// openVPK parses the directory tree of path. The file stays open for embedded
// entries; archive siblings are opened on demand.
func openVPK(path string) (*vpkArchive, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	fail := func(err error) (*vpkArchive, error) {
		f.Close()
		return nil, err
	}

	var head [28]byte
	n, err := io.ReadFull(f, head[:12])
	if err != nil || n < 12 {
		return fail(fmt.Errorf("vpk %s: short header", path))
	}
	sig := binary.LittleEndian.Uint32(head[0:4])
	if sig != vpkSignature {
		return fail(fmt.Errorf("vpk %s: bad signature %#x", path, sig))
	}
	version := binary.LittleEndian.Uint32(head[4:8])
	treeSize := int64(binary.LittleEndian.Uint32(head[8:12]))
	headerSize := int64(12)
	switch version {
	case 1:
	case 2:
		if _, err := io.ReadFull(f, head[12:28]); err != nil {
			return fail(fmt.Errorf("vpk %s: short v2 header", path))
		}
		headerSize = 28
	default:
		return fail(fmt.Errorf("vpk %s: unsupported version %d", path, version))
	}

	tree := make([]byte, treeSize)
	if _, err := f.ReadAt(tree, headerSize); err != nil {
		return fail(fmt.Errorf("vpk %s: reading tree: %w", path, err))
	}

	a := &vpkArchive{
		dir:      filepath.Dir(path),
		prefix:   strings.TrimSuffix(filepath.Base(path), "_dir.vpk"),
		file:     f,
		dataBase: headerSize + treeSize,
		entries:  make(map[string]*vpkEntry, 4096),
	}
	pos := 0
	readStr := func() (string, bool) {
		if pos >= len(tree) {
			return "", false
		}
		i := bytes.IndexByte(tree[pos:], 0)
		if i < 0 {
			return "", false
		}
		s := string(tree[pos : pos+i])
		pos += i + 1
		return s, true
	}

	for {
		ext, ok := readStr()
		if !ok {
			return fail(fmt.Errorf("vpk %s: truncated tree", path))
		}
		if ext == "" {
			break
		}
		for {
			dir, ok := readStr()
			if !ok {
				return fail(fmt.Errorf("vpk %s: truncated tree (dir)", path))
			}
			if dir == "" {
				break
			}
			dir = filepath.ToSlash(dir)
			for {
				name, ok := readStr()
				if !ok {
					return fail(fmt.Errorf("vpk %s: truncated tree (name)", path))
				}
				if name == "" {
					break
				}
				if pos+18 > len(tree) {
					return fail(fmt.Errorf("vpk %s: truncated entry", path))
				}
				preloadLen := int(binary.LittleEndian.Uint16(tree[pos+4 : pos+6]))
				archiveIndex := binary.LittleEndian.Uint16(tree[pos+6 : pos+8])
				offset := binary.LittleEndian.Uint32(tree[pos+8 : pos+12])
				length := binary.LittleEndian.Uint32(tree[pos+12 : pos+16])
				pos += 18
				if pos+preloadLen > len(tree) {
					return fail(fmt.Errorf("vpk %s: truncated preload", path))
				}
				rel := name + "." + ext
				if dir != " " && dir != "" {
					rel = dir + "/" + rel
				}
				e := &vpkEntry{
					path:         normAssetPath(rel),
					preload:      append([]byte(nil), tree[pos:pos+preloadLen]...),
					archiveIndex: archiveIndex,
					offset:       offset,
					length:       length,
				}
				pos += preloadLen
				a.entries[e.path] = e
				a.order = append(a.order, e.path)
			}
		}
	}
	return a, nil
}

func (a *vpkArchive) close() {
	if a != nil && a.file != nil {
		a.file.Close()
	}
}

// has reports whether the archive contains relPath (normalised).
func (a *vpkArchive) has(relPath string) bool {
	_, ok := a.entries[normAssetPath(relPath)]
	return ok
}

// read returns the file bytes, or nil when absent or unreadable. A dedicated
// server can ship an index without every numbered archive, so a missing
// archive is not an error.
func (a *vpkArchive) read(relPath string) []byte {
	e, ok := a.entries[normAssetPath(relPath)]
	if !ok {
		return nil
	}
	out := make([]byte, 0, int(e.length)+len(e.preload))
	out = append(out, e.preload...)
	if e.length == 0 {
		return out
	}
	var f *os.File
	if e.archiveIndex == 0x7fff {
		f = a.file
	} else {
		p := filepath.Join(a.dir, fmt.Sprintf("%s_%03d.vpk", a.prefix, e.archiveIndex))
		var err error
		f, err = os.Open(p)
		if err != nil {
			return nil
		}
		defer f.Close()
	}
	base := int64(e.offset)
	if e.archiveIndex == 0x7fff {
		base += a.dataBase
	}
	body := make([]byte, e.length)
	if _, err := f.ReadAt(body, base); err != nil {
		return nil
	}
	return append(out, body...)
}

// paths lists every entry, in tree order.
func (a *vpkArchive) paths() []string { return a.order }

// vpkSet is a first-match-wins lookup over several *_dir.vpk files.
type vpkSet struct {
	paks  []*vpkArchive
	index map[string]int
	order []string
}

// openVPKSet opens every directory file given, in that order.
func openVPKSet(dirVpks []string) (*vpkSet, error) {
	s := &vpkSet{index: make(map[string]int, 4096)}
	for _, path := range dirVpks {
		a, err := openVPK(path)
		if err != nil {
			return nil, err
		}
		n := len(s.paks)
		s.paks = append(s.paks, a)
		for _, p := range a.paths() {
			if _, seen := s.index[p]; !seen {
				s.index[p] = n
				s.order = append(s.order, p)
			}
		}
	}
	return s, nil
}

func (s *vpkSet) close() {
	if s == nil {
		return
	}
	for _, a := range s.paks {
		a.close()
	}
}

func (s *vpkSet) has(relPath string) bool {
	if s == nil {
		return false
	}
	_, ok := s.index[normAssetPath(relPath)]
	return ok
}

func (s *vpkSet) read(relPath string) []byte {
	if s == nil {
		return nil
	}
	i, ok := s.index[normAssetPath(relPath)]
	if !ok {
		return nil
	}
	return s.paks[i].read(relPath)
}

func (s *vpkSet) paths() []string { return s.order }

// assetSource is a cstrike_pak_dir.vpk or an extracted cstrike/ folder.
type assetSource struct {
	root string
	pak  *vpkArchive
}

func openAssetSource(path string) (*assetSource, error) {
	src := &assetSource{}
	if path == "" {
		return src, nil
	}
	st, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	if st.IsDir() {
		src.root = path
		return src, nil
	}
	pak, err := openVPK(path)
	if err != nil {
		return nil, err
	}
	src.pak = pak
	return src, nil
}

func (s *assetSource) read(relPath string) []byte {
	p := normAssetPath(relPath)
	if s.pak != nil {
		return s.pak.read(p)
	}
	if s.root != "" {
		fp := filepath.Join(s.root, filepath.FromSlash(p))
		if st, err := os.Stat(fp); err == nil && !st.IsDir() {
			if b, err := os.ReadFile(fp); err == nil {
				return b
			}
		}
	}
	return nil
}
