package main

import (
	"encoding/base64"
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
