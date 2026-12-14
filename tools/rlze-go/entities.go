package main

import (
	"regexp"
	"strings"
)

// Port of the lossless entity lump parser/serialiser (section 2 of the porter).

// kvList is one entity: an ordered list of key/value pairs. Order matters, it
// is part of the output.
type kvList []kvPair

type kvPair struct {
	Key string
	Val string
}

var (
	entBlockRe = regexp.MustCompile(`(?s)\{([^{}]*)\}`)
	kvPairRe   = regexp.MustCompile(`"([^"]*)"\s*"([^"]*)"`)
)

// getKV is case-insensitive on the key, like the Python.
func getKV(ent kvList, key string) string {
	kLow := strings.ToLower(key)
	for _, kv := range ent {
		if strings.ToLower(kv.Key) == kLow {
			return kv.Val
		}
	}
	return ""
}

// getKVDefault mirrors get_kv(ent, key, default).
func getKVDefault(ent kvList, key, def string) string {
	kLow := strings.ToLower(key)
	for _, kv := range ent {
		if strings.ToLower(kv.Key) == kLow {
			return kv.Val
		}
	}
	return def
}

// setKV updates the first case-insensitive match in place, else appends.
func setKV(ent *kvList, key, val string) {
	kLow := strings.ToLower(key)
	e := *ent
	for i := range e {
		if strings.ToLower(e[i].Key) == kLow {
			e[i].Val = val
			return
		}
	}
	*ent = append(*ent, kvPair{key, val})
}

// delKV removes every case-insensitive match, preserving the rest.
func delKV(ent *kvList, key string) {
	kLow := strings.ToLower(key)
	e := *ent
	out := make(kvList, 0, len(e))
	for _, kv := range e {
		if strings.ToLower(kv.Key) != kLow {
			out = append(out, kv)
		}
	}
	*ent = out
}

// hasIO reports whether any key starts with "on" (an entity output).
func hasIO(ent kvList) bool {
	for _, kv := range ent {
		if strings.HasPrefix(strings.ToLower(kv.Key), "on") {
			return true
		}
	}
	return false
}

// parseEntities reproduces parse_entities: find { ... } blocks, then the KV
// pairs inside them, skipping blocks that hold no pairs.
func parseEntities(rawLump []byte) []kvList {
	text := cstr(rawLump)
	entities := make([]kvList, 0, 256)
	for _, m := range entBlockRe.FindAllStringSubmatch(text, -1) {
		pairs := kvPairRe.FindAllStringSubmatch(m[1], -1)
		if len(pairs) == 0 {
			continue
		}
		ent := make(kvList, 0, len(pairs))
		for _, p := range pairs {
			ent = append(ent, kvPair{Key: p[1], Val: p[2]})
		}
		entities = append(entities, ent)
	}
	return entities
}

// serializeEntities reproduces serialize_entities byte for byte, including the
// trailing newline and NUL terminator.
func serializeEntities(entities []kvList) []byte {
	var sb strings.Builder
	for _, ent := range entities {
		sb.WriteString("{")
		sb.WriteString("\n")
		for _, kv := range ent {
			sb.WriteString(`"`)
			sb.WriteString(kv.Key)
			sb.WriteString(`" "`)
			sb.WriteString(kv.Val)
			sb.WriteString(`"`)
			sb.WriteString("\n")
		}
		sb.WriteString("}")
		sb.WriteString("\n")
	}
	sb.WriteString("\x00")
	return []byte(latin1Bytes(sb.String()))
}

// latin1Bytes encodes a Go string back to bytes 1:1, matching encode("latin1").
func latin1Bytes(s string) []byte {
	out := make([]byte, 0, len(s))
	for _, r := range s {
		if r > 0xFF {
			// Python's latin1 encoder would raise here; keep it deterministic.
			out = append(out, '?')
			continue
		}
		out = append(out, byte(r))
	}
	return out
}
