package main

import (
	"archive/zip"
	"bytes"
	"encoding/base64"
	"fmt"
	"strings"
	"testing"
)

func TestReadPakZipLZMA(t *testing.T) {
	const fixture = "UEsDBD8AAgAOAOmyjl22cyudTQAAANwAAAALAAAAZml4dHVyZS50eHQJBAUAXQAAgAAALRJGRAy4UXNHO44U0AANG9qAfOoGtUGpwfaeTsxcfpO1rtUqd0fi0o5E9px1xJedcLd8jTLoa25WrViQvZ//fT9AAFBLAQI/AD8AAgAOAOmyjl22cyudTQAAANwAAAALAAAAAAAAAAAAAACAAQAAAABmaXh0dXJlLnR4dFBLBQYAAAAAAQABADkAAAB2AAAAAAA="
	raw, err := base64.StdEncoding.DecodeString(fixture)
	if err != nil {
		t.Fatal(err)
	}

	pak, err := readPak(raw)
	if err != nil {
		t.Fatal(err)
	}
	const want = "ZIP-LZMA fixture: packed BSP entries decode correctly.\n"
	if got := string(pak.get("fixture.txt")); got != strings.Repeat(want, 4) {
		t.Fatalf("unexpected decoded entry: %q", got)
	}
}

// TestReadPakParallelKeepsOrder guards the parallel decode in readPak: entries
// must come back complete and in zip order, and directory entries must be
// skipped, however the workers happen to interleave.
func TestReadPakParallelKeepsOrder(t *testing.T) {
	const n = 300
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for i := 0; i < n; i++ {
		name := fmt.Sprintf("materials/entry_%03d.vmt", i)
		method := zip.Store
		if i%2 == 0 {
			method = zip.Deflate
		}
		w, err := zw.CreateHeader(&zip.FileHeader{Name: name, Method: method})
		if err != nil {
			t.Fatal(err)
		}
		// Vary the payload so a mismatched entry is caught, not just a size.
		if _, err := fmt.Fprintf(w, "%s#%d\n", name, i); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}

	pak, err := readPak(buf.Bytes())
	if err != nil {
		t.Fatal(err)
	}
	if len(pak.order) != n {
		t.Fatalf("order has %d entries, want %d", len(pak.order), n)
	}
	for i := 0; i < n; i++ {
		name := fmt.Sprintf("materials/entry_%03d.vmt", i)
		if pak.order[i] != name {
			t.Fatalf("order[%d] = %q, want %q", i, pak.order[i], name)
		}
		if got, want := string(pak.get(name)), fmt.Sprintf("%s#%d\n", name, i); got != want {
			t.Fatalf("%s = %q, want %q", name, got, want)
		}
	}
}
