package main

// audit_report_entities.go - the entity index, the finding container, profile
// loading and the Python-formatting helpers behind `rlze audit-report`.
//
// Port of the top of tools/audit/report.py. Everything here exists so the Go
// report is byte-identical to the Python one: Python dicts keep insertion
// order, Counter.most_common() breaks ties that way, `sorted()` is stable, and
// f-strings use %g / %.0f / %.1f formatting, so each of those behaviours is
// reproduced rather than replaced with the idiomatic Go equivalent.

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

const (
	auditSV = "STATIC-VERIFIED"
	auditNI = "NEEDS-INGAME"
)

var auditSevOrder = map[string]int{"BLOCKER": 0, "MAJOR": 1, "MINOR": 2}

// Plugin facts cited in findings (line numbers checked against v1.3.9).
const (
	auditMB = "addons/sourcemod/scripting/rlze_mapbridge.sp"
	auditIT = "addons/sourcemod/scripting/rlze_items.sp"
	auditCO = "addons/sourcemod/scripting/rlze_core.sp"
	auditCB = "addons/sourcemod/scripting/rlze_combat.sp"
)

const (
	auditDummyBossHPThreshold = 500000 // mapbridge:21
	auditZombieHPDefault      = 9000   // core:154
	auditHumanHPMin           = 125    // lowest TF2 class HP
)

var (
	auditStageRE         = regexp.MustCompile(`(?i)\b(?:stage|level|act|map)\s*\d*\s*(?:beaten|completed?|cleared|won)\b`)
	auditAddOutputNameRe = regexp.MustCompile(`(?i)^\s*targetname\s+(\S+)`)
	auditSayRE           = regexp.MustCompile(`(?i)^\s*say\s`)
	auditBossishRE       = regexp.MustCompile(`(?i)boss|hitbox|hp|core|crystal|monster`)
	auditTexKeyInRefRE   = regexp.MustCompile(`\[(\$\w+)\]`)
	auditVerbRE          = regexp.MustCompile(`^[a-z_+\-][a-z0-9_.+\-]*$`)
	auditSoundscapeTxtRE = regexp.MustCompile(`^scripts/soundscapes_(.+)\.txt$`)
	auditParticleTxtRE   = regexp.MustCompile(`^maps/(.+)_particles\.txt$`)
)

// mapbridge:265-268
var auditDefaultIgnored = setOf("s1_button", "s2_button", "level1_button", "level2_button")

// TF2 hull from g_TFViewVectors (tf_gamerules.cpp); CS:S from cs_gamerules.cpp.
var (
	auditTF2Hull = [3]int{48, 82, 62}
	auditCSSHull = [3]int{32, 72, 54}
)

// cfg verbs that do nothing harmful in TF2 (unknown, CS:S-only, or already
// forced by Redline).
var auditHarmlessCfgVerbs = setOf(
	"mp_flashlight", "mp_roundtime", "sv_specspeed", "alias", "echo", "mp_buytime", "mp_freezetime",
	"mp_startmoney", "mp_c4timer", "mp_friendlyfire", "mp_limitteams", "sv_alltalk", "bot_quota")

var auditSpecialTargets = setOf(
	"!activator", "!caller", "!self", "!player", "!pvsplayer", "!picker", "!speechtarget", "!target1", "!target2")

var auditLogicalPrefixes = []string{
	"logic_", "math_", "filter_", "point_template", "point_servercommand", "point_clientcommand",
	"game_text", "env_global", "game_score", "game_player_equip", "point_broadcastclientcommand",
}

var auditCSSOnlyClasses = setOf(
	"func_buyzone", "func_bomb_target", "func_hostage_rescue", "hostage_entity", "info_hostage_spawn",
	"info_player_terrorist", "info_player_counterterrorist", "info_map_parameters", "game_round_end",
	"cs_team_manager", "cs_player_manager", "func_nogrenades", "info_player_logo", "point_surroundtest",
	"item_assaultsuit", "item_kevlar", "item_defuser", "filter_activator_team", "game_player_equip",
	"func_weaponcheck", "info_bomb_target", "info_hostage_rescue")

var auditButtonClasses = []string{"func_button", "func_rot_button"}

// ----------------------------------------------------------------- entity helpers

// aKV is kv(e, k, d): the first keyvalue whose key matches k, case-insensitively.
func aKV(e kvList, k, d string) string {
	kl := strings.ToLower(k)
	for _, p := range e {
		if strings.ToLower(p.Key) == kl {
			return p.Val
		}
	}
	return d
}

func aKVs(e kvList, k string) []string {
	kl := strings.ToLower(k)
	out := []string{}
	for _, p := range e {
		if strings.ToLower(p.Key) == kl {
			out = append(out, p.Val)
		}
	}
	return out
}

func aClsOf(e kvList) string  { return strings.ToLower(aKV(e, "classname", "")) }
func aNameOf(e kvList) string { return aKV(e, "targetname", "") }

// aDesc is desc(e, i): the "class#n 'name' hammerid N" form the findings quote.
// idx < 0 stands for Python's i=None.
func aDesc(e kvList, idx int) string {
	s := aClsOf(e)
	if n := aNameOf(e); n != "" {
		s += " '" + n + "'"
	}
	if h := aKV(e, "hammerid", ""); h != "" {
		s += " hammerid " + h
	} else if idx >= 0 {
		s += fmt.Sprintf(" (entity #%d)", idx)
	}
	return s
}

// auditOutput is one parsed output: (name, target, input, param, delay, times).
type auditOutput struct {
	key, target, input, param, delay, times string
}

// aOutputs is outputs(e): every "On*"/OutValue keyvalue split into its five
// parts. Valve uses \x1b as the separator when the parameter contains commas.
func aOutputs(e kvList) []auditOutput {
	res := []auditOutput{}
	for _, p := range e {
		kl := strings.ToLower(p.Key)
		if !strings.HasPrefix(kl, "on") && kl != "outvalue" {
			continue
		}
		v := p.Val
		sep := ","
		if strings.Contains(v, "\x1b") {
			sep = "\x1b"
		}
		parts := strings.Split(v, sep)
		if len(parts) < 2 {
			continue
		}
		for len(parts) < 5 {
			parts = append(parts, "")
		}
		if sep == "," && len(parts) > 5 {
			parts = []string{parts[0], parts[1], strings.Join(parts[2:len(parts)-2], ","), parts[len(parts)-2], parts[len(parts)-1]}
		}
		res = append(res, auditOutput{
			key:    p.Key,
			target: strings.TrimSpace(parts[0]),
			input:  strings.TrimSpace(parts[1]),
			param:  parts[2],
			delay:  strings.TrimSpace(parts[3]),
			times:  strings.TrimSpace(parts[4]),
		})
	}
	return res
}

// asFloat is as_float(s, d): float(s), or d when it does not parse.
func asFloat(s string, d float64) float64 {
	f, err := strconv.ParseFloat(strings.TrimSpace(s), 64)
	if err != nil {
		return d
	}
	return f
}

// asInt is as_int(s, d): int(float(s)), i.e. truncation towards zero.
func asInt(s string, d int) int {
	f, err := strconv.ParseFloat(strings.TrimSpace(s), 64)
	if err != nil {
		return d
	}
	return int(f)
}

func lowerIn(s string, set ...string) bool {
	ls := strings.ToLower(s)
	for _, v := range set {
		if ls == v {
			return true
		}
	}
	return false
}

// ----------------------------------------------------------------- entity index

// auditIO is one (source entity, output) pair.
type auditIO struct {
	src int
	out auditOutput
}

// auditEnts is the Ents helper class. The *Order slices exist because Python's
// dicts iterate in insertion order and resolve() walks them that way.
type auditEnts struct {
	ents      []kvList
	byName    map[string][]int
	nameOrder []string
	byCls     map[string][]int
	clsOrder  []string
	byHid     map[string][]int
	hidOrder  []string
	// names created at runtime by AddOutput targetname
	runtimeNames map[string]struct{}
	incoming     map[string][]auditIO
}

func newAuditEnts(ents []kvList) *auditEnts {
	e := &auditEnts{
		ents:         ents,
		byName:       map[string][]int{},
		byCls:        map[string][]int{},
		byHid:        map[string][]int{},
		runtimeNames: map[string]struct{}{},
		incoming:     map[string][]auditIO{},
	}
	put := func(m map[string][]int, order *[]string, k string, i int) {
		if _, seen := m[k]; !seen {
			*order = append(*order, k)
		}
		m[k] = append(m[k], i)
	}
	for i, ent := range ents {
		if n := aNameOf(ent); n != "" {
			put(e.byName, &e.nameOrder, strings.ToLower(n), i)
		}
		put(e.byCls, &e.clsOrder, aClsOf(ent), i)
		if h := aKV(ent, "hammerid", ""); h != "" {
			put(e.byHid, &e.hidOrder, h, i)
		}
	}
	for _, ent := range ents {
		for _, o := range aOutputs(ent) {
			if strings.ToLower(o.input) == "addoutput" {
				if m := auditAddOutputNameRe.FindStringSubmatch(o.param); m != nil {
					e.runtimeNames[strings.ToLower(m[1])] = struct{}{}
				}
			}
		}
	}
	for i, ent := range ents {
		for _, o := range aOutputs(ent) {
			k := strings.ToLower(o.target)
			e.incoming[k] = append(e.incoming[k], auditIO{src: i, out: o})
		}
	}
	return e
}

// resolve maps an output target to entity indices plus a classification:
// "ok", "missing", "special", "empty" or "runtime".
func (e *auditEnts) resolve(target string) ([]int, string) {
	t := strings.ToLower(target)
	if t == "" {
		return nil, "empty"
	}
	if auditSpecialTargets[t] || strings.HasPrefix(t, "!") {
		return nil, "special"
	}
	if strings.HasSuffix(t, "*") {
		pre := t[:len(t)-1]
		hits := []int{}
		for _, n := range e.nameOrder {
			if strings.HasPrefix(n, pre) {
				hits = append(hits, e.byName[n]...)
			}
		}
		for _, c := range e.clsOrder {
			if strings.HasPrefix(c, pre) {
				hits = append(hits, e.byCls[c]...)
			}
		}
		if len(hits) > 0 {
			return hits, "ok"
		}
		return hits, "missing"
	}
	hits := append([]int{}, e.byName[t]...)
	hits = append(hits, e.byCls[t]...)
	if len(hits) > 0 {
		return hits, "ok"
	}
	if t == "player" {
		return nil, "runtime"
	}
	if _, ok := e.runtimeNames[t]; ok {
		return nil, "runtime"
	}
	if strings.HasPrefix(t, "rlze_") {
		return nil, "runtime"
	}
	return nil, "missing"
}

// entitiesTargeting is entities_targeting(name, inputs): every output that
// fires name, optionally filtered to the given input names (already lowercase).
func (e *auditEnts) entitiesTargeting(name string, inputs map[string]bool) []auditIO {
	res := []auditIO{}
	for _, io := range e.incoming[strings.ToLower(name)] {
		if inputs == nil || inputs[strings.ToLower(io.out.input)] {
			res = append(res, io)
		}
	}
	return res
}

// auditEntsFromJSON converts [[["k","v"], ...], ...] into kvLists.
func auditEntsFromJSON(v *jsonVal) []kvList {
	if v == nil || v.kind != jsonArr {
		return nil
	}
	out := make([]kvList, 0, len(v.arr))
	for _, ent := range v.arr {
		if ent.kind != jsonArr {
			continue
		}
		kv := make(kvList, 0, len(ent.arr))
		for _, pair := range ent.arr {
			if pair.kind == jsonArr && len(pair.arr) >= 2 {
				kv = append(kv, kvPair{Key: pair.arr[0].pyStr(), Val: pair.arr[1].pyStr()})
			}
		}
		out = append(out, kv)
	}
	return out
}

// ----------------------------------------------------------------- report

type auditFinding struct {
	Map        string
	Check      string
	Severity   string
	Title      string
	Evidence   string
	Confidence string
	Fix        string
}

type auditReport struct {
	Map        string
	Findings   []auditFinding
	Notes      map[string][]string
	Unresolved map[string][]string
	Playtest   []string
}

func newAuditReport(m string) *auditReport {
	return &auditReport{Map: m, Notes: map[string][]string{}, Unresolved: map[string][]string{}}
}

func (r *auditReport) add(check, sev, title, evidence, conf, fix string) {
	r.Findings = append(r.Findings, auditFinding{
		Map: r.Map, Check: check, Severity: sev, Title: title,
		Evidence: evidence, Confidence: conf, Fix: fix,
	})
}

func (r *auditReport) counts() map[string]int {
	c := map[string]int{"BLOCKER": 0, "MAJOR": 0, "MINOR": 0}
	for _, f := range r.Findings {
		c[f.Severity]++
	}
	return c
}

func (r *auditReport) status() string {
	c := r.counts()
	if c["BLOCKER"] > 0 {
		return "FAIL"
	}
	if c["MAJOR"] > 0 {
		return "WARN"
	}
	return "PASS"
}

func (r *auditReport) score() int {
	c := r.counts()
	return c["BLOCKER"]*100 + c["MAJOR"]*10 + c["MINOR"]
}

// ----------------------------------------------------------------- profile

type auditItem struct {
	name string
	kv   map[string]string
}

type auditProfile struct {
	path    string
	err     string
	raw     map[string]string // scalar keys, lowercased
	items   []auditItem
	itemIdx map[string]int
	convars []kvPair // lowercased name, value; insertion order
	convarV map[string]string
}

// loadAuditProfile is load_profile(): nil when the map has no profile, a
// profile with err set when it does not parse.
func loadAuditProfile(profilesDir, mapname string) *auditProfile {
	p := filepath.Join(profilesDir, mapname+".cfg")
	data, err := os.ReadFile(p)
	if err != nil {
		return nil
	}
	prof := &auditProfile{
		path:    p,
		raw:     map[string]string{},
		itemIdx: map[string]int{},
		convarV: map[string]string{},
	}
	_, body, perr := parseKV(string(data))
	if perr != nil {
		prof.err = perr.Error()
		return prof
	}
	for _, ent := range body {
		key := strings.ToLower(ent.key)
		switch {
		case key == "items" && ent.val.isBlk:
			for _, it := range ent.val.blk {
				fields := map[string]string{}
				if it.val.isBlk {
					for _, a := range it.val.blk {
						fields[strings.ToLower(a.key)] = a.val.str
					}
				}
				if at, seen := prof.itemIdx[it.key]; seen {
					prof.items[at].kv = fields
					continue
				}
				prof.itemIdx[it.key] = len(prof.items)
				prof.items = append(prof.items, auditItem{name: it.key, kv: fields})
			}
		case key == "convars" && ent.val.isBlk:
			for _, c := range ent.val.blk {
				name := strings.ToLower(c.key)
				prof.convars = append(prof.convars, kvPair{Key: name, Val: c.val.str})
				prof.convarV[name] = c.val.str
			}
		default:
			prof.raw[key] = ent.val.str
		}
	}
	return prof
}

func profStr(prof *auditProfile, key string) string {
	if prof == nil {
		return ""
	}
	return prof.raw[strings.ToLower(key)]
}

func profStrDefault(prof *auditProfile, key, def string) string {
	if prof == nil {
		return def
	}
	if v, ok := prof.raw[strings.ToLower(key)]; ok {
		return v
	}
	return def
}

func convarOrDefault(cv map[string]string, key, def string) string {
	if v, ok := cv[key]; ok {
		return v
	}
	return def
}

// csvNames is csv_names(s): split on commas, strip, drop empties.
func csvNames(s string) []string {
	out := []string{}
	for _, x := range strings.Split(s, ",") {
		if x = strings.TrimSpace(x); x != "" {
			out = append(out, x)
		}
	}
	return out
}

// ----------------------------------------------------------------- formatting

// pyF0 and pyF1 are f"{x:.0f}" and f"{x:.1f}".
func pyF0(f float64) string { return strconv.FormatFloat(f, 'f', 0, 64) }
func pyF1(f float64) string { return strconv.FormatFloat(f, 'f', 1, 64) }

// pyListRepr renders a []string the way str(list) does: ['a', 'b'].
func pyListRepr(items []string) string {
	parts := make([]string, len(items))
	for i, s := range items {
		parts[i] = pyRepr(s)
	}
	return "[" + strings.Join(parts, ", ") + "]"
}

// orNone is the Python `xs or 'none'` idiom for a list: the repr when it has
// items, the bare word otherwise.
func orNone(items []string) string {
	if len(items) == 0 {
		return "none"
	}
	return pyListRepr(items)
}

// mdEsc is md_escape(): pipes escape, newlines flatten to spaces.
func mdEsc(s string) string {
	s = strings.ReplaceAll(s, "|", `\|`)
	return strings.ReplaceAll(s, "\n", " ")
}

// truncate is Python's s[:n], counted in characters.
func truncate(s string, n int) string { return truncRunes(s, n) }

// pyCSVField renders one csv.DictWriter field with the default dialect
// (QUOTE_MINIMAL, comma delimiter, CRLF line terminator).
func pyCSVField(s string) string {
	if !strings.ContainsAny(s, ",\"\r\n") {
		return s
	}
	return `"` + strings.ReplaceAll(s, `"`, `""`) + `"`
}

// counter is collections.Counter, with the insertion order most_common() ties
// fall back on.
type counter struct {
	order []string
	vals  map[string]int
}

func newCounter() *counter { return &counter{vals: map[string]int{}} }

func (c *counter) inc(k string) {
	if _, seen := c.vals[k]; !seen {
		c.order = append(c.order, k)
	}
	c.vals[k]++
}

func (c *counter) total() int {
	n := 0
	for _, v := range c.vals {
		n += v
	}
	return n
}

// countPair is one (key, count) row of Counter.most_common().
type countPair struct {
	key string
	n   int
}

// mostCommon is Counter.most_common(): count descending, ties in insertion
// order (Python's sort is stable even with reverse=True).
func (c *counter) mostCommon() []countPair {
	items := make([]countPair, 0, len(c.order))
	for _, k := range c.order {
		items = append(items, countPair{key: k, n: c.vals[k]})
	}
	sort.SliceStable(items, func(i, j int) bool { return items[i].n > items[j].n })
	return items
}

// pyDictRepr renders a *counter the way str(dict(counter)) does.
func (c *counter) pyDictRepr() string {
	parts := make([]string, 0, len(c.order))
	for _, k := range c.order {
		parts = append(parts, pyRepr(k)+": "+strconv.Itoa(c.vals[k]))
	}
	return "{" + strings.Join(parts, ", ") + "}"
}

// relPosix is Path.relative_to(REPO).as_posix().
func relPosix(repo, path string) string {
	if rel, err := filepath.Rel(repo, path); err == nil {
		return filepath.ToSlash(rel)
	}
	return filepath.ToSlash(path)
}
