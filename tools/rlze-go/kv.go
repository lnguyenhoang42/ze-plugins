// kv.go - minimal Valve KeyValues reader.
//
// This is a deliberate transcription of TOKEN_RE / parse_kv in
// tools/validate_profiles.py, down to the line numbers in its error messages,
// so both implementations report the same text. It works on runes, not bytes,
// because Python's len() counts characters and its checks compare lengths
// against the plugin's buffer sizes.
package main

import (
	"fmt"
	"strings"
	"unicode"
)

// kvValue is either a scalar string or a nested block. Python models the same
// thing as a plain str or a list of (key, value, line) tuples.
type kvValue struct {
	str   string
	blk   []kvEntry
	isBlk bool
}

// kvEntry is one (key, value, line) tuple. line is the line of the key token,
// which is what every error message in validate_profiles.py reports.
type kvEntry struct {
	key  string
	val  kvValue
	line int
}

// kvToken is a tokenised atom: a string, "{" or "}".
type kvToken struct {
	kind string // "str", "{" or "}"
	val  string
	line int
}

// kvLineAt is text.count("\n", 0, pos) + 1 - the same formula, on the same
// offsets, as the Python.
func kvLineAt(r []rune, pos int) int {
	return 1 + strings.Count(string(r[:pos]), "\n")
}

// tokenizeText is TOKEN_RE applied repeatedly. The Python records a token's
// line as the position where the match *starts*, i.e. before the leading
// whitespace, so a token that follows a newline is reported on the previous
// line. That is reproduced here rather than "fixed": the Python is the oracle
// for this port, and the parity test compares the output verbatim.
func tokenizeText(text string) ([]kvToken, error) {
	r := []rune(text)
	var toks []kvToken
	pos := 0
	for pos < len(r) {
		start := pos
		for pos < len(r) && unicode.IsSpace(r[pos]) {
			pos++
		}
		if pos == len(r) {
			// Trailing whitespace: the Python match is whitespace only, so it
			// appends no token and the loop ends.
			break
		}
		line := kvLineAt(r, start)

		switch {
		case r[pos] == '/' && pos+1 < len(r) && r[pos+1] == '/':
			// //[^\n]*\n? - the comment is consumed, but never appended.
			for pos < len(r) && r[pos] != '\n' {
				pos++
			}
			if pos < len(r) {
				pos++
			}

		case r[pos] == '"':
			// "((?:[^"\\]|\\.)*)" - the captured value keeps its backslashes.
			pos++
			begin := pos
			closed := false
			for pos < len(r) {
				switch {
				case r[pos] == '\\':
					// \\. needs a following character other than a newline.
					if pos+1 >= len(r) || r[pos+1] == '\n' {
						return nil, fmt.Errorf("bad token at line %d", kvLineAt(r, start))
					}
					pos += 2
				case r[pos] == '"':
					closed = true
				default:
					pos++
				}
				if closed {
					break
				}
			}
			if !closed {
				return nil, fmt.Errorf("bad token at line %d", kvLineAt(r, start))
			}
			toks = append(toks, kvToken{"str", string(r[begin:pos]), line})
			pos++ // closing quote

		case r[pos] == '{' || r[pos] == '}':
			toks = append(toks, kvToken{string(r[pos]), string(r[pos]), line})
			pos++

		default:
			// ([^\s{}"]+)
			begin := pos
			for pos < len(r) && !unicode.IsSpace(r[pos]) &&
				r[pos] != '{' && r[pos] != '}' && r[pos] != '"' {
				pos++
			}
			if pos == begin {
				return nil, fmt.Errorf("bad token at line %d", line)
			}
			toks = append(toks, kvToken{"str", string(r[begin:pos]), line})
		}
	}
	return toks, nil
}

// parseKV returns the root section name and its entries. The error strings are
// the ones parse_kv raises.
func parseKV(text string) (string, []kvEntry, error) {
	toks, err := tokenizeText(text)
	if err != nil {
		return "", nil, err
	}

	const startError = `file must start with "MapProfile" {`
	i := 0
	if i >= len(toks) || toks[i].kind != "str" {
		return "", nil, fmt.Errorf("%s", startError)
	}
	name := toks[i].val
	i++
	if i >= len(toks) || toks[i].kind != "{" {
		return "", nil, fmt.Errorf("%s", startError)
	}
	i++

	body, _, err := parseKVBlock(toks, i)
	if err != nil {
		return "", nil, err
	}
	return name, body, nil
}

func parseKVBlock(toks []kvToken, i int) ([]kvEntry, int, error) {
	var out []kvEntry
	for i < len(toks) {
		t := toks[i]
		if t.kind == "}" {
			return out, i + 1, nil
		}
		if t.kind != "str" {
			return nil, i, fmt.Errorf("line %d: expected a key, got '%s'", t.line, t.val)
		}
		i++
		if i >= len(toks) {
			return nil, i, fmt.Errorf("line %d: key '%s' has no value", t.line, t.val)
		}
		nxt := toks[i]
		switch nxt.kind {
		case "{":
			blk, next, err := parseKVBlock(toks, i+1)
			if err != nil {
				return nil, next, err
			}
			out = append(out, kvEntry{key: t.val, val: kvValue{blk: blk, isBlk: true}, line: t.line})
			i = next
		case "str":
			out = append(out, kvEntry{key: t.val, val: kvValue{str: nxt.val}, line: t.line})
			i++
		default: // "}"
			return nil, i, fmt.Errorf("line %d: unexpected '}'", nxt.line)
		}
	}
	return nil, i, fmt.Errorf("missing closing '}'")
}
