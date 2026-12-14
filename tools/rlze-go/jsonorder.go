package main

// jsonorder.go - a tiny order-preserving JSON reader.
//
// encoding/json decodes objects into maps, which loses key order. Entity
// patches apply keyvalues in the order the patch lists them, and the log lines
// quote Python dicts, so order has to survive the decode.

import (
	"bytes"
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
)

type jsonKind byte

const (
	jsonObj jsonKind = 'o'
	jsonArr jsonKind = 'a'
	jsonStr jsonKind = 's'
	jsonNum jsonKind = 'n'
	jsonBool jsonKind = 'b'
	jsonNull jsonKind = 'z'
)

type jsonVal struct {
	kind jsonKind
	obj  []jsonMember
	arr  []*jsonVal
	str  string
	num  json.Number
	b    bool
}

type jsonMember struct {
	key string
	val *jsonVal
}

func parseJSON(data []byte) (*jsonVal, error) {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	v, err := parseJSONValue(dec)
	if err != nil {
		return nil, err
	}
	if dec.More() {
		return nil, fmt.Errorf("trailing data after JSON value")
	}
	return v, nil
}

func parseJSONValue(dec *json.Decoder) (*jsonVal, error) {
	tok, err := dec.Token()
	if err != nil {
		return nil, err
	}
	switch t := tok.(type) {
	case json.Delim:
		switch t {
		case '{':
			v := &jsonVal{kind: jsonObj}
			for dec.More() {
				kt, err := dec.Token()
				if err != nil {
					return nil, err
				}
				key, ok := kt.(string)
				if !ok {
					return nil, fmt.Errorf("object key is not a string")
				}
				val, err := parseJSONValue(dec)
				if err != nil {
					return nil, err
				}
				v.obj = append(v.obj, jsonMember{key, val})
			}
			if _, err := dec.Token(); err != nil { // closing '}'
				return nil, err
			}
			return v, nil
		case '[':
			v := &jsonVal{kind: jsonArr}
			for dec.More() {
				val, err := parseJSONValue(dec)
				if err != nil {
					return nil, err
				}
				v.arr = append(v.arr, val)
			}
			if _, err := dec.Token(); err != nil { // closing ']'
				return nil, err
			}
			return v, nil
		}
		return nil, fmt.Errorf("unexpected delimiter %q", t)
	case string:
		return &jsonVal{kind: jsonStr, str: t}, nil
	case json.Number:
		return &jsonVal{kind: jsonNum, num: t}, nil
	case bool:
		return &jsonVal{kind: jsonBool, b: t}, nil
	case nil:
		return &jsonVal{kind: jsonNull}, nil
	}
	return nil, fmt.Errorf("unexpected JSON token %T", tok)
}

func (v *jsonVal) member(key string) *jsonVal {
	if v == nil || v.kind != jsonObj {
		return nil
	}
	for _, m := range v.obj {
		if m.key == key {
			return m.val
		}
	}
	return nil
}

// pyStr renders a JSON value the way Python's str() would after json.loads.
func (v *jsonVal) pyStr() string {
	if v == nil {
		return "None"
	}
	switch v.kind {
	case jsonStr:
		return v.str
	case jsonNum:
		f, err := v.num.Float64()
		if err == nil && float64(int64(f)) == f {
			return strconv.FormatInt(int64(f), 10)
		}
		return v.num.String()
	case jsonBool:
		if v.b {
			return "True"
		}
		return "False"
	case jsonNull:
		return "None"
	case jsonArr:
		parts := make([]string, len(v.arr))
		for i, e := range v.arr {
			parts[i] = pyRepr(e.pyStr())
		}
		return "[" + strings.Join(parts, ", ") + "]"
	case jsonObj:
		parts := make([]string, len(v.obj))
		for i, m := range v.obj {
			parts[i] = pyRepr(m.key) + ": " + pyRepr(m.val.pyStr())
		}
		return "{" + strings.Join(parts, ", ") + "}"
	}
	return ""
}

// pyReprObj renders an object the way Python repr() does, which is what the
// patch error messages embed.
func (v *jsonVal) pyReprObj() string { return v.pyStr() }

// asInt returns the integer value or an error.
func (v *jsonVal) asInt() (int, error) {
	if v == nil || v.kind != jsonNum {
		return 0, fmt.Errorf("not a number")
	}
	i, err := v.num.Int64()
	return int(i), err
}

// asStringList flattens a JSON array of scalars to strings.
func (v *jsonVal) asStringList() []string {
	if v == nil || v.kind != jsonArr {
		return nil
	}
	out := make([]string, 0, len(v.arr))
	for _, e := range v.arr {
		out = append(out, e.pyStr())
	}
	return out
}
