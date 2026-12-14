// profiles.go - Go port of tools/validate_profiles.py.
//
// CI mode (no BSPs) and --maps-dir entity-name validation are fully ported.
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

// The key sets, with the same semantics as the Python literals.
var (
	csvKeys = setOf("ignore_buttons", "boss_counters", "boss_breakables", "homing_targets")
	// BLOCK_KEYS: "convars" and "items" each have their own case in the switch.
	// Mechanics that must be identical on every map: a profile may not override them.
	globalOnlyCvars    = map[string]string{"sm_rlze_player_scale": "set it in cfg/sourcemod/redline_ze_core.cfg"}
	classListKeys      = setOf("extra_button_classes") // comma-separated entity classnames (not targetnames)
	defaultButtonClass = setOf("func_button", "func_rot_button")
	floatKeys          = setOf("hurt_scale") // must be a number above 0
	itemKeys           = setOf("display", "type", "buttons", "pickup_relay", "templated", "cooldown")
	itemRequired       = setOf("type", "pickup_relay", "templated")
	engineCvars        = setOf("sv_gravity", "sv_airaccelerate", "sv_accelerate", "sv_friction",
		"sv_wateraccelerate", "sv_maxspeed", "phys_pushscale", "sv_turbophysics")
	// INT_KEYS in the Python. Both allow the same values.
	intKeyValues = map[string][]int{
		"stage_autowin":      {-1, 0, 1},
		"human_only_buttons": {-1, 0, 1},
	}
)

const (
	// PROFILE_CSV_LEN 1024 in rlze_mapbridge.sp, minus the NUL
	csvMax = 1023
	// g_sItemButtons is BUF_TEXT (256) in rlze_items.sp
	itemButtonsMax = 255
	// BUF_MED (64)
	nameMax = 63
	// rlze_items.sp
	maxItems = 64
)

var (
	classNameRE = regexp.MustCompile(`^[a-z_][a-z0-9_]*$`)
	floatRE     = regexp.MustCompile(`^(?:\d+(?:\.\d+)?|\.\d+)$`)
	intRE       = regexp.MustCompile(`^-?\d+$`)
	cooldownRE  = regexp.MustCompile(`^\d+(\.\d+)?$`)
	// The CreateConVar() call, grown from the Python CVAR_RE.
	cvarBoundsRE = regexp.MustCompile(`CreateConVar\(\s*"([^"]+)"\s*,\s*"[^"]*"\s*,\s*"(?:[^"\\]|\\.)*"\s*(?:,\s*[^,]*,\s*(true|false)\s*,\s*([-\d.]+)\s*(?:,\s*(true|false)\s*,\s*([-\d.]+))?)?`)
)

func setOf(items ...string) map[string]bool {
	m := make(map[string]bool, len(items))
	for _, s := range items {
		m[s] = true
	}
	return m
}

func containsInt(allowed []int, v int) bool {
	for _, a := range allowed {
		if a == v {
			return true
		}
	}
	return false
}

// fmtIntList renders a []int the way Python str(list) does: [-1, 0, 1].
func fmtIntList(v []int) string {
	parts := make([]string, len(v))
	for i, n := range v {
		parts[i] = strconv.Itoa(n)
	}
	return "[" + strings.Join(parts, ", ") + "]"
}

// cvarBounds is (min, max) as parsed from CreateConVar; nil means unbounded.
type cvarBounds struct {
	lo, hi *float64
}

// pluginCvars mirrors plugin_cvars(): name -> (min, max) from every
// CreateConVar() in the plugins. Files are walked in sorted order; the Python
// uses directory order, which only matters if a cvar is declared twice with
// different bounds.
func pluginCvars(scripting string) (map[string]cvarBounds, error) {
	out := map[string]cvarBounds{}
	files, err := filepath.Glob(filepath.Join(scripting, "rlze_*.sp"))
	if err != nil {
		return nil, err
	}
	sort.Strings(files)
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			return nil, err
		}
		for _, m := range cvarBoundsRE.FindAllStringSubmatch(string(b), -1) {
			var bnd cvarBounds
			if m[2] == "true" {
				bnd.lo = parseFloatPtr(m[3])
			}
			if m[4] == "true" {
				bnd.hi = parseFloatPtr(m[5])
			}
			out[m[1]] = bnd
		}
	}
	return out, nil
}

func parseFloatPtr(s string) *float64 {
	f, err := strconv.ParseFloat(s, 64)
	if err != nil {
		return nil
	}
	return &f
}

// pyG formats a float the way Python's f"{x:g}" does: six significant digits,
// trailing zeros removed, exponent form outside 1e-4..1e6.
func pyG(f float64) string {
	return strconv.FormatFloat(f, 'g', 6, 64)
}

func describeRange(lo, hi *float64) string {
	switch {
	case lo != nil && hi != nil:
		return pyG(*lo) + ".." + pyG(*hi)
	case lo != nil:
		return ">= " + pyG(*lo)
	case hi != nil:
		return "<= " + pyG(*hi)
	default:
		return "any value"
	}
}

// cvarRangeProblem returns why a profile value does not fit a cvar's
// CreateConVar bounds, or "" if it fits. Cvars without bounds (including text
// cvars) accept anything.
func cvarRangeProblem(value string, lo, hi *float64) string {
	if lo == nil && hi == nil {
		return ""
	}
	num, err := strconv.ParseFloat(strings.TrimSpace(value), 64)
	if err != nil {
		return "needs a number, got " + pyRepr(value)
	}
	if (lo != nil && num < *lo) || (hi != nil && num > *hi) {
		return fmt.Sprintf("= %s is outside its range %s; SourceMod silently clamps it", value, describeRange(lo, hi))
	}
	return ""
}

// pyRepr renders a string the way Python's repr() does for the values these
// messages carry: single quotes, switching to double quotes when the value
// itself contains a single quote.
func pyRepr(s string) string {
	quote := '\''
	if strings.ContainsRune(s, '\'') && !strings.ContainsRune(s, '"') {
		quote = '"'
	}
	var b strings.Builder
	b.WriteRune(quote)
	for _, r := range s {
		switch r {
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			switch {
			case r == quote:
				b.WriteRune('\\')
				b.WriteRune(r)
			case r < 0x20 || r == 0x7f:
				fmt.Fprintf(&b, `\x%02x`, r)
			default:
				b.WriteRune(r)
			}
		}
	}
	b.WriteRune(quote)
	return b.String()
}

// pyValueRepr is repr() over a parsed value. A block renders the way the
// Python list of (key, value, line) tuples does, because that is what reaches
// the message when a profile writes a block where a scalar belongs.
func pyValueRepr(v kvValue) string {
	if !v.isBlk {
		return pyRepr(v.str)
	}
	var b strings.Builder
	b.WriteString("[")
	for i, e := range v.blk {
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString("(")
		b.WriteString(pyRepr(e.key))
		b.WriteString(", ")
		b.WriteString(pyValueRepr(e.val))
		b.WriteString(", ")
		b.WriteString(strconv.Itoa(e.line))
		b.WriteString(")")
	}
	b.WriteString("]")
	return b.String()
}

// csvList is csv(): split on commas, strip, lower-case, drop empties.
func csvList(v string) []string {
	var out []string
	for _, part := range strings.Split(v, ",") {
		part = strings.ToLower(strings.TrimSpace(part))
		if part != "" {
			out = append(out, part)
		}
	}
	return out
}

type entityRef struct {
	name string
	line int
	what string
}

// kvDisplay is what the Python would have in hand for a value: the string, or
// an empty string for a block (the Python raises TypeError on a block there,
// which is a crash path this port does not reproduce).
func kvDisplay(v kvValue) string {
	if v.isBlk {
		return ""
	}
	return v.str
}

// checkProfile mirrors check(). bspNames is nil in CI mode; when it is set,
// every entity name the profile mentions must exist in the map.
func checkProfile(path string, knownCvars map[string]cvarBounds, bspNames map[string]bool) (errs, warns []string) {
	name := filepath.Base(path)
	stem := strings.TrimSuffix(name, filepath.Ext(name))
	addErr := func(line int, msg string) {
		errs = append(errs, fmt.Sprintf("%s:%d: ERROR %s", name, line, msg))
	}
	addWarn := func(line int, msg string) {
		warns = append(warns, fmt.Sprintf("%s:%d: WARN  %s", name, line, msg))
	}

	if stem != strings.ToLower(stem) {
		addErr(0, "file name must be lower case (the plugins lower-case the map name before loading)")
	}
	raw, readErr := os.ReadFile(path)
	if readErr != nil {
		addErr(0, "parse error: "+readErr.Error())
		return errs, warns
	}
	text := string(raw)
	if !strings.HasPrefix(strings.TrimLeftFunc(text, unicode.IsSpace), "// Auto-generated") &&
		!strings.Contains(text, "// hand-written") {
		addWarn(1, "no '// Auto-generated' or '// hand-written' header")
	}

	root, body, parseErr := parseKV(text)
	if parseErr != nil {
		addErr(0, "parse error: "+parseErr.Error())
		return errs, warns
	}
	if root != "MapProfile" {
		addErr(1, fmt.Sprintf("root section is '%s', must be 'MapProfile'", root))
	}

	seen := map[string]int{}
	ignore := map[string]bool{}
	var refs []entityRef

	for _, e := range body {
		k := strings.ToLower(e.key)
		if prev, dup := seen[k]; dup {
			addErr(e.line, fmt.Sprintf("duplicate key '%s' (SourceMod only reads the first, line %d)", e.key, prev))
		}
		seen[k] = e.line

		switch {
		case csvKeys[k]:
			if e.val.isBlk {
				addErr(e.line, fmt.Sprintf("'%s' must be a comma-separated string, not a block", e.key))
				continue
			}
			if n := utf8.RuneCountInString(e.val.str); n > csvMax {
				addErr(e.line, fmt.Sprintf("'%s' is %d chars; the plugin silently cuts it at %d", e.key, n, csvMax))
			}
			names := csvList(e.val.str)
			if k == "ignore_buttons" {
				for _, n := range names {
					ignore[n] = true
				}
			}
			for _, n := range names {
				refs = append(refs, entityRef{n, e.line, e.key})
			}

		case classListKeys[k]:
			if e.val.isBlk {
				addErr(e.line, fmt.Sprintf("'%s' must be a comma-separated string, not a block", e.key))
				continue
			}
			if n := utf8.RuneCountInString(e.val.str); n > csvMax {
				addErr(e.line, fmt.Sprintf("'%s' is %d chars; the plugin silently cuts it at %d", e.key, n, csvMax))
			}
			for _, cls := range csvList(e.val.str) {
				switch {
				case !classNameRE.MatchString(cls):
					addErr(e.line, fmt.Sprintf("'%s': '%s' is not a valid entity classname", e.key, cls))
				case defaultButtonClass[cls]:
					addWarn(e.line, fmt.Sprintf("'%s': '%s' is always scanned, no need to list it", e.key, cls))
				}
			}

		case floatKeys[k]:
			ok := !e.val.isBlk && floatRE.MatchString(e.val.str)
			if ok {
				f, err := strconv.ParseFloat(e.val.str, 64)
				ok = err == nil && f > 0
			}
			if !ok {
				addErr(e.line, fmt.Sprintf("'%s' must be a number above 0, got %s", e.key, pyValueRepr(e.val)))
			}

		case intKeyValues[k] != nil:
			allowed := intKeyValues[k]
			ok := !e.val.isBlk && intRE.MatchString(e.val.str)
			if ok {
				n, err := strconv.Atoi(e.val.str)
				ok = err == nil && containsInt(allowed, n)
			}
			if !ok {
				addErr(e.line, fmt.Sprintf("'%s' must be one of %s, got %s",
					e.key, fmtIntList(allowed), pyValueRepr(e.val)))
			}

		case k == "convars":
			if !e.val.isBlk {
				addErr(e.line, "'convars' must be a block")
				continue
			}
			for _, c := range e.val.blk {
				cname := c.key
				switch {
				case c.val.isBlk:
					addErr(c.line, fmt.Sprintf("convar '%s' must have a string value", cname))
				case globalOnlyCvars[cname] != "":
					addErr(c.line, fmt.Sprintf("convar '%s' is the same on every map and can't be set per map (%s)",
						cname, globalOnlyCvars[cname]))
				default:
					bounds, known := knownCvars[cname]
					if !known && !engineCvars[cname] {
						addErr(c.line, fmt.Sprintf("unknown convar '%s' (typo? not created by any rlze_*.sp and not on the engine allowlist)", cname))
					} else if known {
						if problem := cvarRangeProblem(c.val.str, bounds.lo, bounds.hi); problem != "" {
							addErr(c.line, fmt.Sprintf("convar '%s' %s", cname, problem))
						}
					}
				}
			}

		case k == "items":
			if !e.val.isBlk {
				addErr(e.line, "'items' must be a block")
				continue
			}
			if n := len(e.val.blk); n > maxItems {
				addErr(e.line, fmt.Sprintf("%d items; rlze_items.sp only loads the first %d", n, maxItems))
			}
			itemNames := map[string]bool{}
			for _, it := range e.val.blk {
				iname := it.key
				lname := strings.ToLower(iname)
				if itemNames[lname] {
					addErr(it.line, fmt.Sprintf("duplicate item '%s'", iname))
				}
				itemNames[lname] = true
				if utf8.RuneCountInString(iname) > nameMax {
					addErr(it.line, fmt.Sprintf("item name longer than %d chars", nameMax))
				}
				if !it.val.isBlk {
					addErr(it.line, fmt.Sprintf("item '%s' must be a block", iname))
					continue
				}

				// SourceMod KeyValues reads the FIRST of two equal keys; keep that
				// one and flag the rest.
				fields := map[string]kvEntry{}
				for _, f := range it.val.blk {
					fk := strings.ToLower(f.key)
					if _, dup := fields[fk]; dup {
						addErr(f.line, fmt.Sprintf("item '%s': duplicate key '%s' (the plugin only reads the first one)", iname, f.key))
						continue
					}
					fields[fk] = f
				}
				for _, f := range it.val.blk {
					if !itemKeys[strings.ToLower(f.key)] {
						addErr(f.line, fmt.Sprintf("item '%s': unknown key '%s'", iname, f.key))
					}
				}
				missing := make([]string, 0, len(itemRequired))
				for req := range itemRequired {
					if _, ok := fields[req]; !ok {
						missing = append(missing, req)
					}
				}
				sort.Strings(missing)
				for _, req := range missing {
					addErr(it.line, fmt.Sprintf("item '%s': missing required key '%s'", iname, req))
				}

				itype, hasType := fields["type"]
				itypeStr := "ability"
				if hasType {
					itypeStr = kvDisplay(itype.val)
				}
				if hasType && itypeStr != "ability" && itypeStr != "gun" {
					addErr(itype.line, fmt.Sprintf("item '%s': type must be 'ability' or 'gun'", iname))
				}

				tpl, hasTpl := fields["templated"]
				tplStr := "0"
				if hasTpl {
					tplStr = kvDisplay(tpl.val)
				}
				if hasTpl && tplStr != "0" && tplStr != "1" {
					addErr(tpl.line, fmt.Sprintf("item '%s': templated must be 0 or 1", iname))
				}

				if c, ok := fields["cooldown"]; ok && !cooldownRE.MatchString(kvDisplay(c.val)) {
					addErr(c.line, fmt.Sprintf("item '%s': cooldown must be a number", iname))
				}

				btnsRaw := ""
				btnLine := it.line
				if f, ok := fields["buttons"]; ok {
					btnLine = f.line
					btnsRaw = kvDisplay(f.val)
				}
				if n := utf8.RuneCountInString(btnsRaw); n > itemButtonsMax {
					addErr(btnLine, fmt.Sprintf("item '%s': buttons list longer than %d chars", iname, itemButtonsMax))
				}
				btns := csvList(btnsRaw)
				if itypeStr == "ability" && len(btns) == 0 {
					addErr(it.line, fmt.Sprintf("item '%s': type 'ability' needs at least one button", iname))
				}
				for _, btn := range btns {
					if !ignore[btn] {
						addErr(btnLine, fmt.Sprintf("item '%s': button '%s' is not in ignore_buttons "+
							"(it would glow green and could be pressed without holding the item)", iname, btn))
					}
				}

				if tplStr == "0" {
					refs = append(refs, entityRef{lname, it.line, "item carrier"})
					for _, btn := range btns {
						refs = append(refs, entityRef{btn, btnLine, "item button"})
					}
					if f, ok := fields["pickup_relay"]; ok {
						relay := strings.ToLower(kvDisplay(f.val))
						if relay != "" {
							refs = append(refs, entityRef{relay, f.line, "pickup_relay"})
						}
					}
				}
			}

		default:
			addErr(e.line, fmt.Sprintf("unknown key '%s' (typo? the plugins ignore it)", e.key))
		}
	}

	if bspNames != nil {
		for _, ref := range refs {
			if !bspNames[ref.name] && !strings.Contains(ref.name, "admin") {
				addErr(ref.line, fmt.Sprintf("%s '%s' does not exist in the map", ref.what, ref.name))
			}
		}
	}

	return errs, warns
}

func cmdValidateProfiles(args []string) int {
	repo, err := os.Getwd()
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze: %v\n", err)
		return 2
	}
	var profiles []string
	mapsDir := ""
	for i := 0; i < len(args); i++ {
		if args[i] == "-h" || args[i] == "--help" {
			fmt.Print(usageText)
			return 0
		}
		if v, n, ok := splitFlag(args, i, "--repo"); ok {
			repo = v
			i += n - 1
			continue
		}
		if v, n, ok := splitFlag(args, i, "--maps-dir"); ok {
			mapsDir = v
			i += n - 1
			continue
		}
		if strings.HasPrefix(args[i], "-") {
			fmt.Fprintf(os.Stderr, "rlze validate-profiles: unexpected argument %q\n", args[i])
			return 2
		}
		profiles = append(profiles, args[i])
	}

	files := profiles
	if len(files) == 0 {
		files, err = filepath.Glob(filepath.Join(repo, "addons", "sourcemod", "configs", "redline_ze", "maps", "*.cfg"))
		if err != nil {
			fmt.Fprintf(os.Stderr, "rlze: %v\n", err)
			return 2
		}
		sort.Strings(files)
	}

	known, err := pluginCvars(filepath.Join(repo, "addons", "sourcemod", "scripting"))
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze: %v\n", err)
		return 2
	}

	nErr := 0
	for _, f := range files {
		if _, statErr := os.Stat(f); statErr != nil {
			fmt.Fprintf(os.Stderr, "rlze: %v\n", statErr)
			return 2
		}
		var bspNames map[string]bool
		if mapsDir != "" {
			bspPath := filepath.Join(mapsDir, strings.TrimSuffix(filepath.Base(f), filepath.Ext(f))+".bsp")
			if _, statErr := os.Stat(bspPath); statErr == nil {
				bsp, parseErr := parseBSPFile(bspPath)
				if parseErr != nil {
					fmt.Fprintf(os.Stderr, "%s: parse error: %v\n", filepath.Base(f), parseErr)
					nErr++
					continue
				}
				raw, lumpErr := bsp.readLumpUncompressed(lumpEntities)
				if lumpErr != nil {
					fmt.Fprintf(os.Stderr, "%s: parse error: %v\n", filepath.Base(f), lumpErr)
					nErr++
					continue
				}
				entities := parseEntities(raw)
				bspNames = make(map[string]bool)
				for _, ent := range entities {
					if target := strings.ToLower(getKV(ent, "targetname")); target != "" {
						bspNames[target] = true
					}
				}
			} else {
				fmt.Printf("%s: WARN  no %s in %s, entity names not checked\n",
					filepath.Base(f), filepath.Base(strings.TrimSuffix(filepath.Base(f), filepath.Ext(f))+".bsp"), mapsDir)
			}
		}
		errs, warns := checkProfile(f, known, bspNames)
		for _, line := range errs {
			fmt.Println(line)
		}
		for _, line := range warns {
			fmt.Println(line)
		}
		nErr += len(errs)
	}

	fmt.Printf("%d profile(s) checked, %d error(s).\n", len(files), nErr)
	if nErr > 0 {
		return 1
	}
	return 0
}
