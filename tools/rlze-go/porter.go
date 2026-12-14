package main

// porter.go - port of tools/css2tf2_porter.py section 2 (entity rewrite) and
// section 4 (map profile generation). The asset/pak half lives in pak.go and
// sanitize.go holds the point_servercommand filter.
//
// Output parity is the goal: every counter, every log line and every string the
// Python prints is reproduced here exactly, because the cfg and the console
// output are what a human reviews after a port.

import (
	"fmt"
	"math"
	"regexp"
	"strconv"
	"strings"
)

// stripClassnames are the CS:S-only entities that never survive a port.
var stripClassnames = map[string]struct{}{
	"func_buyzone":          {},
	"func_hostage_rescue":   {},
	"func_bomb_target":      {},
	"hostage_entity":        {},
	"info_hostage_spawn":    {},
	"game_player_equip":     {},
	"info_map_parameters":   {},
	"game_round_end":        {},
	"cs_team_manager":       {},
	"cs_player_manager":     {},
}

// CS:S info_map_parameters FireWinCondition integer codes.
func cssCTWinCode(code int) bool {
	switch code {
	case 1, 4, 5, 6, 7, 10, 11, 13:
		return true
	}
	return false
}

func cssTWinCode(code int) bool {
	switch code {
	case 0, 2, 3, 8, 12, 14:
		return true
	}
	return false
}

// item is one translated weapon pickup, rendered into the map profile.
type item struct {
	name      string
	display   string
	typ       string
	buttons   []string
	relay     string
	templated bool
	classname string
}

// materiaItem is a weapon/logic entity that was detected and translated.
type materiaItem struct {
	classname  string
	targetname string
	children   string
	templated  string
}

// portReport mirrors the Python dataclass field for field.
type portReport struct {
	bluSpawns          int
	redSpawns          int
	teamFiltersPorted  int
	roundWinIOsPorted  int
	nukeHurtsFound     int
	strippedEntities   int
	scaleTriggers      int
	materiaItems       []materiaItem
	items              []item
	adminButtons       []string
	bossCounters       []string
	bossBreakables     []string
	estimatedSetupTime int
	setupSource        string
	setupCandidates    []setupCandidate
	packedFiles        int
	hdrCubemapAliases  int
	unshadowedFiles    int
	renamedMapFiles    int
	servercmdKept      int
	servercmdTranslated int
	servercmdInert     int
	servercmdBlocked   []string
	packedCfgs         []string
}

type setupCandidate struct {
	delay int
	name  string
}

func newPortReport() *portReport {
	return &portReport{estimatedSetupTime: 20, setupSource: "default"}
}

// g6 renders a float the way Python's format spec ":g" does (6 significant
// digits, no trailing zeros). Used for origins and the scale argument.
func g6(f float64) string {
	return strconv.FormatFloat(f, 'g', 6, 64)
}

// g6i renders an already-truncated integer the same way, e.g. 8 -> "8".
func g6i(i int) string {
	return strconv.FormatFloat(float64(i), 'g', 6, 64)
}

// liftOrigin bumps Z by z_lift, keeping the other two components.
func liftOrigin(originStr string, zLift float64) string {
	parts := strings.Fields(originStr)
	if len(parts) != 3 || zLift == 0 {
		return originStr
	}
	x, err1 := strconv.ParseFloat(parts[0], 64)
	y, err2 := strconv.ParseFloat(parts[1], 64)
	z, err3 := strconv.ParseFloat(parts[2], 64)
	if err1 != nil || err2 != nil || err3 != nil {
		return originStr
	}
	return g6(x) + " " + g6(y) + " " + g6(z+zLift)
}

var (
	setupBarrierRe = regexp.MustCompile(`(?i)(door|gate|puerta|verja|barrier|barrera|barricade|wall|train|tren|fence|cage|bridge|shutter|grate)`)
	adminButtonRe  = regexp.MustCompile(`(?i)(admin|stage|level|extreme|zm_mode|nuke|killall)`)
	bossCounterRe  = regexp.MustCompile(`(?i)(boss|bahamut|sephiroth|hp|health|monster|dragon)`)
	bossBreakRe    = regexp.MustCompile(`(?i)(boss|hitbox|crystal|core|monster)`)
	zombieTimerRe  = regexp.MustCompile(`(?i)(afk|spawn|tele|zombie)`)
	itemNameSplit  = regexp.MustCompile(`[_\-\s]+`)
	ioSplitRe      = regexp.MustCompile(`[,\x1b]`)
)

var setupReleaseInputs = map[string]struct{}{
	"break": {}, "open": {}, "kill": {}, "disable": {}, "toggle": {}, "unlock": {},
}

var itemNameNoise = map[string]struct{}{
	"wpn": {}, "weapon": {}, "item": {}, "items": {}, "gun": {},
	"pickup": {}, "materia": {}, "w": {},
}

const itemCarrierModel = "models/items/ammopack_medium.mdl"

// prettyItemName turns "weapon_smg1_rlze" into "Smg1 Rlze" like the Python.
func prettyItemName(tname string) string {
	words := make([]string, 0, 4)
	for _, w := range itemNameSplit.Split(tname, -1) {
		if w != "" {
			words = append(words, w)
		}
	}
	kept := make([]string, 0, len(words))
	for _, w := range words {
		if _, noise := itemNameNoise[strings.ToLower(w)]; !noise {
			kept = append(kept, w)
		}
	}
	if len(kept) == 0 {
		kept = words
	}
	out := make([]string, 0, len(kept))
	for _, w := range kept {
		out = append(out, capitalize(w))
	}
	joined := strings.Join(out, " ")
	if joined == "" {
		return tname
	}
	return truncRunes(joined, 60)
}

// capitalize matches Python's str.capitalize: first rune upper, rest lower.
func capitalize(w string) string {
	r := []rune(strings.ToLower(w))
	if len(r) == 0 {
		return ""
	}
	if r[0] >= 'a' && r[0] <= 'z' {
		r[0] -= 32
	}
	return string(r)
}

func truncRunes(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n])
}

// convertWinIOValue rewrites CS:S FireWinCondition / game_round_end outputs.
func convertWinIOValue(val string, mapParamNames, roundEndNames map[string]struct{}) (string, string) {
	sep := ","
	if strings.Contains(val, "\x1b") {
		sep = "\x1b"
	}
	parts := strings.Split(val, sep)
	if len(parts) < 5 {
		return val, ""
	}
	target, inp, param, delay := parts[0], parts[1], parts[2], parts[3]
	times := strings.Join(parts[4:], sep)
	tLow := strings.ToLower(strings.TrimSpace(target))
	iLow := strings.ToLower(strings.TrimSpace(inp))

	winner := ""
	if _, ok := mapParamNames[tLow]; ok && iLow == "firewincondition" {
		code, err := strconv.Atoi(strings.TrimSpace(param))
		if err != nil {
			code = -1
		}
		switch {
		case cssCTWinCode(code):
			winner = "blu"
		case cssTWinCode(code):
			winner = "red"
		default:
			winner = "draw"
		}
	} else if _, ok := roundEndNames[tLow]; ok {
		switch iLow {
		case "endround_counterterroristswin":
			winner = "blu"
		case "endround_terroristswin":
			winner = "red"
		case "endround_draw":
			winner = "draw"
		}
	}
	if winner == "" {
		return val, ""
	}

	delayOut := delay
	delayStr := strings.TrimSpace(delay)
	if delayStr == "" {
		delayStr = "0"
	}
	if total, err := strconv.ParseFloat(delayStr, 64); err == nil {
		if total < 0 {
			total = 0
		}
		delayOut = g6(total)
	}
	newTarget := "rlze_win_" + winner
	return strings.Join([]string{newTarget, "RoundWin", "", delayOut, times}, sep), winner
}

// buildItemEntities replaces a CS:S weapon with a TF2 carrier prop + pickup relay.
func buildItemEntities(ent kvList, tname string, buttons []string, templated bool) (kvList, kvList, item) {
	carrier := kvList{
		{"classname", "prop_dynamic"},
		{"targetname", tname},
		{"origin", getKVDefault(ent, "origin", "0 0 0")},
		{"angles", getKVDefault(ent, "angles", "0 0 0")},
		{"model", itemCarrierModel},
		{"solid", "0"},
		{"DisableShadows", "1"},
		{"spawnflags", "0"},
	}
	if parent := getKV(ent, "parentname"); parent != "" {
		carrier = append(carrier, kvPair{"parentname", parent})
	}

	relayName := tname + "_rlze_pickup"
	relay := kvList{{"classname", "logic_relay"}, {"targetname", relayName}, {"spawnflags", "0"}}
	for _, kv := range ent {
		if strings.ToLower(kv.Key) != "onplayerpickup" {
			continue
		}
		sep := ","
		if strings.Contains(kv.Val, "\x1b") {
			sep = "\x1b"
		}
		parts := strings.Split(kv.Val, sep)
		if len(parts) > 0 && strings.ToLower(strings.TrimSpace(parts[0])) == "!self" {
			parts[0] = tname
		}
		relay = append(relay, kvPair{"OnTrigger", strings.Join(parts, sep)})
	}

	typ := "gun"
	if len(buttons) > 0 {
		typ = "ability"
	}
	it := item{
		name:      tname,
		display:   prettyItemName(tname),
		typ:       typ,
		buttons:   buttons,
		relay:     relayName,
		templated: templated,
		classname: getKV(ent, "classname"),
	}
	return carrier, relay, it
}

// rewriteEntities is the port of rewrite_entities(). Entities are mutated in
// place (buttons get generated names before the main pass), exactly like the
// Python, and the returned slice is the new lump contents.
func rewriteEntities(entities []kvList, zLift float64, playerScale float64, blockFallDamage bool) ([]kvList, *portReport) {
	report := newPortReport()
	out := make([]kvList, 0, len(entities)+8)

	parentedTo := map[string][]string{}
	templatedNames := map[string]struct{}{}
	mapParamNames := map[string]struct{}{"info_map_parameters": {}}
	roundEndNames := map[string]struct{}{"game_round_end": {}}

	for i := range entities {
		ent := entities[i]
		cls := strings.ToLower(getKV(ent, "classname"))
		tname := strings.ToLower(getKV(ent, "targetname"))
		if p := getKV(ent, "parentname"); p != "" {
			key := strings.ToLower(p)
			parentedTo[key] = append(parentedTo[key], cls)
		}
		if cls == "point_template" {
			for _, kv := range ent {
				if strings.HasPrefix(strings.ToLower(kv.Key), "template") && kv.Val != "" {
					templatedNames[strings.ToLower(kv.Val)] = struct{}{}
				}
			}
		} else if cls == "info_map_parameters" && tname != "" {
			mapParamNames[tname] = struct{}{}
		} else if cls == "game_round_end" && tname != "" {
			roundEndNames[tname] = struct{}{}
		}
	}

	// Buttons parented to an item weapon are that item's "use" triggers.
	weaponNames := map[string]struct{}{}
	for _, e := range entities {
		if strings.HasPrefix(strings.ToLower(getKV(e, "classname")), "weapon_") && getKV(e, "targetname") != "" {
			weaponNames[strings.ToLower(getKV(e, "targetname"))] = struct{}{}
		}
	}
	itemButtons := map[string][]string{}
	unnamedBtn := 0
	for i := range entities {
		e := entities[i]
		cls := strings.ToLower(getKV(e, "classname"))
		if cls != "func_button" && cls != "func_rot_button" {
			continue
		}
		par := strings.ToLower(getKV(e, "parentname"))
		if par == "" {
			continue
		}
		if _, isWeapon := weaponNames[par]; !isWeapon {
			continue
		}
		if getKV(e, "targetname") == "" {
			unnamedBtn++
			setKV(&entities[i], "targetname", fmt.Sprintf("rlze_ibtn_%d", unnamedBtn))
		}
		itemButtons[par] = append(itemButtons[par], getKV(entities[i], "targetname"))
	}
	unnamedItems := 0

	repurposedBuyzone := false
	neededWinEnts := map[string]struct{}{}

	for ni := range entities {
		ent := entities[ni]

		// Rewrite CS:S round-end I/O outputs first.
		for idx := range ent {
			kv := &ent[idx]
			if !strings.HasPrefix(strings.ToLower(kv.Key), "on") {
				continue
			}
			newV, winKind := convertWinIOValue(kv.Val, mapParamNames, roundEndNames)
			if winKind != "" {
				kv.Val = newV
				neededWinEnts[winKind] = struct{}{}
				report.roundWinIOsPorted++
			}
		}

		cls := strings.ToLower(getKV(ent, "classname"))
		tname := getKV(ent, "targetname")

		// 1. Spawns: CT -> BLU (3), T -> RED (2).
		if cls == "info_player_counterterrorist" || cls == "info_player_terrorist" {
			team := "2"
			if cls == "info_player_counterterrorist" {
				team = "3"
			}
			setKV(&ent, "classname", "info_player_teamspawn")
			setKV(&ent, "TeamNum", team)
			if origin := getKV(ent, "origin"); origin != "" {
				setKV(&ent, "origin", liftOrigin(origin, zLift))
			}
			if team == "3" {
				report.bluSpawns++
			} else {
				report.redSpawns++
			}
			entities[ni] = ent
			out = append(out, ent)
			continue
		}

		// 2. Team filters.
		if cls == "filter_activator_team" {
			ft := getKV(ent, "filterteam")
			setKV(&ent, "classname", "filter_activator_tfteam")
			delKV(&ent, "filterteam")
			if ft == "2" || ft == "3" {
				setKV(&ent, "TeamNum", ft)
			}
			report.teamFiltersPorted++
			entities[ni] = ent
			out = append(out, ent)
			continue
		}

		// 3. Repurpose spawn func_buyzone (*N brush model) -> SetModelScale trigger.
		if cls == "func_buyzone" && playerScale != 0 && strings.HasPrefix(getKV(ent, "model"), "*") {
			bmodel := getKV(ent, "model")
			trig := kvList{
				{"classname", "trigger_multiple"},
				{"model", bmodel},
				{"StartDisabled", "0"},
				{"spawnflags", "1"},
				{"wait", "1"},
				{"OnStartTouch", "!activator,SetModelScale," + g6(playerScale) + ",0.1,-1"},
			}
			if blockFallDamage {
				trig = append(trig, kvPair{"OnStartTouch", "!activator,SetDamageFilter,rlze_nofall_filter,0.1,-1"})
			}
			out = append(out, trig)
			repurposedBuyzone = true
			report.scaleTriggers++
			continue
		}

		// 4. Materia / special weapon detector.
		if strings.HasPrefix(cls, "weapon_") || cls == "item_assaultsuit" || cls == "item_kevlar" || cls == "item_defuser" {
			hasIO := false
			for _, kv := range ent {
				if strings.HasPrefix(strings.ToLower(kv.Key), "on") {
					hasIO = true
					break
				}
			}
			var children []string
			if tname != "" {
				children = parentedTo[strings.ToLower(tname)]
			}
			_, isTemplated := templatedNames[strings.ToLower(tname)]
			if tname == "" {
				isTemplated = false
			}
			if tname != "" || hasIO || len(children) > 0 || isTemplated {
				shownName := tname
				if shownName == "" {
					shownName = "<unnamed>"
				}
				childCSV := "none"
				if len(children) > 0 {
					childCSV = strings.Join(children, ",")
				}
				report.materiaItems = append(report.materiaItems, materiaItem{
					classname:  cls,
					targetname: shownName,
					children:   childCSV,
					templated:  pyBoolStr(isTemplated),
				})
				if strings.HasPrefix(cls, "weapon_") && getKV(ent, "origin") != "" && (tname != "" || hasIO) {
					if tname == "" {
						unnamedItems++
						tname = fmt.Sprintf("rlze_item_%d", unnamedItems)
					}
					btns := itemButtons[strings.ToLower(tname)]
					carrier, relay, it := buildItemEntities(ent, tname, btns, isTemplated)
					out = append(out, carrier)
					out = append(out, relay)
					report.items = append(report.items, it)
					report.adminButtons = append(report.adminButtons, btns...)
				}
			}
			// Every CS:S player-equipment / weapon entity is removed, named or not.
			report.strippedEntities++
			continue
		}

		// 5. Strip dead CS:S-only entities.
		if _, strip := stripClassnames[cls]; strip {
			report.strippedEntities++
			continue
		}

		// 6. Count finale nuke trigger_hurts.
		if cls == "trigger_hurt" {
			dmg, err := strconv.ParseFloat(strings.TrimSpace(getKVDefault(ent, "damage", "0")), 64)
			if err != nil {
				dmg = 0
			}
			if dmg >= 5000 && getKVDefault(ent, "StartDisabled", "0") == "1" {
				report.nukeHurtsFound++
			}
		}

		// 7. Redline ZE MapProfile heuristics.
		if (cls == "func_button" || cls == "func_rot_button") && tname != "" {
			if adminButtonRe.MatchString(tname) {
				report.adminButtons = append(report.adminButtons, tname)
			}
		}
		if cls == "math_counter" && tname != "" {
			if bossCounterRe.MatchString(tname) {
				report.bossCounters = append(report.bossCounters, tname)
			}
		}
		if cls == "func_breakable" || cls == "func_physbox" || cls == "func_physbox_multiplayer" {
			if tname != "" {
				hp, err := strconv.Atoi(strings.TrimSpace(getKVDefault(ent, "health", "0")))
				if err != nil {
					hp = 0
				}
				if hp >= 5000 && bossBreakRe.MatchString(tname) {
					report.bossBreakables = append(report.bossBreakables, tname)
				}
			}
		}
		if cls == "logic_auto" {
			for _, kv := range ent {
				kl := strings.ToLower(kv.Key)
				if !strings.HasPrefix(kl, "onmapspawn") && !strings.HasPrefix(kl, "onnewgame") {
					continue
				}
				parts := ioSplitRe.Split(kv.Val, -1)
				if len(parts) < 4 {
					continue
				}
				delay, err := strconv.ParseFloat(strings.TrimSpace(parts[3]), 64)
				if err != nil {
					continue
				}
				name := parts[0] + " " + parts[1]
				if zombieTimerRe.MatchString(kv.Val) && delay >= 10 && delay <= 45 {
					report.setupCandidates = append(report.setupCandidates, setupCandidate{int(delay), name})
				}
				input := strings.ToLower(strings.TrimSpace(parts[1]))
				if _, release := setupReleaseInputs[input]; release {
					if setupBarrierRe.MatchString(parts[0]) && delay >= 10 && delay <= 60 {
						report.setupCandidates = append(report.setupCandidates, setupCandidate{int(delay), name})
					}
				}
			}
		}

		out = append(out, ent)
	}

	// Setup time = the last round-start barrier/zombie release to fire.
	if len(report.setupCandidates) > 0 {
		best := report.setupCandidates[0]
		for _, c := range report.setupCandidates[1:] {
			if c.delay > best.delay || (c.delay == best.delay && c.name > best.name) {
				best = c
			}
		}
		report.estimatedSetupTime = best.delay
		report.setupSource = best.name
	}

	// Global point-entity player scaler.
	if playerScale != 0 {
		out = append(out, kvList{
			{"classname", "logic_auto"},
			{"spawnflags", "1"},
			{"OnMapSpawn", "player,SetModelScale," + g6(playerScale) + ",0.5,-1"},
		})
	}

	if blockFallDamage {
		out = append(out, kvList{
			{"classname", "filter_damage_type"},
			{"targetname", "rlze_nofall_filter"},
			{"damagetype", "32"},
			{"Negated", "1"},
		})
		out = append(out, kvList{
			{"classname", "logic_timer"},
			{"targetname", "rlze_nofall_timer"},
			{"UseRandomTime", "0"},
			{"RefireTime", "3"},
			{"StartDisabled", "0"},
			{"OnTimer", "player,SetDamageFilter,rlze_nofall_filter,0,-1"},
		})
	}

	// Inject TF2 game_round_win entities in sorted kind order: blu, draw, red.
	teamMap := map[string]string{"blu": "3", "red": "2", "draw": "0"}
	for _, kind := range []string{"blu", "draw", "red"} {
		if _, needed := neededWinEnts[kind]; !needed {
			continue
		}
		out = append(out, kvList{
			{"classname", "game_round_win"},
			{"targetname", "rlze_win_" + kind},
			{"TeamNum", teamMap[kind]},
			{"force_map_reset", "1"},
			{"switch_teams", "0"},
		})
	}

	_ = repurposedBuyzone
	return out, report
}

// csvLine reproduces the profile CSV helper: lower-case, dedupe, sort, and drop
// whole trailing names that would overflow the plugin's 1024-char buffer.
func csvLine(title string, items []string) string {
	set := map[string]struct{}{}
	for _, n := range items {
		n = strings.ToLower(strings.TrimSpace(n))
		if n != "" {
			set[n] = struct{}{}
		}
	}
	names := sortedSet(set)
	out := make([]string, 0, len(names))
	size := 0
	for _, n := range names {
		if size+len(n)+1 > 1000 {
			fmt.Printf("    [!] %s: list too long for plugin buffer, dropped '%s' and later entries\n", title, n)
			break
		}
		out = append(out, n)
		size += len(n) + 1
	}
	return fmt.Sprintf("    \"%s\"    \"%s\"", title, strings.Join(out, ","))
}

// generateMapProfile is the port of generate_map_profile().
func generateMapProfile(mapName string, report *portReport, playerScale float64) string {
	tier := "Tier 1 (no map items)"
	if len(report.materiaItems) > 0 {
		tier = "Tier 2 (Map Items - needs rlze_items.smx)"
	}
	setupTime := report.estimatedSetupTime
	if setupTime < 3 {
		setupTime = 3
	}
	if setupTime > 30 {
		setupTime = 30
	}

	var itemsBlock strings.Builder
	if len(report.items) > 0 {
		itemsBlock.WriteString("    \"items\"\n")
		itemsBlock.WriteString("    {\n")
		for _, it := range report.items {
			itemsBlock.WriteString("        \"" + it.name + "\"\n")
			itemsBlock.WriteString("        {\n")
			itemsBlock.WriteString("            \"display\"       \"" + it.display + "\"\n")
			itemsBlock.WriteString("            \"type\"          \"" + it.typ + "\"\n")
			itemsBlock.WriteString("            \"buttons\"       \"" + strings.Join(it.buttons, ",") + "\"\n")
			itemsBlock.WriteString("            \"pickup_relay\"  \"" + it.relay + "\"\n")
			templated := "0"
			if it.templated {
				templated = "1"
			}
			itemsBlock.WriteString("            \"templated\"     \"" + templated + "\"\n")
			itemsBlock.WriteString("        }\n")
		}
		itemsBlock.WriteString("    }\n\n")
	}

	var sb strings.Builder
	sb.WriteString("// Auto-generated by css2tf2_porter.py for " + mapName + "\n")
	sb.WriteString("// Hand edits are lost if the map is ported again. Check with: python3 tools/validate_profiles.py\n")
	sb.WriteString("// Classification: " + tier + "\n")
	sb.WriteString("\"MapProfile\"\n")
	sb.WriteString("{\n")
	sb.WriteString("    \"stage_autowin\"    \"1\"\n\n")
	sb.WriteString(csvLine("ignore_buttons", report.adminButtons) + "\n")
	sb.WriteString(csvLine("boss_counters", report.bossCounters) + "\n")
	sb.WriteString(csvLine("boss_breakables", report.bossBreakables) + "\n\n")
	sb.WriteString(itemsBlock.String())
	sb.WriteString("    \"convars\"\n")
	sb.WriteString("    {\n")
	sb.WriteString("        \"sm_rlze_setup_time\"    \"" + strconv.Itoa(setupTime) + "\"\n")
	sb.WriteString("        \"sm_rlze_ladders\"       \"1\"\n")
	sb.WriteString("    }\n")
	sb.WriteString("}\n")
	return sb.String()
}

// pyBoolStr matches Python's str(bool): "True" / "False".
func pyBoolStr(b bool) string {
	if b {
		return "True"
	}
	return "False"
}

// roundHalfEven is Python's round(float) for the mp_roundtime translation.
func roundHalfEven(f float64) int {
	return int(math.RoundToEven(f))
}
