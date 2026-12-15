package main

// audit_json.go - the order-preserving JSON writer the audit collector needs.
//
// Python's json.dumps keeps dict insertion order and the default separators
// (", " and ": "), and that is what the audit JSON on disk looks like. Go maps
// are unordered and encoding/json sorts keys, so the collector builds its
// documents from jObject/jArray nodes and renders them the Python way: same key
// order, same spacing, same number and string escaping.

import (
	"fmt"
	"math"
	"strconv"
	"strings"
	"unicode/utf16"
)

// jObject is an ordered JSON object. Pairs are key, value, key, value...
type jObject struct{ pairs []any }

// jArray is a JSON array.
type jArray []any

func obj(pairs ...any) jObject { return jObject{pairs: pairs} }
func arr(items ...any) jArray  { return jArray(items) }

// value returns the member stored under key, or nil.
func (o jObject) value(key string) any {
	for i := 0; i+1 < len(o.pairs); i += 2 {
		if fmt.Sprint(o.pairs[i]) == key {
			return o.pairs[i+1]
		}
	}
	return nil
}

// marshalPy renders v the way Python's json.dumps does with default arguments.
func marshalPy(v any) string {
	var b strings.Builder
	writeJSON(&b, v)
	return b.String()
}

func writeJSON(b *strings.Builder, v any) {
	switch t := v.(type) {
	case nil:
		b.WriteString("null")
	case jObject:
		b.WriteByte('{')
		for i := 0; i+1 < len(t.pairs); i += 2 {
			if i > 0 {
				b.WriteString(", ")
			}
			pyQuote(b, fmt.Sprint(t.pairs[i]))
			b.WriteString(": ")
			writeJSON(b, t.pairs[i+1])
		}
		b.WriteByte('}')
	case *jObject:
		writeJSON(b, *t)
	case jArray:
		b.WriteByte('[')
		for i, item := range t {
			if i > 0 {
				b.WriteString(", ")
			}
			writeJSON(b, item)
		}
		b.WriteByte(']')
	case []any:
		writeJSON(b, jArray(t))
	case []jArray:
		b.WriteByte('[')
		for i, item := range t {
			if i > 0 {
				b.WriteString(", ")
			}
			writeJSON(b, item)
		}
		b.WriteByte(']')
	case []string:
		b.WriteByte('[')
		for i, item := range t {
			if i > 0 {
				b.WriteString(", ")
			}
			pyQuote(b, item)
		}
		b.WriteByte(']')
	case string:
		pyQuote(b, t)
	case bool:
		if t {
			b.WriteString("true")
		} else {
			b.WriteString("false")
		}
	case int:
		b.WriteString(strconv.Itoa(t))
	case int32:
		b.WriteString(strconv.FormatInt(int64(t), 10))
	case int64:
		b.WriteString(strconv.FormatInt(t, 10))
	case float64:
		b.WriteString(pyFloatRepr(t))
	default:
		panic(fmt.Sprintf("audit json: unsupported value %T", v))
	}
}

// pyQuote writes s the way Python's json.dumps does with ensure_ascii (the
// default): only printable ASCII stays literal, everything else is \uXXXX.
func pyQuote(b *strings.Builder, s string) {
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		default:
			switch {
			case r < 0x20:
				fmt.Fprintf(b, `\u%04x`, r)
			case r >= 0x80:
				if r > 0xffff {
					hi, lo := utf16.EncodeRune(r)
					fmt.Fprintf(b, `\u%04x\u%04x`, hi, lo)
				} else {
					fmt.Fprintf(b, `\u%04x`, r)
				}
			default:
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
}

// pyFloatRepr formats a float like Python's repr(), which is what json.dumps
// emits: shortest round-trip digits, fixed notation while -4 < decpt <= 16 and
// scientific notation outside that, always with a decimal point or exponent.
func pyFloatRepr(f float64) string {
	switch {
	case math.IsNaN(f):
		return "NaN"
	case math.IsInf(f, 1):
		return "Infinity"
	case math.IsInf(f, -1):
		return "-Infinity"
	case f == 0:
		if math.Signbit(f) {
			return "-0.0"
		}
		return "0.0"
	}

	// strconv's shortest form gives us the digits and the exponent directly.
	s := strconv.FormatFloat(f, 'e', -1, 64)
	i := strings.IndexByte(s, 'e')
	mant, expPart := s[:i], s[i+1:]
	exp, _ := strconv.Atoi(expPart)

	neg := strings.HasPrefix(mant, "-")
	mant = strings.TrimPrefix(mant, "-")
	digits := strings.Replace(mant, ".", "", 1)
	digits = strings.TrimRight(digits, "0")
	if digits == "" {
		digits = "0"
	}

	// decpt is the number of digits before the decimal point.
	decpt := 1 + exp

	var out string
	if decpt <= -4 || decpt > 16 {
		// Scientific: one leading digit, optional fraction, signed exponent.
		body := digits[:1]
		if len(digits) > 1 {
			body += "." + digits[1:]
		}
		e := decpt - 1
		sign := "+"
		if e < 0 {
			sign = "-"
			e = -e
		}
		es := strconv.Itoa(e)
		if len(es) < 2 {
			es = "0" + es
		}
		out = body + "e" + sign + es
	} else if decpt <= 0 {
		out = "0." + strings.Repeat("0", -decpt) + digits
	} else if decpt >= len(digits) {
		out = digits + strings.Repeat("0", decpt-len(digits)) + ".0"
	} else {
		out = digits[:decpt] + "." + digits[decpt:]
	}
	if neg {
		return "-" + out
	}
	return out
}
