package main

// audit_report_checks.go - audit() from tools/audit/report.py: sections A-H of
// one map's static audit report.
//
// The Python is the oracle. Where it leans on a Python behaviour that Go does
// not share (dict order, Counter ties, stable sorts, f-string float formats)
// the helper in audit_report_entities.go reproduces it, so both tools emit the
// same markdown for the same raw JSON.

import (
	"fmt"
	"path/filepath"
	"sort"
	"strings"
	"sync"
)

// firstN is a Python slice s[:n].
func firstN[T any](s []T, n int) []T {
	if n < 0 {
		return nil
	}
	if len(s) <= n {
		return s
	}
	return s[:n]
}

// pluginConvarNames mirrors PLUGIN_CVARS: every name created by a CreateConVar()
// in the plugins, cached per repo root like the Python module constant.
var (
	pluginCvarsMu    sync.Mutex
	pluginCvarsCache = map[string]map[string]bool{}
)

func auditPluginCvars(repo string) map[string]bool {
	pluginCvarsMu.Lock()
	defer pluginCvarsMu.Unlock()
	if cached, ok := pluginCvarsCache[repo]; ok {
		return cached
	}
	set := map[string]bool{}
	bounds, err := pluginCvars(filepath.Join(repo, "addons", "sourcemod", "scripting"))
	if err == nil {
		for name := range bounds {
			set[name] = true
		}
	}
	pluginCvarsCache[repo] = set
	return set
}

// auditCmd is one point_servercommand / point_clientcommand output.
type auditCmd struct {
	i    int
	out  auditOutput
	kind string // "server" or "client"
}

// auditCmdRef is one blocked statement, with the entity that sends it.
type auditCmdRef struct {
	i    int
	out  auditOutput
	stmt string
}

// auditPush / auditHurt / auditDoor are the geometry rows section E collects.
type auditPush struct {
	i     int
	speed float64
	dir   string
}

type auditHurt struct {
	i   int
	dmg float64
}

type auditDoor struct {
	i     int
	speed float64
}

// auditMap is audit(d): the whole report for one map's raw JSON.
func auditMap(d *jsonVal, repo string) *auditReport {
	m := jS(d.member("map"))
	R := newAuditReport(m)
	if d.member("fatal") != nil {
		R.add("A", "BLOCKER", "BSP could not be parsed", jS(d.member("fatal")), auditSV,
			"Re-export/re-port the BSP; audit stopped for this map.")
		return R
	}

	ents := auditEntsFromJSON(d.member("entities"))
	E := newAuditEnts(ents)

	var O *auditEnts
	orig := d.member("orig")
	if orig != nil && orig.kind == jsonObj && orig.member("entities") != nil && orig.member("entities").kind != jsonNull {
		O = newAuditEnts(auditEntsFromJSON(orig.member("entities")))
	}

	profilesDir := filepath.Join(repo, "addons", "sourcemod", "configs", "redline_ze", "maps")
	pf := loadAuditProfile(profilesDir, m)
	cv := map[string]string{}
	var items []auditItem
	if pf != nil && pf.err == "" {
		cv = pf.convarV
		items = pf.items
	}

	var scale float64
	hasScale := false
	if v := cv["sm_rlze_player_scale"]; v != "" {
		scale = asFloat(v, 1.0)
		hasScale = true
	}

	// ------------------------------------------------------------------ A. inventory
	if pf == nil {
		extra := ""
		if m == "ze_best_korea_css2_tf2" {
			extra = " (a profile exists only in the VPS configs dir)"
		}
		R.add("A", "MAJOR", "Live BSP has no map profile in the repo",
			fmt.Sprintf("tf/maps/%s exists on the VPS (and on FastDL); no addons/sourcemod/configs/redline_ze/maps/%s.cfg in git%s",
				jS(d.member("bsp")), m, extra),
			auditSV, "Commit the profile (port_work copy) and run validate_profiles.py, or drop the map from rotation.")
		R.Unresolved["B"] = append(R.Unresolved["B"],
			"Profile checks ran against no profile; the live server uses a VPS-only cfg that this audit did not read.")
	} else if pf.err != "" {
		R.add("A", "BLOCKER", "Profile does not parse", fmt.Sprintf("%s: %s", filepath.Base(pf.path), pf.err), auditSV,
			"Fix the KeyValues syntax.")
	} else {
		keys := []string{}
		for k := range pf.raw {
			if !strings.HasPrefix(k, "__") {
				keys = append(keys, k)
			}
		}
		sort.Strings(keys)
		if len(cv) > 0 {
			keys = append(keys, "convars")
		}
		if len(items) > 0 {
			keys = append(keys, "items")
		}
		R.Notes["A"] = append(R.Notes["A"], fmt.Sprintf(
			"Profile `%s` parses; keys used: %s. All keys are read by the plugins (%s:298-330, %s:155-179).",
			relPosix(repo, pf.path), strings.Join(keys, ", "), auditMB, auditIT))

		known := auditPluginCvars(repo)
		for _, c := range pf.convars {
			if !known[c.Key] && !engineCvars[c.Key] {
				R.add("A", "MINOR", "Profile convar is not created by any plugin",
					fmt.Sprintf("%s: \"%s\" \"%s\"", filepath.Base(pf.path), c.Key, c.Val), auditSV,
					"Remove it or fix the name.")
			}
		}
	}
	switch {
	case orig == nil || orig.kind == jsonNull:
		R.Unresolved["A"] = append(R.Unresolved["A"],
			"No original CS:S BSP found on the VPS for this map (TF2-native or source missing): CS:S diffs in C/E are N/A.")
	case orig.member("error") != nil && jS(orig.member("error")) != "" && jS(orig.member("error")) != "None":
		R.Unresolved["A"] = append(R.Unresolved["A"],
			fmt.Sprintf("Original BSP %s: %s", jS(orig.member("bsp")), jS(orig.member("error"))))
	default:
		R.Notes["A"] = append(R.Notes["A"], fmt.Sprintf("Original CS:S BSP: `%s` (%s MB).",
			jS(orig.member("bsp")), pyF0(jnum(orig.member("bsp_size")).float()/1e6)))
	}

	fd := d.member("fastdl")
	if fd != nil && fd.kind == jsonObj {
		switch {
		case !jbool(fd.member("exists")):
			R.add("A", "MAJOR", "No FastDL .bz2 for this map",
				fmt.Sprintf("FastDL root maps/%s.bz2 missing", jS(d.member("bsp"))), auditSV,
				"bzip2 the BSP into the FastDL maps/ dir (clients otherwise download slowly from the game server).")
		case fd.member("matches_bsp") != nil && fd.member("matches_bsp").kind == jsonBool && !fd.member("matches_bsp").b:
			R.add("A", "BLOCKER", "FastDL .bz2 is stale (does not unpack to the live BSP)",
				fmt.Sprintf("maps/%s.bz2 unpacks to %s bytes vs live BSP %s bytes / different MD5",
					jS(d.member("bsp")), jS(fd.member("bz2_unpacked_size")), jS(d.member("bsp_size"))),
				auditSV, "Re-create the .bz2 from the live BSP; new clients get 'map differs from server' otherwise.")
		default:
			R.Notes["A"] = append(R.Notes["A"],
				fmt.Sprintf("FastDL `maps/%s.bz2` unpacks byte-identical to the live BSP.", jS(d.member("bsp"))))
		}
	}

	// ------------------------------------------------------------------ B. profile -> BSP
	ignore := map[string]bool{}
	for _, x := range csvNames(profStr(pf, "ignore_buttons")) {
		ignore[strings.ToLower(x)] = true
	}
	bossCtr := csvNames(profStr(pf, "boss_counters"))
	bossBrk := csvNames(profStr(pf, "boss_breakables"))
	hob := asInt(profStrDefault(pf, "human_only_buttons", "-1"), -1)
	saw := asInt(profStrDefault(pf, "stage_autowin", "-1"), -1)
	debrisOn := convarOrDefault(cv, "sm_rlze_shootable_debris", "1") != "0"
	R.Notes["B"] = append(R.Notes["B"],
		"Every name in the profile exists in this BSP (validate_profiles.py --maps-dir on the VPS: 26 profiles, 0 errors).")

	damageFilterNote := func(e kvList) (string, string) {
		f := aKV(e, "damagefilter", "")
		if f == "" {
			return "", ""
		}
		hits, _ := E.resolve(f)
		if len(hits) == 0 {
			return fmt.Sprintf("damagefilter '%s' does not exist", f), "missing"
		}
		fe := ents[hits[0]]
		fc := aClsOf(fe)
		if fc == "filter_damage_type" {
			dt := asInt(aKV(fe, "damagetype", ""), 0)
			negRaw := aKV(fe, "Negated", "0")
			neg := negRaw != "0" && negRaw != ""
			kinds := map[int]string{
				2:   "bullets (TF2 hitscan only)",
				64:  "blast (TF2 rockets/pipes only)",
				128: "club (TF2 melee only)",
				4:   "slash",
				8:   "burn (flamethrower only)",
				32:  "fall",
			}
			negText := ""
			if neg {
				negText = "(negated) "
			}
			cls := "restrict"
			if neg {
				cls = "neg"
			}
			return fmt.Sprintf("damagefilter '%s' = filter_damage_type %d %s%s", f, dt, negText, kinds[dt]), cls
		}
		note := fmt.Sprintf("damagefilter '%s' = %s", f, fc)
		if tn := aKV(fe, "TeamNum", ""); tn != "" {
			note += " TeamNum " + tn
		}
		return note, "team"
	}

	for _, name := range bossCtr {
		key := strings.ToLower(name)
		idx := []int{}
		for _, i := range E.byName[key] {
			if aClsOf(ents[i]) == "math_counter" {
				idx = append(idx, i)
			}
		}
		if len(idx) == 0 {
			other := []string{}
			for _, i := range E.byName[key] {
				other = append(other, aClsOf(ents[i]))
			}
			R.add("B", "MAJOR", "boss_counters entry is not a math_counter",
				fmt.Sprintf("%s: classes %s", name, orNone(other)), auditSV,
				"Point boss_counters at the math_counter that holds the boss HP.")
			continue
		}
		if len(idx) > 1 {
			descs := []string{}
			for _, i := range firstN(idx, 4) {
				descs = append(descs, aDesc(ents[i], -1))
			}
			R.add("B", "MINOR", "Several math_counters share a boss_counters name",
				fmt.Sprintf("%s: %d math_counter entities (%s)", name, len(idx), strings.Join(descs, ", ")), auditSV,
				"All are hooked (mapbridge:1690); confirm the HUD shows the right one, or give them unique names.")
		}
		e := ents[idx[0]]
		mn, mx, sv := aKV(e, "min", "0"), aKV(e, "max", "0"), aKV(e, "startvalue", "0")
		mods := E.entitiesTargeting(name, setOf("subtract", "add", "setvalue", "setvaluenofire", "sethitmax", "sethitmin", "setmaxvaluenofire"))
		srcs := []string{}
		undamageable := []string{}
		for _, mod := range mods {
			se := ents[mod.src]
			sc := aClsOf(se)
			note := fmt.Sprintf("%s %s -> %s(%s)", aDesc(se, -1), mod.out.key, mod.out.input, mod.out.param)
			if sc == "prop_dynamic" && lowerIn(mod.out.key, "onhealthchanged", "ontakedamage", "onbreak") &&
				asInt(aKV(se, "health", ""), 0) <= 0 {
				note += " [prop_dynamic health 0: takes no damage unless the map sets health later]"
			}
			if sc == "func_breakable" || sc == "func_physbox" || sc == "func_physbox_multiplayer" ||
				strings.HasPrefix(sc, "prop_physics") {
				hp := asInt(aKV(se, "health", ""), 0)
				sf := asInt(aKV(se, "spawnflags", ""), 0)
				fn, fk := damageFilterNote(se)
				flags := []string{}
				if hp <= 0 && sc == "func_breakable" && lowerIn(mod.out.key, "onhealthchanged", "onbreak") {
					flags = append(flags, "health 0 (cannot take damage)")
				}
				if sc == "func_breakable" && sf&1 != 0 {
					flags = append(flags, "Only Break on Trigger")
				}
				if strings.HasPrefix(sc, "func_physbox") && sf&16384 != 0 {
					flag := "debris collision"
					if debrisOn {
						flag += " (made shootable by sm_rlze_shootable_debris)"
					} else {
						flag += " (sm_rlze_shootable_debris is OFF in profile)"
					}
					flags = append(flags, flag)
				}
				if fn != "" {
					flags = append(flags, fn)
				}
				if len(flags) > 0 {
					note += " [" + strings.Join(flags, "; ") + "]"
				}
				if (hp <= 0 && sc == "func_breakable" && !lowerIn(mod.out.key, "onuser1")) ||
					(sf&1 != 0 && sc == "func_breakable") || fk == "missing" {
					undamageable = append(undamageable, note)
				}
				if fk == "restrict" {
					R.add("B", "MINOR", "Boss hitbox only accepts one damage type",
						fmt.Sprintf("%s <- %s: %s", name, aDesc(se, -1), fn), auditNI,
						"Most TF2 classes may be unable to hurt this boss; check in game and widen the filter if so.")
				}
			}
			srcs = append(srcs, note)
		}
		switch {
		case len(mods) == 0 && asFloat(mx, 0) <= 5:
			R.add("B", "MINOR", "boss_counters entry looks like a selector, not boss HP",
				fmt.Sprintf("%s min %s max %s start %s; no Subtract/Add/SetValue output targets it", aDesc(e, -1), mn, mx, sv),
				auditSV, "Drop it from boss_counters unless the HUD should show it.")
		case len(mods) == 0:
			R.add("B", "MAJOR", "Boss counter has no decrement source in the BSP",
				fmt.Sprintf("%s min %s max %s start %s: no Subtract/Add/SetValue output targets it", aDesc(e, -1), mn, mx, sv),
				auditNI, "Find what drives the boss HP (maybe a template-spawned hitbox outputs to it under another name).")
		case len(undamageable) > 0 && len(undamageable) == len(mods):
			R.add("B", "MAJOR", "Every boss HP source looks undamageable",
				fmt.Sprintf("%s: %s", name, strings.Join(firstN(undamageable, 3), " | ")), auditNI,
				"Check the boss can be hurt in TF2; fix flags/health in an entity patch.")
		}
		srcText := "none"
		if len(srcs) > 0 {
			srcText = strings.Join(firstN(srcs, 6), "; ")
			if len(srcs) > 6 {
				srcText += fmt.Sprintf(" (+%d more)", len(srcs)-6)
			}
		}
		R.Notes["B"] = append(R.Notes["B"],
			fmt.Sprintf("boss counter `%s`: min %s, max %s, start %s; %d modifier output(s): %s",
				name, mn, mx, sv, len(mods), srcText))
		R.Playtest = append(R.Playtest, fmt.Sprintf(
			"Boss `%s` (HP %s, %d damage source(s)): HUD HP drops when hit with hitscan, a rocket/pipe, melee and fire; boss dies and the stage continues.",
			name, sv, minInt(len(mods), 99)))
	}

	for _, name := range bossBrk {
		key := strings.ToLower(name)
		idx := E.byName[key]
		okCls := []int{}
		for _, i := range idx {
			c := aClsOf(ents[i])
			if c == "func_breakable" || c == "func_physbox" || c == "func_physbox_multiplayer" ||
				strings.HasPrefix(c, "prop_physics") {
				okCls = append(okCls, i)
			}
		}
		if len(okCls) == 0 {
			classes := []string{}
			for _, i := range idx {
				classes = append(classes, aClsOf(ents[i]))
			}
			R.add("B", "MAJOR", "boss_breakables entry is not a breakable/physbox/prop_physics",
				fmt.Sprintf("%s: classes %s", name, orNone(classes)), auditSV, "Fix the profile entry.")
			continue
		}
		for _, i := range firstN(okCls, 3) {
			e := ents[i]
			sc, hp, sf := aClsOf(e), asInt(aKV(e, "health", ""), 0), asInt(aKV(e, "spawnflags", ""), 0)
			fn, _ := damageFilterNote(e)
			problems := []string{}
			if hp <= 0 && sc == "func_breakable" {
				problems = append(problems, "health 0")
			}
			if sc == "func_breakable" && sf&1 != 0 {
				problems = append(problems, "Only Break on Trigger")
			}
			if sc == "func_breakable" && aKV(e, "material", "") == "7" {
				problems = append(problems, "material 7 Unbreakable Glass")
			}
			if len(problems) > 0 {
				R.add("B", "MAJOR", "Profile boss breakable cannot take damage in TF2",
					fmt.Sprintf("%s: %s", aDesc(e, -1), strings.Join(problems, ", ")), auditSV,
					fmt.Sprintf("mapbridge skips it (%s:1649); remove it from boss_breakables or patch the entity.", auditMB))
			}
			mat := aKV(e, "material", "")
			if mat == "" {
				mat = "-"
			}
			note := fmt.Sprintf("boss breakable `%s`: %s, health %d, spawnflags %d, material %s", name, sc, hp, sf, mat)
			if fn != "" {
				note += ", " + fn
			}
			if strings.HasPrefix(sc, "func_physbox") && sf&16384 != 0 && debrisOn {
				note += ", debris→shootable"
			}
			R.Notes["B"] = append(R.Notes["B"], note)
		}
	}
	// breakables that look like bosses but are not listed
	brkNames := map[string]bool{}
	for _, x := range bossBrk {
		brkNames[strings.ToLower(x)] = true
	}
	for _, c := range []string{"func_breakable", "func_physbox", "func_physbox_multiplayer"} {
		for _, i := range E.byCls[c] {
			e := ents[i]
			n := aNameOf(e)
			hp := asInt(aKV(e, "health", ""), 0)
			if n == "" || brkNames[strings.ToLower(n)] {
				continue
			}
			feedsCounter := false
			for _, o := range aOutputs(e) {
				hits, _ := E.resolve(o.target)
				for _, t := range hits {
					if aClsOf(ents[t]) == "math_counter" {
						feedsCounter = true
					}
				}
			}
			if hp >= 1000 && (feedsCounter || auditBossishRE.MatchString(n)) {
				ev := fmt.Sprintf("%s health %d", aDesc(e, -1), hp)
				if feedsCounter {
					ev += " (outputs into a math_counter)"
				}
				R.add("B", "MINOR", "Boss-like breakable missing from boss_breakables", ev, auditNI,
					"If it is a boss hitbox, add it to boss_breakables so it gets the boss HUD and no barrier glow.")
			}
		}
	}

	// buttons
	btns := []int{}
	for _, c := range auditButtonClasses {
		btns = append(btns, E.byCls[c]...)
	}
	momentary := E.byCls["momentary_rot_button"]
	extraClasses := map[string]bool{}
	for _, c := range strings.Split(profStr(pf, "extra_button_classes"), ",") {
		if c = strings.TrimSpace(c); c != "" {
			extraClasses[strings.ToLower(c)] = true
		}
	}
	for _, i := range momentary {
		e := ents[i]
		if extraClasses["momentary_rot_button"] {
			R.add("H", "MINOR", "momentary_rot_button handled through extra_button_classes",
				fmt.Sprintf("%s; the profile lists momentary_rot_button, so mapbridge glows it and presses it on a hit", aDesc(e, -1)),
				auditNI, "Playtest: hitting it (or holding E) turns it far enough to fire its outputs.")
		} else {
			R.add("H", "MAJOR", "momentary_rot_button is not handled by hit-to-press",
				fmt.Sprintf("%s; the profile's extra_button_classes doesn't list momentary_rot_button", aDesc(e, -1)),
				auditNI, "Add \"extra_button_classes\" \"momentary_rot_button\" to the profile, then playtest; until then only +use turns it.")
		}
	}
	useDoors := []int{}
	for _, c := range []string{"func_door", "func_door_rotating"} {
		for _, i := range E.byCls[c] {
			if asInt(aKV(ents[i], "spawnflags", ""), 0)&256 != 0 {
				useDoors = append(useDoors, i)
			}
		}
	}
	if len(useDoors) > 0 {
		descs := []string{}
		for _, i := range firstN(useDoors, 4) {
			descs = append(descs, aDesc(ents[i], -1))
		}
		R.add("H", "MINOR", "'Use Opens' doors rely on +use",
			fmt.Sprintf("%d func_door/func_door_rotating with spawnflag 256, e.g. %s", len(useDoors), strings.Join(descs, ", ")),
			auditNI, fmt.Sprintf("Only +use opens them (mapbridge forces tf_allow_player_use 1, %s:536); confirm E opens them.", auditMB))
	}
	lockedBtns, onceBtns := []string{}, []string{}
	for _, i := range btns {
		e := ents[i]
		n := strings.ToLower(aNameOf(e))
		sf := asInt(aKV(e, "spawnflags", ""), 0)
		if auditDefaultIgnored[n] && !ignore[n] {
			R.add("B", "MAJOR", "Button name matches mapbridge's built-in ignore list",
				fmt.Sprintf("%s: '%s' is always ignored (%s:265-268) → no glow, no hit-to-press", aDesc(e, -1), n, auditMB),
				auditNI, "If players must press it, rename it in an entity patch or drop the default from the code.")
		}
		if strings.Contains(n, "admin") && !ignore[n] {
			R.Notes["B"] = append(R.Notes["B"],
				fmt.Sprintf("`%s` is skipped as an admin button (name contains 'admin', %s:506).", aNameOf(e), auditMB))
		}
		if sf&2048 != 0 {
			unl := 0
			for _, e2 := range ents {
				for _, o := range aOutputs(e2) {
					if strings.ToLower(o.input) != "unlock" {
						continue
					}
					hits, _ := E.resolve(o.target)
					for _, h := range hits {
						if h == i {
							unl++
						}
					}
				}
			}
			sameInCSS := false
			if O != nil {
				if hid := aKV(e, "hammerid", ""); hid != "" {
					if ids := O.byHid[hid]; len(ids) > 0 {
						sameInCSS = asInt(aKV(O.ents[ids[0]], "spawnflags", ""), 0)&2048 != 0
					}
				}
			}
			if unl == 0 && sameInCSS {
				R.add("B", "MINOR", "Button starts locked and nothing unlocks it (same in CS:S)",
					fmt.Sprintf("%s spawnflags %d; no Unlock output targets it, also locked in the original", aDesc(e, -1), sf),
					auditSV, "Dead content in the original map; no action.")
			} else if unl == 0 {
				R.add("B", "MAJOR", "Button starts locked and nothing unlocks it",
					fmt.Sprintf("%s spawnflags %d (2048 Starts locked); no Unlock output targets it", aDesc(e, -1), sf),
					auditSV, "Check whether it is dead content; if it should work, add the Unlock path.")
			}
			lockedBtns = append(lockedBtns, firstNonEmpty(aNameOf(e), aDesc(e, i)))
		}
		if asFloat(aKV(e, "wait", ""), 0) < 0 {
			onceBtns = append(onceBtns, firstNonEmpty(aNameOf(e), aDesc(e, i)))
		}
		if sf&512 != 0 && sf&(1024|256) == 0 {
			R.Notes["B"] = append(R.Notes["B"], fmt.Sprintf(
				"%s is damage-activated only: TF2 damage presses it natively; mapbridge does not aim-press it (%s:1149).",
				aDesc(e, -1), auditMB))
		}
	}
	unnamedBtns := 0
	for _, i := range btns {
		if aNameOf(ents[i]) == "" {
			unnamedBtns++
		}
	}
	hobText := fmt.Sprintf("%d (profile)", hob)
	if hob == -1 {
		hobText = "-1 (falls back to sm_rlze_zombie_buttons, default 1: zombies can press)"
	}
	R.Notes["B"] = append(R.Notes["B"], fmt.Sprintf(
		"%d func_button/func_rot_button (%d unnamed), %d start locked, %d single-use (wait -1); ignore_buttons lists %d. human_only_buttons = %s.",
		len(btns), unnamedBtns, len(lockedBtns), len(onceBtns), len(ignore), hobText))
	if hob == -1 && len(btns) > 0 {
		R.Unresolved["B"] = append(R.Unresolved["B"],
			"Zombie access to stage buttons: CS:S zombies could +use buttons too, so this is parity, "+
				"but which buttons zombies can exploit needs a playtest (no per-button team filter data in the BSP).")
	}

	// stage autowin
	sayMsgs := []auditCmd{}
	cmdsByEnt := []auditCmd{}
	for i, e := range ents {
		for _, o := range aOutputs(e) {
			if strings.ToLower(o.input) != "command" {
				continue
			}
			hits, _ := E.resolve(o.target)
			tcls := map[string]bool{}
			for _, h := range hits {
				tcls[aClsOf(ents[h])] = true
			}
			switch {
			case tcls["point_servercommand"]:
				cmdsByEnt = append(cmdsByEnt, auditCmd{i, o, "server"})
				if auditSayRE.MatchString(o.param) {
					sayMsgs = append(sayMsgs, auditCmd{i, o, "server"})
				}
			case tcls["point_clientcommand"] || tcls["point_broadcastclientcommand"]:
				cmdsByEnt = append(cmdsByEnt, auditCmd{i, o, "client"})
			}
		}
	}
	stageHits := []auditCmd{}
	for _, sc := range sayMsgs {
		if auditStageRE.MatchString(sc.out.param) {
			stageHits = append(stageHits, sc)
		}
	}
	effSaw := saw
	if effSaw == -1 {
		effSaw = 1
	}
	autowinSrc := "default"
	if saw != -1 {
		autowinSrc = "profile"
	}
	if effSaw == 1 {
		if len(stageHits) == 0 {
			R.Notes["B"] = append(R.Notes["B"], fmt.Sprintf(
				"stage_autowin is on (%s) but no server `say` in the map matches the stage-clear regex (%s:118): the fallback never arms.",
				autowinSrc, auditMB))
		} else {
			R.Notes["B"] = append(R.Notes["B"], fmt.Sprintf(
				"stage_autowin: %d server say message(s) match the stage-clear regex, e.g. `%s`.",
				len(stageHits), truncate(strings.TrimSpace(stageHits[0].out.param), 80)))
			for _, sh := range stageHits {
				if aClsOf(ents[sh.i]) != "logic_auto" {
					continue
				}
				R.add("G", "MINOR", "Stage-clear message fires from logic_auto",
					fmt.Sprintf("%s %s -> say '%s' delay %s", aDesc(ents[sh.i], -1), sh.out.key,
						truncate(strings.TrimSpace(sh.out.param), 70), sh.out.delay),
					auditNI, fmt.Sprintf("mapbridge waits 30s into the round before arming (mapbridge:84); confirm no early auto-win."))
			}
		}
	}

	// items
	templGone, templKeep := []string{}, []string{}
	for _, it := range items {
		iname := it.name
		ik := it.kv
		key := strings.ToLower(iname)
		cidx := []int{}
		for _, i := range E.byName[key] {
			if aClsOf(ents[i]) == "prop_dynamic" {
				cidx = append(cidx, i)
			}
		}
		if len(cidx) == 0 {
			R.add("B", "MAJOR", "Profile item has no prop_dynamic carrier",
				fmt.Sprintf("items/%s: no prop_dynamic named '%s'", iname, iname), auditSV,
				fmt.Sprintf("rlze_items finds carriers by prop_dynamic name (%s:236); re-port or fix the name.", auditIT))
		} else if len(cidx) > 1 {
			R.add("B", "MAJOR", "Several carriers share one item name",
				fmt.Sprintf("items/%s: %d prop_dynamic", iname, len(cidx)), auditSV,
				fmt.Sprintf("FindEntByName returns the first only (%s:196); give each copy its own name/profile entry.", auditIT))
		}
		if kvDefault(ik, "templated", "0") == "1" {
			tps := []int{}
			for _, j := range E.byCls["point_template"] {
				matched := false
				for _, p := range ents[j] {
					if strings.HasPrefix(strings.ToLower(p.Key), "template") && strings.EqualFold(p.Val, iname) {
						matched = true
						break
					}
				}
				if matched {
					tps = append(tps, j)
				}
			}
			keep := []int{}
			for _, j := range tps {
				if asInt(aKV(ents[j], "spawnflags", ""), 0)&1 != 0 {
					keep = append(keep, j)
				}
			}
			// copies spawned with preserved names (sf 2) by a logic_auto before
			// rlze_items resolves (round start + 1.0 s, rlze_items.sp:808)
			early := []int{}
			for _, j := range tps {
				if asInt(aKV(ents[j], "spawnflags", ""), 0)&2 == 0 {
					continue
				}
				for _, io := range E.entitiesTargeting(aNameOf(ents[j]), setOf("forcespawn")) {
					if aClsOf(ents[io.src]) == "logic_auto" && asFloat(io.out.delay, 0) < 1.0 {
						early = append(early, j)
					}
				}
			}
			spawners := []string{}
			for _, j := range tps {
				for _, io := range firstN(E.entitiesTargeting(aNameOf(ents[j]), setOf("forcespawn")), 2) {
					delay := io.out.delay
					if delay == "" {
						delay = "0"
					}
					spawners = append(spawners, fmt.Sprintf("ForceSpawn from %s %s delay %s",
						aDesc(ents[io.src], -1), io.out.key, delay))
				}
			}
			parts := []string{}
			for _, j := range firstN(tps, 2) {
				parts = append(parts, aDesc(ents[j], -1)+" sf "+aKV(ents[j], "spawnflags", "0"))
			}
			tplText := "no point_template lists it in the port"
			if len(parts) > 0 {
				tplText = strings.Join(parts, ", ")
			}
			spawnText := "; no ForceSpawn found"
			if len(spawners) > 0 {
				spawnText = "; " + strings.Join(firstN(spawners, 2), "; ")
			}
			info := iname + " (" + tplText + spawnText + ")"
			if len(keep) > 0 || len(early) > 0 || len(tps) == 0 {
				templKeep = append(templKeep, info)
			} else {
				templGone = append(templGone, info)
			}
		}
		if rl := kvDefault(ik, "pickup_relay", ""); rl != "" {
			found := false
			for _, i := range E.byName[strings.ToLower(rl)] {
				if aClsOf(ents[i]) == "logic_relay" {
					found = true
					break
				}
			}
			if !found {
				R.add("B", "MAJOR", "Item pickup relay missing",
					fmt.Sprintf("items/%s: logic_relay '%s' not in BSP", iname, rl), auditSV, "Re-port the map.")
			}
		}
		for _, b := range csvNames(kvDefault(ik, "buttons", "")) {
			found := false
			for _, i := range E.byName[strings.ToLower(b)] {
				c := aClsOf(ents[i])
				if c == "func_button" || c == "func_rot_button" {
					found = true
					break
				}
			}
			if !found {
				R.add("B", "MAJOR", "Item use-button missing",
					fmt.Sprintf("items/%s: button '%s' not a func_button/func_rot_button", iname, b), auditSV, "Fix the profile.")
			}
		}
		R.Playtest = append(R.Playtest, fmt.Sprintf(
			"Item `%s` (%s): pick up, use (E/R/Mouse3), drop, re-pick; effect fires and cooldown shows.",
			kvDefault(ik, "display", iname), kvDefault(ik, "type", "?")))
	}
	if len(templGone) > 0 {
		R.add("B", "MINOR", "Templated items spawned later by their point_template",
			fmt.Sprintf("%d item(s): the point_template removes the carrier at map spawn (spawnflag 1 not set) and spawns it later: %s",
				len(templGone), strings.Join(templGone, "; ")),
			auditNI, "rlze_items picks the carrier up when its point_template fires OnEntitySpawned (renamed &0001 copies included); playtest each pickup.")
	}
	if len(templKeep) > 0 {
		R.add("B", "MINOR", "Templated items that should be found at round start",
			fmt.Sprintf("%d item(s) whose carrier stays in the world or is spawned early with preserved names: %s",
				len(templKeep), strings.Join(templKeep, "; ")),
			auditNI, "Playtest pickup; later ForceSpawn copies are not tracked.")
	}
	relaysInBSP := []string{}
	for _, i := range E.byCls["logic_relay"] {
		if n := aNameOf(ents[i]); n != "" && strings.HasSuffix(strings.ToLower(n), "_rlze_pickup") {
			relaysInBSP = append(relaysInBSP, n)
		}
	}
	for _, rl := range relaysInBSP {
		base := rl[:len(rl)-len("_rlze_pickup")]
		found := false
		for _, it := range items {
			if strings.EqualFold(it.name, base) {
				found = true
				break
			}
		}
		if !found {
			R.add("B", "MAJOR", "Ported item is missing from the profile",
				fmt.Sprintf("logic_relay '%s' + carrier '%s' are in the BSP but not in the profile items block", rl, base),
				auditSV, "Add the item block (the porter generates it) or the item never works.")
		}
	}
	leftoversW := []int{}
	for _, c := range E.clsOrder {
		if strings.HasPrefix(c, "weapon_") {
			leftoversW = append(leftoversW, E.byCls[c]...)
		}
	}
	if len(leftoversW) > 0 {
		descs := []string{}
		for _, i := range firstN(leftoversW, 5) {
			descs = append(descs, aDesc(ents[i], -1))
		}
		R.add("C", "MAJOR", "CS:S weapon_* entities left in the ported BSP",
			strings.Join(descs, ", "), auditSV,
			"They do not exist in TF2; re-port so they become carriers or are stripped.")
	}
	if O != nil {
		oItems := []int{}
		for _, c := range O.clsOrder {
			if !strings.HasPrefix(c, "weapon_") {
				continue
			}
			for _, i := range O.byCls[c] {
				if aNameOf(O.ents[i]) != "" {
					oItems = append(oItems, i)
				}
			}
		}
		R.Notes["B"] = append(R.Notes["B"], fmt.Sprintf(
			"CS:S original had %d named weapon_* item(s); profile has %d item(s).", len(oItems), len(items)))
		templ := map[string]bool{}
		for _, e := range O.ents {
			if aClsOf(e) != "point_template" {
				continue
			}
			for _, p := range e {
				if strings.HasPrefix(strings.ToLower(p.Key), "template") {
					templ[strings.ToLower(p.Val)] = true
				}
			}
		}
		itemNames := map[string]bool{}
		for _, it := range items {
			itemNames[strings.ToLower(it.name)] = true
		}
		for _, i := range oItems {
			n := strings.ToLower(aNameOf(O.ents[i]))
			if templ[n] && !itemNames[n] {
				R.add("B", "MAJOR", "Templated CS:S item was not ported",
					fmt.Sprintf("%s is spawned by a point_template in the original", aDesc(O.ents[i], -1)), auditSV,
					"Templated items are unsupported (rlze_items:239); needs plugin support or a manual port.")
			}
		}
	}
	if len(E.byCls["game_ui"]) > 0 {
		descs := []string{}
		for _, i := range firstN(E.byCls["game_ui"], 5) {
			descs = append(descs, aDesc(ents[i], -1))
		}
		R.add("H", "MINOR", "Map uses game_ui (CS:S item/vehicle controls)", strings.Join(descs, ", "), auditNI,
			"game_ui exists in TF2, but rlze_items drives item use itself; check these controls still respond.")
	}

	// ------------------------------------------------------------------ C. CS:S leftovers / teams / commands
	cssClasses := make([]string, 0, len(auditCSSOnlyClasses))
	for c := range auditCSSOnlyClasses {
		cssClasses = append(cssClasses, c)
	}
	sort.Strings(cssClasses)
	for _, c := range cssClasses {
		ids := E.byCls[c]
		if len(ids) == 0 {
			continue
		}
		sev := "MINOR"
		if c == "info_player_terrorist" || c == "info_player_counterterrorist" || c == "filter_activator_team" {
			sev = "MAJOR"
		}
		R.add("C", sev, "CS:S-only entity left in BSP: "+c,
			fmt.Sprintf("%dx, e.g. %s", len(ids), aDesc(ents[ids[0]], -1)), auditSV,
			"Strip/convert it in css2tf2_porter.py (STRIP_CLASSNAMES / rewrite_entities).")
	}
	for _, c := range []string{"game_text", "env_hudhint", "game_score", "point_clientcommand"} {
		if n := len(E.byCls[c]); n > 0 {
			R.Notes["C"] = append(R.Notes["C"], fmt.Sprintf("%dx %s.", n, c))
		}
	}
	blu, red, otherSp := []int{}, []int{}, []int{}
	for _, i := range E.byCls["info_player_teamspawn"] {
		switch aKV(ents[i], "TeamNum", "") {
		case "3":
			blu = append(blu, i)
		case "2":
			red = append(red, i)
		default:
			otherSp = append(otherSp, i)
		}
	}
	R.Notes["C"] = append(R.Notes["C"], fmt.Sprintf(
		"Spawns: %d BLU (humans), %d RED (zombies), %d any-team.", len(blu), len(red), len(otherSp)))
	if O != nil {
		ot := len(O.byCls["info_player_terrorist"])
		oct := len(O.byCls["info_player_counterterrorist"])
		R.Notes["C"] = append(R.Notes["C"], fmt.Sprintf("CS:S original: %d CT, %d T spawns.", oct, ot))
	}
	switch {
	case len(blu)+len(otherSp) == 0:
		R.add("G", "BLOCKER", "No BLU spawn points", "info_player_teamspawn TeamNum 3: 0", auditSV,
			"Humans spawn as BLU (core); add spawns.")
	case len(blu)+len(otherSp) < 32:
		ev := fmt.Sprintf("%d BLU/any spawns", len(blu)+len(otherSp))
		if O != nil {
			ev += fmt.Sprintf(" (CS:S original had %d CT)", len(O.byCls["info_player_counterterrorist"]))
		}
		ev += fmt.Sprintf("; every player starts BLU (%s:492-500); tf_avoidteammates 1 (%s:281) lets teammates overlap", auditCO, auditCO)
		R.add("G", "MINOR", "Fewer BLU spawns than a full server", ev, auditNI,
			"Check a full server spawns without anyone stuck in world geometry.")
	}
	if len(red)+len(otherSp) == 0 {
		R.add("G", "MAJOR", "No RED spawn points", "info_player_teamspawn TeamNum 2: 0", auditSV,
			fmt.Sprintf("Zombie respawns teleport to a RED spawn (%s:1043); without one they respawn wherever TF2 puts them.", auditCO))
	}
	tfFilters := E.byCls["filter_activator_tfteam"]
	if len(tfFilters) > 0 {
		tn := newCounter()
		for _, i := range tfFilters {
			tn.inc(aKV(ents[i], "TeamNum", ""))
		}
		R.Notes["C"] = append(R.Notes["C"], fmt.Sprintf(
			"%d filter_activator_tfteam (TeamNum %s); TeamNum 2 = RED = zombies, 3 = BLU = humans, same numbers as CS:S T/CT (%s:718 turns the infected RED).",
			len(tfFilters), tn.pyDictRepr(), auditCO))
	}
	if O != nil {
		for _, i := range O.byCls["filter_activator_team"] {
			oe := O.ents[i]
			hid := aKV(oe, "hammerid", "")
			if hid == "" {
				continue
			}
			ids := E.byHid[hid]
			if len(ids) == 0 {
				continue
			}
			ne := ents[ids[0]]
			if aKV(oe, "Negated", "0") != aKV(ne, "Negated", "0") || aKV(oe, "filterteam", "") != aKV(ne, "TeamNum", "") {
				R.add("C", "MAJOR", "Team filter changed meaning during the port",
					fmt.Sprintf("hammerid %s: CS:S filterteam %s Negated %s -> TF2 TeamNum %s Negated %s",
						hid, aKV(oe, "filterteam", ""), aKV(oe, "Negated", "0"),
						aKV(ne, "TeamNum", ""), aKV(ne, "Negated", "0")),
					auditSV, "Fix the filter conversion in css2tf2_porter.py.")
			}
		}
	}
	// server / client commands
	svCmds, clCmds := newCounter(), newCounter()
	inert := []string{}
	blocked := map[string][]auditCmdRef{}
	blockedOrder := []string{}
	for _, ce := range cmdsByEnt {
		for _, stmt := range strings.Split(ce.out.param, ";") {
			if stmt = strings.TrimSpace(stmt); stmt == "" {
				continue
			}
			verb := strings.ToLower(strings.Fields(stmt)[0])
			if ce.kind == "server" {
				svCmds.inc(verb)
				switch {
				case hasAnyPrefix(verb, servercmdInertPrefixes) || servercmdInertHas(verb):
					inert = append(inert, stmt)
				case verb == "mp_roundtime":
					arg := ""
					if f := strings.Fields(stmt); len(f) > 1 {
						arg = f[1]
					}
					R.add("G", "MINOR", "CS:S round time command not translated",
						fmt.Sprintf("%s %s -> '%s' (minutes, CS:S); TF2 ignores it, so sm_rlze_default_roundtime 900 s applies",
							aDesc(ents[ce.i], -1), ce.out.key, stmt), auditSV,
						fmt.Sprintf("The current porter rewrites it to roundtime_new %s; re-port or entity-patch.",
							pyF0(asFloat(arg, 0)*60)))
				case !auditVerbRE.MatchString(verb):
					R.add("C", "MINOR", "Map message sent to the console without 'say' (never shown)",
						fmt.Sprintf("%s %s -> '%s'", aDesc(ents[ce.i], -1), ce.out.key, truncate(stmt, 80)), auditSV,
						"Prefix with 'say ' in an entity patch if players should see it.")
				case !servercmdAllowedHas(verb):
					if _, seen := blocked[verb]; !seen {
						blockedOrder = append(blockedOrder, verb)
					}
					blocked[verb] = append(blocked[verb], auditCmdRef{ce.i, ce.out, stmt})
				}
			} else {
				clCmds.inc(verb)
			}
		}
	}
	pakCfgs := d.member("pak_cfgs")
	for _, verb := range blockedOrder {
		xs := blocked[verb]
		stmtsSet := map[string]bool{}
		for _, x := range xs {
			stmtsSet[x.stmt] = true
		}
		stmts := []string{}
		for s := range stmtsSet {
			stmts = append(stmts, s)
		}
		sort.Strings(stmts)
		quoted := []string{}
		for _, s := range firstN(stmts, 6) {
			quoted = append(quoted, "'"+truncate(s, 50)+"'")
		}
		ev := fmt.Sprintf("%d output(s), e.g. %s %s -> '%s'; statements: %s",
			len(xs), aDesc(ents[xs[0].i], -1), xs[0].out.key, truncate(xs[0].stmt, 70), strings.Join(quoted, ", "))
		sev, conf := "MAJOR", auditSV
		fix := "Not in the porter allowlist (css2tf2_porter.py SERVERCMD_ALLOWED): remove with an entity patch or re-port."
		if verb == "mp_flashlight" {
			sev = "MINOR"
			fix = fmt.Sprintf("mapbridge forces mp_flashlight 1 (%s:537); a map setting it to 0 turns flashlights off mid-round. Drop it in an entity patch.", auditMB)
		}
		if verb == "exec" {
			live := []string{}
			riskyCfg := map[string]bool{}
			for _, st := range stmts {
				arg := ""
				if f := strings.Fields(st); len(f) > 1 {
					arg = strings.Trim(strings.TrimSpace(st[len(f[0]):]), `"`)
					arg = strings.TrimSpace(arg)
				}
				cfgp := "cfg/" + strings.ToLower(strings.ReplaceAll(arg, "\\", "/"))
				if !strings.HasSuffix(strings.ToLower(arg), ".cfg") {
					cfgp += ".cfg"
				}
				if pakCfgs == nil {
					live = append(live, cfgp+": pak contents not collected")
					continue
				}
				txtVal := pakCfgs.member(cfgp)
				if txtVal == nil {
					live = append(live, cfgp+": not packed (exec fails unless the server has it)")
					continue
				}
				verbs := map[string]bool{}
				for _, ln := range pySplitLines(txtVal.pyStr()) {
					trimmed := strings.TrimSpace(ln)
					if trimmed == "" || strings.HasPrefix(trimmed, "//") {
						continue
					}
					verbs[strings.ToLower(strings.Trim(strings.Fields(trimmed)[0], `"`))] = true
				}
				bad := []string{}
				for v := range verbs {
					if !servercmdAllowedHas(v) && !hasAnyPrefix(v, servercmdInertPrefixes) && !servercmdInertHas(v) {
						bad = append(bad, v)
					}
				}
				sort.Strings(bad)
				for _, v := range bad {
					if !auditHarmlessCfgVerbs[v] {
						riskyCfg[v] = true
					}
				}
				badText := "none"
				if len(bad) > 0 {
					badText = strings.Join(firstN(bad, 10), ", ")
				}
				live = append(live, fmt.Sprintf("%s (packed) sets %d cvars/commands; outside allowlist and not ZR-inert: %s",
					cfgp, len(verbs), badText))
			}
			ev += ". " + strings.Join(live, " | ")
			allPacked := true
			for _, x := range live {
				if !strings.Contains(x, "(packed)") {
					allPacked = false
				}
			}
			if pakCfgs != nil && len(riskyCfg) == 0 && allPacked {
				sev = "MINOR" // only CS:S/ZR settings, mp_flashlight/mp_roundtime and similar no-ops
			} else if len(riskyCfg) > 0 {
				risky := make([]string, 0, len(riskyCfg))
				for v := range riskyCfg {
					risky = append(risky, v)
				}
				sort.Strings(risky)
				ev += ". Verbs that change TF2 state: " + strings.Join(risky, ", ")
			}
			conf = auditNI
			fix = "A map-driven exec runs whatever the cfg holds with server rights; blank the Command in an entity patch (TF2 needs none of these CS:S/ZR settings)."
		}
		R.add("C", sev, "point_servercommand runs a non-allowlisted command: "+verb, ev, conf, fix)
	}
	if len(inert) > 0 {
		uniq := map[string]bool{}
		for _, x := range inert {
			uniq[truncate(x, 50)] = true
		}
		keys := make([]string, 0, len(uniq))
		for k := range uniq {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		R.add("C", "MINOR", "CS:S/ZR server commands left in the map (unknown in TF2, no effect)",
			fmt.Sprintf("%d statement(s): %s", len(inert), strings.Join(firstN(keys, 8), ", ")), auditSV,
			"The current porter drops these (SERVERCMD_INERT_PREFIXES); harmless console noise until re-ported.")
	}
	if len(svCmds.order) > 0 {
		parts := []string{}
		for _, p := range svCmds.mostCommon() {
			parts = append(parts, fmt.Sprintf("%s x%d", p.key, p.n))
		}
		R.Notes["C"] = append(R.Notes["C"], "point_servercommand verbs: "+strings.Join(parts, ", ")+" (all checked against the porter allowlist).")
	}
	if len(clCmds.order) > 0 {
		parts := []string{}
		for _, p := range clCmds.mostCommon() {
			parts = append(parts, fmt.Sprintf("%s x%d", p.key, p.n))
		}
		R.Notes["C"] = append(R.Notes["C"], "point_clientcommand verbs: "+strings.Join(parts, ", ")+".")
		risky := []string{}
		for _, v := range clCmds.order {
			if !lowerIn(v, "play", "playgamesound", "playvol", "say", "echo") {
				risky = append(risky, v)
			}
		}
		if len(risky) > 0 {
			sort.Strings(risky)
			R.add("C", "MINOR", "point_clientcommand sends commands TF2 may refuse",
				"verbs: "+strings.Join(firstN(risky, 8), ", "), auditNI,
				"TF2 only runs FCVAR_SERVER_CAN_EXECUTE commands from the server; check each effect (overlays, fov...) in game.")
		}
	}
	rt := []string{}
	for _, ce := range cmdsByEnt {
		if ce.kind == "server" && strings.HasPrefix(strings.ToLower(strings.TrimSpace(ce.out.param)), "roundtime_new") {
			rt = append(rt, strings.TrimSpace(ce.out.param))
		}
	}
	rtText := "map sends no roundtime_new: sm_rlze_default_roundtime (900 s) applies"
	if len(rt) > 0 {
		uniq := map[string]bool{}
		for _, x := range rt {
			uniq[x] = true
		}
		keys := make([]string, 0, len(uniq))
		for k := range uniq {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		rtText = strings.Join(firstN(keys, 5), ", ")
	}
	R.Notes["G"] = append(R.Notes["G"], fmt.Sprintf("Round time: %s (%s:141).", rtText, auditMB))

	// ------------------------------------------------------------------ D. assets
	miss := d.member("missing")
	kindMeta := map[string][2]string{
		"material":       {"Missing material (purple/black checker)", "Pack the VMT and its VTFs"},
		"texture":        {"Missing texture", "Pack the VTF"},
		"model":          {"Missing model (red ERROR model)", "Pack the .mdl/.vvd/.vtx/.phy set"},
		"model_part":     {"Model file set incomplete (model will not load)", "Pack the missing .vvd/.vtx"},
		"model_material": {"Model material missing (purple/black model)", "Pack the model's VMT/VTF"},
		"model_phy":      {"Collision model (.phy) missing", "Pack the .phy"},
		"sound":          {"Missing sound file (silent)", "Pack it or add it to FastDL"},
		"particle":       {"Particle effect not found in any .pcf", "Pack the .pcf and a maps/<map>_particles.txt manifest"},
	}
	type groupKey struct {
		kind, sev, conf, sub, folder string
		inCSS                        bool
	}
	grouped := map[groupKey][]*jsonVal{}
	var missList []*jsonVal
	if miss != nil && miss.kind == jsonArr {
		missList = miss.arr
	}
	for _, x := range missList {
		kind := jS(x.member("kind"))
		if kind == "sound_unresolved" || kind == "particle_unresolved" {
			R.Unresolved["D"] = append(R.Unresolved["D"],
				fmt.Sprintf("%s ← %s: %s", jS(x.member("asset")), jS(x.member("ref")), jS(x.member("note"))))
			continue
		}
		if _, known := kindMeta[kind]; !known {
			continue
		}
		asset, ref := jS(x.member("asset")), jS(x.member("ref"))
		inCSS := jbool(x.member("in_css"))
		sev, conf, sub := "MAJOR", auditSV, ""
		switch {
		case kind == "material" && strings.Contains("/"+asset, "/tools/"):
			sev, sub = "MINOR", " (tool texture, faces are compiled as nodraw)"
		case kind == "material" && strings.Contains(ref, "r_screenoverlay"):
			sev, conf, sub = "MINOR", auditNI, " (screen overlay)"
		case kind == "material" && strings.Contains(ref, "$crackmaterial"):
			sev, sub = "MINOR", " (broken-glass overlay)"
		case kind == "texture":
			k := ""
			if sm := auditTexKeyInRefRE.FindStringSubmatch(ref); sm != nil {
				k = sm[1]
			}
			if k != "" {
				sub = " (" + k + ")"
			}
			if k != "$basetexture" && k != "$basetexture2" {
				sev = "MINOR"
			}
		case kind == "model_phy":
			if inCSS {
				sev = "MAJOR"
			} else {
				sev = "MINOR"
			}
			conf = auditNI
		case kind == "sound" || kind == "particle":
			sev = "MINOR"
		}
		folder := ""
		if i := strings.LastIndexByte(asset, '/'); i >= 0 {
			folder = asset[:i]
		}
		gk := groupKey{kind, sev, conf, sub, folder, inCSS}
		grouped[gk] = append(grouped[gk], x)
	}
	groupKeys := make([]groupKey, 0, len(grouped))
	for k := range grouped {
		groupKeys = append(groupKeys, k)
	}
	sort.Slice(groupKeys, func(i, j int) bool {
		a, b := groupKeys[i], groupKeys[j]
		if a.kind != b.kind {
			return a.kind < b.kind
		}
		if a.sev != b.sev {
			return a.sev < b.sev
		}
		if a.conf != b.conf {
			return a.conf < b.conf
		}
		if a.sub != b.sub {
			return a.sub < b.sub
		}
		if a.folder != b.folder {
			return a.folder < b.folder
		}
		return !a.inCSS && b.inCSS
	})
	for _, gk := range groupKeys {
		xs := grouped[gk]
		meta := kindMeta[gk.kind]
		assetsSet := map[string]bool{}
		refsSet := map[string]bool{}
		for _, x := range xs {
			assetsSet[jS(x.member("asset"))] = true
			refsSet[jS(x.member("ref"))] = true
		}
		assets := sortedKeys(assetsSet)
		refs := sortedKeys(refsSet)
		tail := ""
		if gk.inCSS {
			tail = " — all present in the CS:S VPK but not packed"
			if O != nil {
				tail += " (porter)"
			}
		} else if gk.kind == "model_phy" {
			tail = " — CS:S has no .phy either (same as the original)"
		} else {
			tail = " — not in TF2, the pakfile or the CS:S VPK (custom content)"
		}
		base := make([]string, 0, len(assets))
		for _, a := range assets {
			if i := strings.LastIndexByte(a, '/'); i >= 0 {
				base = append(base, a[i+1:])
			} else {
				base = append(base, a)
			}
		}
		folderText := gk.folder
		if folderText == "" {
			folderText = "/"
		}
		ev := fmt.Sprintf("%d file(s) in %s: %s; referenced by %s",
			len(assets), folderText, strings.Join(base, ", "), refs[0])
		if len(refs) > 1 {
			ev += fmt.Sprintf(" (+%d more)", len(refs)-1)
		}
		ev += tail
		fix := meta[1]
		if gk.inCSS {
			fix += " from the CS:S VPK"
		}
		R.add("D", gk.sev, meta[0]+gk.sub, ev, gk.conf, fix)
	}
	R.Unresolved["D"] = append(R.Unresolved["D"],
		"Model skins switched at runtime (Skin input / AddOutput skin) are not checked: only the skins props and entities set in the BSP.")
	scapesSet := map[string]bool{}
	for _, x := range missList {
		if jS(x.member("kind")) == "soundscape" {
			scapesSet[jS(x.member("asset"))] = true
		}
	}
	if scapes := sortedKeys(scapesSet); len(scapes) > 0 {
		ev := fmt.Sprintf("%d name(s): %s", len(scapes), strings.Join(firstN(scapes, 6), ", "))
		if len(scapes) > 6 {
			ev += " ..."
		}
		R.add("D", "MINOR", "Soundscapes not defined in TF2 (ambient audio silent)", ev, auditSV,
			fmt.Sprintf("Pack scripts/soundscapes_%s.txt with the CS:S definitions (porter).", m))
	}
	if sky := d.member("sky"); sky != nil && sky.kind == jsonObj {
		for _, side := range sky.obj {
			r := side.val
			ldr, hdr := r.member("ldr"), r.member("hdr")
			ldrNull := ldr == nil || ldr.kind == jsonNull
			hdrNull := hdr == nil || hdr.kind == jsonNull
			switch {
			case ldrNull && hdrNull:
				R.add("D", "MAJOR", "Skybox face missing",
					fmt.Sprintf("skyname '%s' side %s: neither LDR nor _hdr VMT exists", jS(d.member("skyname")), side.key),
					auditSV, "Pack the skybox VMT/VTFs.")
			case ldrNull:
				R.add("D", "MINOR", "Skybox LDR face missing (HDR only)",
					fmt.Sprintf("skyname '%s' side %s", jS(d.member("skyname")), side.key), auditSV,
					"Pack the LDR face for mat_hdr_level 0/1 players.")
			}
		}
	}
	if sb := d.member("shader_bad"); sb != nil && sb.kind == jsonArr {
		for _, pair := range sb.arr {
			if pair.kind != jsonArr || len(pair.arr) < 2 {
				continue
			}
			R.add("D", "MINOR", "Shader not known in TF2",
				fmt.Sprintf("%s: shader '%s'", jS(pair.arr[0]), jS(pair.arr[1])), auditNI,
				"Check the surface in game; swap to a TF2 shader.")
		}
	}
	if nsp := jStringList(d.member("no_surfaceprop")); len(nsp) > 0 {
		R.add("D", "MINOR", "Packed world materials without $surfaceprop",
			fmt.Sprintf("%d VMT(s), e.g. %s", len(nsp), nsp[0]), auditSV,
			"Cosmetic (default footsteps/impacts); add $surfaceprop if it matters.")
	}
	lt := d.member("lighting")
	if lt == nil || lt.kind != jsonObj {
		lt = &jsonVal{kind: jsonObj}
	}
	if !jnum(lt.member("ldr")).isTruthy() && !jnum(lt.member("hdr")).isTruthy() {
		R.add("D", "MAJOR", "No lightmaps (fullbright map)", "lighting lumps 8 and 53 are empty", auditSV,
			"Recompile with VRAD.")
	}
	if len(E.byCls["light_environment"]) == 0 {
		R.Notes["D"] = append(R.Notes["D"], "No light_environment entity (outdoor sun light comes from VRAD only).")
	}
	R.Notes["D"] = append(R.Notes["D"], fmt.Sprintf(
		"Lighting: LDR %s B, HDR %s B, %s cubemaps, %s overlays; checked %s materials, %s models, %s static props, %s sound refs, %s particle systems.",
		jS(lt.member("ldr")), jS(lt.member("hdr")), jS(lt.member("cubemaps")), jS(lt.member("overlays")),
		jS(d.member("materials_checked")), jS(d.member("model_count")), jS(d.member("static_prop_count")),
		jS(d.member("sounds_checked")), jS(d.member("particles_checked"))))
	cubeDirs := jStringList(d.member("pak_dirs"))
	if len(cubeDirs) > 0 {
		hasMapDir := false
		for _, c := range cubeDirs {
			if c == "materials/maps/"+m {
				hasMapDir = true
			}
		}
		if !hasMapDir && jnum(lt.member("cubemaps")).isTruthy() {
			R.add("D", "MINOR", "Cubemaps are packed under the pre-port map name",
				fmt.Sprintf("pak has %s; the engine looks up default cubemaps under materials/maps/%s/", strings.Join(cubeDirs, ", "), m),
				auditNI, "Brushes keep their patched cubemaps; props/models fall back to the default cubemap. Porter: re-path or rebuild cubemaps (buildcubemaps).")
		}
	}
	for _, f := range jStringList(d.member("pak_named")) {
		if sm := auditSoundscapeTxtRE.FindStringSubmatch(f); sm != nil && sm[1] != m {
			R.add("D", "MINOR", "Packed soundscape file has the pre-port map name",
				fmt.Sprintf("%s (engine loads scripts/soundscapes_%s.txt)", f, m), auditSV, "Porter: rename on pack.")
		}
		if sm := auditParticleTxtRE.FindStringSubmatch(f); sm != nil && sm[1] != m {
			R.add("D", "MINOR", "Packed particle manifest has the pre-port map name",
				fmt.Sprintf("%s (engine loads maps/%s_particles.txt)", f, m), auditSV, "Porter: rename on pack.")
		}
	}

	// ------------------------------------------------------------------ E. geometry
	s := scale
	if !hasScale {
		s = 1.0
	}
	scaleSrc := "none set"
	if hasScale {
		scaleSrc = "profile sm_rlze_player_scale"
	}
	R.Notes["E"] = append(R.Notes["E"], fmt.Sprintf(
		"Player scale %s (%s): TF2 hull %dx%d (duck %d) scaled → ≈%s wide, %s tall, %s ducked, vs CS:S %dx%d (duck %d). "+
			"Whether TF2 scales the collision hull with SetModelScale is runtime behaviour (needs a test).",
		pyG(s), scaleSrc, auditTF2Hull[0], auditTF2Hull[1], auditTF2Hull[2],
		pyF0(float64(auditTF2Hull[0])*s), pyF1(float64(auditTF2Hull[1])*s), pyF1(float64(auditTF2Hull[2])*s),
		auditCSSHull[0], auditCSSHull[1], auditCSSHull[2]))
	if s*float64(auditTF2Hull[0]) > float64(auditCSSHull[0]) {
		R.Unresolved["E"] = append(R.Unresolved["E"], fmt.Sprintf(
			"Gaps between %d and %s units wide pass a CS:S player but not a TF2 one; finding them needs collision-geometry analysis that this audit does not do.",
			auditCSSHull[0], pyF0(s*float64(auditTF2Hull[0]))))
	}
	ladEnts := E.byCls["func_ladder"]
	ladText := "not collected"
	if d.member("texdata_ladder") != nil {
		ladders := jStringList(d.member("texdata_ladder"))
		ladText = "none"
		if len(ladders) > 0 {
			ladText = strings.Join(ladders, ", ")
		}
	}
	laddersOn := convarOrDefault(cv, "sm_rlze_ladders", "default 1")
	R.Notes["E"] = append(R.Notes["E"], fmt.Sprintf(
		"%d func_ladder entities (VBSP merges CS:S ladders into world brushes, so 0 does not mean no ladders), ladder textures in texdata: %s; ladders are climbed through CONTENTS_LADDER traces on world brushes (%s:1232, 1302) and func_brush named like sm_rlze_ladder_brush_name (%s:284); sm_rlze_ladders = %s.",
		len(ladEnts), ladText, auditCB, auditCB, laddersOn))

	pushes := []auditPush{}
	for _, i := range E.byCls["trigger_push"] {
		pushes = append(pushes, auditPush{i, asFloat(aKV(ents[i], "speed", ""), 0), aKV(ents[i], "pushdir", "")})
	}
	if len(pushes) > 0 {
		fast := []auditPush{}
		maxSpeed := pushes[0].speed
		for _, p := range pushes {
			if p.speed >= 1000 {
				fast = append(fast, p)
			}
			if p.speed > maxSpeed {
				maxSpeed = p.speed
			}
		}
		R.Notes["E"] = append(R.Notes["E"], fmt.Sprintf(
			"%d trigger_push (max speed %s); %d at ≥1000 u/s.", len(pushes), pyG(maxSpeed), len(fast)))
		if len(fast) > 0 {
			R.Playtest = append(R.Playtest, fmt.Sprintf(
				"Ride the %d fast trigger_push(es) (e.g. %s, speed %s): landing spots are still reachable with TF2 movement.",
				len(fast), aDesc(ents[fast[0].i], -1), pyG(fast[0].speed)))
		}
	}
	hurts := []auditHurt{}
	for _, i := range E.byCls["trigger_hurt"] {
		hurts = append(hurts, auditHurt{i, asFloat(aKV(ents[i], "damage", ""), 0)})
	}
	mid := []auditHurt{}
	for _, h := range hurts {
		if float64(auditHumanHPMin) <= h.dmg && h.dmg < float64(auditZombieHPDefault) {
			mid = append(mid, h)
		}
	}
	if len(mid) > 0 {
		lo, hi := mid[0].dmg, mid[0].dmg
		for _, h := range mid {
			if h.dmg < lo {
				lo = h.dmg
			}
			if h.dmg > hi {
				hi = h.dmg
			}
		}
		R.add("E", "MINOR", "trigger_hurt damage tuned for 100 HP CS:S players",
			fmt.Sprintf("%d trigger_hurt deal %s–%s/s (e.g. %s); instant kill in CS:S, but zombies have %d HP and Heavies 300",
				len(mid), pyG(lo), pyG(hi), aDesc(ents[mid[0].i], -1), auditZombieHPDefault),
			auditNI, "Playtest lasers/kill zones; raise damage in an entity patch where a zombie should die.")
	}
	big := 0
	for _, h := range hurts {
		if h.dmg >= 10000 {
			big++
		}
	}
	R.Notes["E"] = append(R.Notes["E"], fmt.Sprintf("%d trigger_hurt; %d deal ≥10000.", len(hurts), big))

	doors := []auditDoor{}
	for _, c := range []string{"func_door", "func_movelinear", "func_tracktrain"} {
		for _, i := range E.byCls[c] {
			doors = append(doors, auditDoor{i, asFloat(aKV(ents[i], "speed", ""), 0)})
		}
	}
	if len(doors) > 0 {
		maxSpeed := doors[0].speed
		for _, d := range doors {
			if d.speed > maxSpeed {
				maxSpeed = d.speed
			}
		}
		R.Notes["E"] = append(R.Notes["E"], fmt.Sprintf(
			"%d doors/movers/trains (max speed %s).", len(doors), pyG(maxSpeed)))
	}
	R.Unresolved["E"] = append(R.Unresolved["E"],
		"Vents, crawlspaces, low ceilings and player-clip gaps: not computed (needs brush/clip geometry).")

	// ------------------------------------------------------------------ F. engine limits / integrity
	total := len(ents)
	networked := 0
	for _, e := range ents {
		if !hasAnyPrefix(aClsOf(e), auditLogicalPrefixes) {
			networked++
		}
	}
	sprites := 0
	for _, i := range btns {
		n := strings.ToLower(aNameOf(ents[i]))
		if !ignore[n] && !strings.Contains(n, "admin") {
			sprites++
		}
	}
	brkSprites := 0
	for _, c := range []string{"func_breakable", "func_physbox", "func_physbox_multiplayer"} {
		for _, i := range E.byCls[c] {
			e := ents[i]
			hp := asInt(aKV(e, "health", ""), 0)
			if hp > 0 && hp < auditDummyBossHPThreshold &&
				!(c == "func_breakable" && asInt(aKV(e, "spawnflags", ""), 0)&1 != 0) &&
				!brkNames[strings.ToLower(aNameOf(e))] {
				brkSprites++
			}
		}
	}
	players := 64 * 7 // player + ~3 weapons + ~3 wearables each on a full 64-slot server (estimate)
	est := networked + sprites + brkSprites + len(items) + players
	R.Notes["F"] = append(R.Notes["F"], fmt.Sprintf(
		"Entity lump: %d entities, ≈%d networked (edict-using, heuristic); plugin adds ≈%d button + %d breakable glow sprites "+
			"+ %d item orbs; +%d for 64 players ⇒ ≈%d of 2048 edicts. BSP %s MB, pakfile %s files / %s MB.",
		total, networked, sprites, brkSprites, len(items), players, est,
		pyF0(jnum(d.member("bsp_size")).float()/1e6), jS(d.member("pak_count")),
		pyF0(jnum(d.member("pak_bytes")).float()/1e6)))
	switch {
	case est > 2048:
		R.add("F", "MAJOR", "Edict estimate above the 2048 limit on a full server",
			fmt.Sprintf("≈%d networked map entities + %d glow sprites + %d player-owned ⇒ ≈%d", networked, sprites+brkSprites, players, est),
			auditNI, "Check `stats`/edict count on a full server; consider sm_rlze_entity_glows 0 in the profile (R4 in CODE_REVIEW.md).")
	case est > 1800:
		R.add("F", "MINOR", "Edict estimate close to 2048 on a full server", fmt.Sprintf("≈%d", est), auditNI,
			"Watch for 'ED_Alloc: no free edicts' on a full server.")
	}
	dupFirst := ""
	dupCount := 0
	for _, h := range E.hidOrder {
		if len(E.byHid[h]) > 1 {
			dupCount++
			if dupFirst == "" {
				dupFirst = h
			}
		}
	}
	if dupCount > 0 {
		R.add("F", "MINOR", "Duplicate hammerids",
			fmt.Sprintf("%d ids, e.g. %s", dupCount, dupFirst), auditSV,
			"Harmless at runtime; confuses entity patches by hammerid.")
	}
	// outputs to missing targets
	oNames := map[string]string{}
	if O != nil {
		for _, e := range O.ents {
			if n := aNameOf(e); n != "" {
				key := strings.ToLower(n)
				if _, seen := oNames[key]; !seen {
					oNames[key] = aClsOf(e)
				}
			}
		}
	}
	missingT := map[string][]auditCmd{}
	missingOrder := []string{}
	for i, e := range ents {
		for _, o := range aOutputs(e) {
			_, st := E.resolve(o.target)
			if st != "missing" {
				continue
			}
			key := strings.ToLower(o.target)
			if _, seen := missingT[key]; !seen {
				missingOrder = append(missingOrder, key)
			}
			missingT[key] = append(missingT[key], auditCmd{i, o, ""})
		}
	}
	sort.Strings(missingOrder)
	strippedT, preT, unkT := []string{}, []string{}, []string{}
	for _, t := range missingOrder {
		refs := missingT[t]
		ex := refs[0]
		ev := fmt.Sprintf("'%s' ← %s %s.%s", t, aDesc(ents[ex.i], -1), ex.out.key, ex.out.input)
		if len(refs) > 1 {
			ev += fmt.Sprintf(" (+%d more)", len(refs)-1)
		}
		oc := oNames[t]
		_, wasStripped := stripClassnames[oc]
		switch {
		case oc != "" && (wasStripped || strings.HasPrefix(oc, "weapon_") || auditCSSOnlyClasses[oc]):
			strippedT = append(strippedT, ev+" (was "+oc+")")
		case oc != "":
			R.add("F", "MAJOR", "Output target existed in CS:S but is gone after the port", ev+" (was "+oc+")", auditSV,
				"Porter dropped a needed entity; restore it.")
		case O != nil:
			preT = append(preT, ev)
		default:
			unkT = append(unkT, ev)
		}
	}
	if len(strippedT) > 0 {
		R.add("F", "MINOR", "Outputs target CS:S-only entities the porter stripped",
			fmt.Sprintf("%d target(s): %s", len(strippedT), strings.Join(strippedT, "; ")), auditSV,
			"Dead outputs, no effect in TF2 (e.g. weapon equips); porter could drop them too.")
	}
	if len(preT) > 0 {
		R.add("F", "MINOR", "Outputs target entities missing in the CS:S original too",
			fmt.Sprintf("%d target(s): %s", len(preT), strings.Join(preT, "; ")), auditSV,
			"Pre-existing map bugs, same behaviour as CS:S; ignore unless a stage breaks.")
	}
	if len(unkT) > 0 {
		R.add("F", "MINOR", "Outputs target entities that do not exist",
			fmt.Sprintf("%d target(s): %s", len(unkT), strings.Join(unkT, "; ")), auditNI,
			"No CS:S original to compare; could be created at runtime (template/AddOutput).")
	}
	R.Unresolved["F"] = append(R.Unresolved["F"],
		"Inputs that no entity accepts: not checked (needs per-class input tables).")

	// ------------------------------------------------------------------ G. round flow
	winEnts := map[int]bool{}
	for _, i := range E.byCls["game_round_win"] {
		winEnts[i] = true
	}
	winIO := []auditCmd{}
	for i, e := range ents {
		for _, o := range aOutputs(e) {
			hits, _ := E.resolve(o.target)
			hitWin := false
			for _, h := range hits {
				if winEnts[h] {
					hitWin = true
				}
			}
			if (hitWin || strings.HasPrefix(strings.ToLower(o.target), "rlze_win_")) &&
				strings.ToLower(o.input) == "roundwin" {
				winIO = append(winIO, auditCmd{i, o, ""})
			}
		}
	}
	bluWin := []auditCmd{}
	for _, x := range winIO {
		hits, _ := E.resolve(x.out.target)
		for _, h := range hits {
			if aKV(ents[h], "TeamNum", "") == "3" {
				bluWin = append(bluWin, x)
				break
			}
		}
	}
	nukes := []int{}
	for _, h := range hurts {
		if h.dmg >= 5000 && aKV(ents[h.i], "StartDisabled", "") == "1" {
			nukes = append(nukes, h.i)
		}
	}
	paths := []string{}
	if len(bluWin) > 0 {
		paths = append(paths, fmt.Sprintf("%d map output(s) fire a BLU game_round_win (e.g. %s %s)",
			len(bluWin), aDesc(ents[bluWin[0].i], -1), bluWin[0].out.key))
	}
	if len(nukes) > 0 {
		paths = append(paths, fmt.Sprintf("%d start-disabled trigger_hurt ≥5000 (nuke → world-wipe win, %s:161)", len(nukes), auditCO))
	}
	if strings.HasPrefix(m, "zm_") || cv["sm_rlze_zm_mode"] == "1" {
		paths = append(paths, fmt.Sprintf("ZM mode: survivors win when the round timer runs out (%s:1722)", auditCO))
	}
	if len(stageHits) > 0 && effSaw == 1 {
		paths = append(paths, fmt.Sprintf("%d stage-clear say message(s) → stage auto-win", len(stageHits)))
	}
	pathText := "none found"
	if len(paths) > 0 {
		pathText = strings.Join(paths, "; ")
	}
	R.Notes["G"] = append(R.Notes["G"], "Human win paths: "+pathText)
	if len(paths) == 0 {
		R.add("G", "MAJOR", "No static human win path found",
			"no BLU game_round_win output, no start-disabled nuke trigger_hurt, no stage-clear say message", auditNI,
			"Rounds may only end on the timer (zombie win); playtest the final stage and add a win output if needed.")
	}
	for _, x := range winIO {
		se := ents[x.i]
		if aClsOf(se) == "logic_auto" && asFloat(x.out.delay, 0) < 5 {
			R.add("G", "BLOCKER", "Round win fires at map spawn",
				fmt.Sprintf("%s %s -> %s.RoundWin delay %s", aDesc(se, -1), x.out.key, x.out.target, x.out.delay),
				auditSV, "Remove/guard that output.")
		}
	}
	R.Notes["G"] = append(R.Notes["G"], fmt.Sprintf("Setup time: sm_rlze_setup_time = %s.",
		convarOrDefault(cv, "sm_rlze_setup_time", "default 9")))
	R.Playtest = append(R.Playtest,
		"Full round: zombies get released after setup, humans can't be stuck in spawn, round ends with a win (not only on the timer).")
	if hob != 1 && len(btns) > 0 {
		R.Playtest = append(R.Playtest, fmt.Sprintf(
			"Each stage's button chain (%d buttons): every green button can be hit/E-pressed, doors open, and zombies pressing them can't skip or break a stage.",
			len(btns)))
	}
	R.Playtest = append(R.Playtest, "Ladders: climb up/down every ladder as a human and as a zombie (rlze_combat ladder movement).")
	R.Playtest = append(R.Playtest, "End of map: final escape/nuke kills zombies or triggers the BLU win; next round resets doors/items.")

	// ------------------------------------------------------------------ H. plugin-side observations
	if len(templGone) > 0 {
		R.Notes["H"] = append(R.Notes["H"], fmt.Sprintf(
			"%d item(s) here rely on rlze_items' template pickup (point_template OnEntitySpawned).", len(templGone)))
	}
	if len(momentary) > 0 && !extraClasses["momentary_rot_button"] {
		R.Notes["H"] = append(R.Notes["H"], fmt.Sprintf(
			"Set profile key `extra_button_classes` \"momentary_rot_button\" so mapbridge can glow/aim-press %d momentary button(s).",
			len(momentary)))
	}
	if len(mid) > 0 && profStr(pf, "hurt_scale") == "" {
		R.Notes["H"] = append(R.Notes["H"],
			"Consider profile key `hurt_scale` (multiplies trigger_hurt damage) instead of per-map entity patches.")
	}
	if len(E.byCls["team_round_timer"]) == 0 {
		R.Notes["H"] = append(R.Notes["H"], fmt.Sprintf("No team_round_timer in the BSP: rlze_core creates one (%s:1673-1695).", auditCO))
	}
	if !jnum(lt.member("cubemaps")).isTruthy() {
		R.Notes["H"] = append(R.Notes["H"], "No cubemaps compiled.")
	}
	return R
}

// helpers used by the checks above

func firstNonEmpty(a, b string) string {
	if a != "" {
		return a
	}
	return b
}

func kvDefault(m map[string]string, k, d string) string {
	if v, ok := m[k]; ok {
		return v
	}
	return d
}

func sortedKeys(m map[string]bool) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

func hasAnyPrefix(s string, prefixes []string) bool {
	for _, p := range prefixes {
		if strings.HasPrefix(s, p) {
			return true
		}
	}
	return false
}

func servercmdInertHas(verb string) bool {
	_, ok := servercmdInert[verb]
	return ok
}

func servercmdAllowedHas(verb string) bool {
	_, ok := servercmdAllowed[verb]
	return ok
}

// pySplitLines is str.splitlines(): it splits on \r\n, \r and \n and on the
// other line boundaries Python accepts.
func pySplitLines(s string) []string {
	if s == "" {
		return nil
	}
	var out []string
	start := 0
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\r':
			out = append(out, s[start:i])
			if i+1 < len(s) && s[i+1] == '\n' {
				i++
			}
			start = i + 1
		case '\n', '\v', '\f':
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	if start <= len(s) {
		out = append(out, s[start:])
	}
	// splitlines() drops the empty tail produced by a trailing newline.
	if n := len(out); n > 0 && out[n-1] == "" && start == len(s) && len(s) > 0 {
		out = out[:n-1]
	}
	return out
}

// jS is f"{value}" for a decoded JSON value: "None" when absent.
func jS(v *jsonVal) string {
	if v == nil {
		return "None"
	}
	return v.pyStr()
}

// jnum is d.get(key) as a float.
func jnum(v *jsonVal) jsonNumber { return jsonNumber{v} }

// jsonNumber carries a JSON value so a missing or non-numeric one reads as 0
// while staying distinguishable from an explicit 0.
type jsonNumber struct{ v *jsonVal }

func (n jsonNumber) float() float64 {
	if n.v == nil || n.v.kind != jsonNum {
		return 0
	}
	f, err := n.v.num.Float64()
	if err != nil {
		return 0
	}
	return f
}

// isTruthy is Python truthiness for a JSON number.
func (n jsonNumber) isTruthy() bool { return n.float() != 0 }

func jbool(v *jsonVal) bool {
	return v != nil && v.kind == jsonBool && v.b
}

// jStringList is `d.get(key) or []` for a JSON array of strings.
func jStringList(v *jsonVal) []string {
	if v == nil || v.kind != jsonArr {
		return nil
	}
	return v.asStringList()
}
