package main

import (
	"bytes"
	"encoding/binary"
	"os"
	"path/filepath"
	"testing"
)

func TestVPKReadExternalArchiveUsesDirectoryPrefix(t *testing.T) {
	dir := t.TempDir()
	dirPath := filepath.Join(dir, "pak_dir.vpk")
	archivePath := filepath.Join(dir, "pak_000.vpk")
	payload := []byte("external VPK payload")

	if err := os.WriteFile(archivePath, payload, 0o644); err != nil {
		t.Fatal(err)
	}

	var tree bytes.Buffer
	tree.WriteString("txt\x00 \x00asset\x00")
	_ = binary.Write(&tree, binary.LittleEndian, uint32(0)) // CRC32
	_ = binary.Write(&tree, binary.LittleEndian, uint16(0)) // preload length
	_ = binary.Write(&tree, binary.LittleEndian, uint16(0)) // archive index
	_ = binary.Write(&tree, binary.LittleEndian, uint32(0)) // archive offset
	_ = binary.Write(&tree, binary.LittleEndian, uint32(len(payload)))
	_ = binary.Write(&tree, binary.LittleEndian, uint16(0xffff)) // entry terminator
	tree.WriteByte(0)                                            // end names
	tree.WriteByte(0)                                            // end directories
	tree.WriteByte(0)                                            // end extensions

	var dirVPK bytes.Buffer
	_ = binary.Write(&dirVPK, binary.LittleEndian, uint32(vpkSignature))
	_ = binary.Write(&dirVPK, binary.LittleEndian, uint32(1))
	_ = binary.Write(&dirVPK, binary.LittleEndian, uint32(tree.Len()))
	dirVPK.Write(tree.Bytes())
	if err := os.WriteFile(dirPath, dirVPK.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}

	pak, err := openVPK(dirPath)
	if err != nil {
		t.Fatal(err)
	}
	defer pak.close()

	got := pak.read("asset.txt")
	if !bytes.Equal(got, payload) {
		t.Fatalf("read asset.txt = %q, want %q", got, payload)
	}
}
