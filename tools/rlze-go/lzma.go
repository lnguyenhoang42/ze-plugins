package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"

	"github.com/ulikunitz/xz/lzma"
)

// maybeDecompressValveLZMA unpacks Valve's lump header, which is not the classic
// .lzma header: 4-byte "LZMA" magic, uint32 realSize, uint32 compressedSize,
// then the 5 property bytes and the raw stream. Reassembling
// props + uint64(realSize) + stream gives a classic .lzma stream, which is what
// the Python does with lzma.FORMAT_ALONE.
func maybeDecompressValveLZMA(data []byte) ([]byte, bool, error) {
	if len(data) < 17 || string(data[:4]) != "LZMA" {
		return data, false, nil
	}
	realSize := binary.LittleEndian.Uint32(data[4:8])
	compSize := binary.LittleEndian.Uint32(data[8:12])
	props := data[12:17]

	end := 17 + int(compSize)
	if end > len(data) {
		end = len(data)
	}

	blob := make([]byte, 0, 17+8+len(data))
	blob = append(blob, props...)
	var sizeBuf [8]byte
	binary.LittleEndian.PutUint64(sizeBuf[:], uint64(realSize))
	blob = append(blob, sizeBuf[:]...)
	blob = append(blob, data[17:end]...)

	r, err := lzma.NewReader(bytes.NewReader(blob))
	if err != nil {
		return nil, false, fmt.Errorf("valve lzma: header: %w", err)
	}
	out, err := io.ReadAll(r)
	if err != nil {
		return nil, false, fmt.Errorf("valve lzma: body: %w", err)
	}
	return out, true, nil
}
