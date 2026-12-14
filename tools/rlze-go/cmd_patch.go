package main

// cmd_patch.go - "patch-entities" subcommand, a port of tools/bsp_entity_patch.py.

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

const escapeChar = "\x1b"

var extraOutputKeys = map[string]struct{}{
	"outvalue": {}, "outangle": {}, "outremainingtime": {}, "outentity": {},
}

type patchError struct{ msg string }

func (e *patchError) Error() string { return e.msg }

func isOutputKey(key string) bool {
	k := strings.ToLower(key)
	if strings.HasPrefix(k, "on") {
		return true
	}
	_, ok := extraOutputKeys[k]
	return ok
}

func normOutput(value string) string { return strings.ReplaceAll(value, escapeChar, ",") }

func entityMatches(ent kvList, match []jsonMember) bool {
	for _, m := range match {
		if strings.ToLower(getKV(ent, m.key)) != strings.ToLower(m.val.pyStr()) {
			return false
		}
	}
	return true
}

func addEntity(entities []kvList, edit *jsonVal) ([]kvList, []string, error) {
	add := edit.member("add")
	if add == nil || add.kind != jsonObj {
		return nil, nil, &patchError{"an 'add' edit needs a classname and a targetname, and no 'match'"}
	}
	if edit.member("match") != nil {
		return nil, nil, &patchError{"an 'add' edit needs a classname and a targetname, and no 'match'"}
	}
	newEnt := make(kvList, 0, len(add.obj))
	var classname, targetname string
	for _, m := range add.obj {
		v := m.val.pyStr()
		newEnt = append(newEnt, kvPair{m.key, v})
		switch m.key {
		case "classname":
			classname = v
		case "targetname":
			targetname = v
		}
	}
	if classname == "" || targetname == "" {
		return nil, nil, &patchError{"an 'add' edit needs a classname and a targetname, and no 'match'"}
	}
	name := strings.ToLower(targetname)
	for _, ent := range entities {
		if strings.ToLower(getKV(ent, "targetname")) == name {
			return nil, nil, &patchError{fmt.Sprintf("an entity named %s already exists (already patched?)", pyRepr(targetname))}
		}
	}
	entities = append(entities, newEnt)
	return entities, []string{"  + added " + classname + " " + pyRepr(targetname)}, nil
}

func applyEdit(entities []kvList, edit *jsonVal) ([]kvList, []string, error) {
	if edit.member("add") != nil {
		return addEntity(entities, edit)
	}
	matchVal := edit.member("match")
	if matchVal == nil || matchVal.kind != jsonObj || len(matchVal.obj) == 0 {
		return nil, nil, &patchError{"edit has no 'match'"}
	}
	match := matchVal.obj
	expect := 1
	if ev := edit.member("expect"); ev != nil {
		n, err := ev.asInt()
		if err != nil {
			return nil, nil, &patchError{fmt.Sprintf("invalid 'expect': %v", err)}
		}
		expect = n
	}
	hits := make([]int, 0, 4)
	for i, ent := range entities {
		if entityMatches(ent, match) {
			hits = append(hits, i)
		}
	}
	if len(hits) != expect {
		return nil, nil, &patchError{fmt.Sprintf("match %s found %d entities, expected %d",
			matchVal.pyReprObj(), len(hits), expect)}
	}

	log := []string{}
	removals := edit.member("remove_outputs").asStringList()
	replacements := [][2]string{}
	if rv := edit.member("replace_in_outputs"); rv != nil && rv.kind == jsonArr {
		for _, pair := range rv.arr {
			if pair.kind == jsonArr && len(pair.arr) >= 2 {
				replacements = append(replacements, [2]string{pair.arr[0].pyStr(), pair.arr[1].pyStr()})
			}
		}
	}
	sets := []jsonMember{}
	if sv := edit.member("set"); sv != nil && sv.kind == jsonObj {
		sets = sv.obj
	}

	removedByPattern := map[string]int{}
	replacedByPattern := map[string]int{}

	for _, idx := range hits {
		ent := entities[idx]
		kept := make(kvList, 0, len(ent))
		for _, kv := range ent {
			if isOutputKey(kv.Key) {
				shown := normOutput(kv.Val)
				hit := ""
				found := false
				for _, pat := range removals {
					if strings.Contains(shown, pat) {
						hit, found = pat, true
						break
					}
				}
				if found {
					removedByPattern[hit]++
					log = append(log, fmt.Sprintf("  - removed %s \"%s\"", kv.Key, shown))
					continue
				}
				for _, rep := range replacements {
					if strings.Contains(kv.Val, rep[0]) {
						kv.Val = strings.ReplaceAll(kv.Val, rep[0], rep[1])
						replacedByPattern[rep[0]]++
						log = append(log, fmt.Sprintf("  ~ %s: \"%s\" -> \"%s\"", kv.Key, rep[0], rep[1]))
					}
				}
			}
			kept = append(kept, kv)
		}
		entities[idx] = kept
		for _, m := range sets {
			key, value := m.key, m.val.pyStr()
			before := getKVDefault(kept, key, "(unset)")
			setKV(&kept, key, value)
			log = append(log, fmt.Sprintf("  = %s: %s -> %s", key, pyRepr(before), pyRepr(value)))
		}
		entities[idx] = kept
	}

	for _, pat := range removals {
		if removedByPattern[pat] == 0 {
			return nil, nil, &patchError{fmt.Sprintf("match %s: no output contains %s (already patched, or the map changed?)",
				matchVal.pyReprObj(), pyRepr(pat))}
		}
	}
	for _, rep := range replacements {
		if replacedByPattern[rep[0]] == 0 {
			return nil, nil, &patchError{fmt.Sprintf("match %s: no output contains %s (already patched, or the map changed?)",
				matchVal.pyReprObj(), pyRepr(rep[0]))}
		}
	}
	return entities, log, nil
}

func applyPatch(entities []kvList, patch *jsonVal) ([]kvList, []string, error) {
	edits := patch.member("edits")
	if edits == nil || edits.kind != jsonArr || len(edits.arr) == 0 {
		return nil, nil, &patchError{"patch has no 'edits' list"}
	}
	log := []string{}
	var err error
	for i, edit := range edits.arr {
		why := "(no reason given)"
		if w := edit.member("why"); w != nil {
			why = w.pyStr()
		}
		log = append(log, fmt.Sprintf("[%d] %s", i+1, why))
		var logPart []string
		entities, logPart, err = applyEdit(entities, edit)
		if err != nil {
			return nil, nil, err
		}
		log = append(log, logPart...)
	}
	return entities, log, nil
}

func usagePatch() string {
	return "usage: rlze patch-entities <in.bsp> <patch.json> [-o OUT.bsp | --check]\n"
}

func cmdPatchEntities(args []string) int {
	var input, patchPath, output string
	check := false
	var positional []string
	i := 0
	fail := func(msg string) int {
		fmt.Fprintf(os.Stderr, "rlze patch-entities: %s\n%s", msg, usagePatch())
		return 2
	}
	for i < len(args) {
		a := args[i]
		switch {
		case a == "-o" || a == "--output-bsp" || strings.HasPrefix(a, "--output-bsp="):
			v, n, ok := splitFlag(args, i, "--output-bsp")
			if !ok && a == "-o" {
				if i+1 >= len(args) {
					return fail("-o needs a path")
				}
				v, n = args[i+1], 2
			} else if !ok {
				return fail("--output-bsp needs a path")
			}
			output = v
			i += n
		case a == "--check":
			check = true
			i++
		case strings.HasPrefix(a, "-"):
			return fail("unknown option " + a)
		default:
			positional = append(positional, a)
			i++
		}
	}
	if len(positional) != 2 {
		return fail("expected <in.bsp> and <patch.json>")
	}
	input, patchPath = positional[0], positional[1]

	if !check && output == "" {
		return fail("give -o OUT.bsp or --check")
	}
	if output != "" {
		inAbs, _ := filepath.Abs(input)
		outAbs, _ := filepath.Abs(output)
		if inAbs == outAbs {
			return fail("refusing to overwrite the input map in place; write a new file and swap it after checking")
		}
	}

	patchData, err := os.ReadFile(patchPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze patch-entities: %v\n", err)
		return 1
	}
	patch, err := parseJSON(patchData)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze patch-entities: %v\n", err)
		return 1
	}
	if wantMap := patch.member("map"); wantMap != nil && wantMap.pyStr() != "" {
		stem := strings.TrimSuffix(filepath.Base(input), filepath.Ext(input))
		if !strings.EqualFold(stem, wantMap.pyStr()) {
			fmt.Fprintf(os.Stderr, "[!] patch is for %s, input is %s\n", wantMap.pyStr(), stem)
			return 2
		}
	}

	bsp, err := parseBSPFile(input)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze patch-entities: %v\n", err)
		return 1
	}
	rawEnts, err := bsp.readLumpUncompressed(lumpEntities)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze patch-entities: %v\n", err)
		return 1
	}
	entities := parseEntities(rawEnts)
	entities, log, err := applyPatch(entities, patch)
	if err != nil {
		fmt.Fprintf(os.Stderr, "[!] %v\n", err)
		return 1
	}
	fmt.Println(strings.Join(log, "\n"))

	if check {
		fmt.Println("[i] dry run OK, nothing written")
		return 0
	}
	bsp.lumps[lumpEntities].data = serializeEntities(entities)
	if err := bsp.saveTo(output); err != nil {
		fmt.Fprintf(os.Stderr, "rlze patch-entities: %v\n", err)
		return 1
	}
	fmt.Printf("[+] wrote %s\n", output)
	fmt.Printf("[!] after moving it into the maps folder, rebuild the FastDL archive: bash tools/fastdl_sync.sh %s\n",
		strings.TrimSuffix(filepath.Base(output), filepath.Ext(output)))
	return 0
}
