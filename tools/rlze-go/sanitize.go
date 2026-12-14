package main

// sanitize.go - port of the point_servercommand filter from css2tf2_porter.py.
//
// Redline turns sv_allow_point_servercommand on, so every "Command" input a map
// sends runs as server console input. Only allowlisted verbs survive a port; the
// rest is removed and reported so a human can review it.

import (
	"regexp"
	"strconv"
	"strings"
)

var servercmdAllowed = map[string]struct{}{
	"say": {}, "say_team": {}, "sm_say": {}, "sm_csay": {}, "sm_hsay": {}, "sm_tsay": {},
	"roundtime_new": {}, "mp_restartgame": {}, "sm_slay": {},
	"sv_gravity": {}, "sv_airaccelerate": {}, "sv_accelerate": {}, "sv_friction": {},
	"sv_wateraccelerate": {}, "sv_maxspeed": {}, "phys_pushscale": {}, "sv_turbophysics": {},
}

var servercmdInertPrefixes = []string{"zr_", "zombie_", "ammo_"}

var servercmdInert = map[string]struct{}{
	"mp_freezetime": {}, "mp_buytime": {}, "mp_startmoney": {},
	"sv_enablebunnyhopping": {}, "mat_colorcorrection": {},
}

var clientcmdClasses = map[string]struct{}{
	"point_clientcommand": {}, "point_broadcastclientcommand": {},
}

var scriptInputs = map[string]struct{}{
	"runscriptcode": {}, "runscriptfile": {}, "callscriptfunction": {}, "callprivatescriptfunction": {},
}

var scriptKeys = map[string]struct{}{"vscripts": {}, "thinkfunction": {}}

var controlCharsRe = regexp.MustCompile(`[\x00-\x1f\x7f]`)

// pyRepr (profiles.go) renders a string the way Python's repr() does; the
// servercmd filter reuses it for statements it removes.

// sanitizeStatement returns the statement to keep, or "" to drop it.
func sanitizeStatement(stmt string, allowed map[string]struct{}, report *portReport) string {
	if controlCharsRe.MatchString(stmt) {
		// a newline would start a second, unchecked command
		report.servercmdBlocked = append(report.servercmdBlocked, pyRepr(stmt))
		return ""
	}
	fields := strings.Fields(stmt)
	verb := ""
	if len(fields) > 0 {
		verb = strings.ToLower(fields[0])
	}
	if verb == "" {
		return ""
	}
	if verb == "mp_roundtime" {
		secs := 0
		if len(fields) > 1 {
			if v, err := strconv.ParseFloat(fields[1], 64); err == nil {
				secs = roundHalfEven(v * 60)
			}
		}
		if secs > 0 {
			report.servercmdTranslated++
			return "roundtime_new " + strconv.Itoa(secs)
		}
		report.servercmdInert++
		return ""
	}
	if _, ok := allowed[verb]; ok {
		report.servercmdKept++
		return stmt
	}
	for _, p := range servercmdInertPrefixes {
		if strings.HasPrefix(verb, p) {
			report.servercmdInert++
			return ""
		}
	}
	if _, ok := servercmdInert[verb]; ok {
		report.servercmdInert++
		return ""
	}
	report.servercmdBlocked = append(report.servercmdBlocked, stmt)
	return ""
}

// sanitizeCommandParam sanitises a ';'-separated server command line.
func sanitizeCommandParam(param string, allowed map[string]struct{}, report *portReport) string {
	parts := strings.Split(param, ";")
	kept := make([]string, 0, len(parts))
	for _, st := range parts {
		if r := sanitizeStatement(strings.TrimSpace(st), allowed, report); r != "" {
			kept = append(kept, r)
		}
	}
	if len(kept) == 0 {
		return ""
	}
	return strings.Join(kept, ";")
}

// sanitizeAddOutput handles AddOutput "<output> target:input:param:delay:times".
// The second result is false when the output must be dropped: an empty
// parameter is legitimate (it means "reset this keyvalue"), so "" cannot also
// mean "drop".
func sanitizeAddOutput(param string, allowed map[string]struct{}, report *portReport, isClientTarget func(string) bool) (string, bool) {
	head, rest, _ := strings.Cut(strings.TrimSpace(param), " ")
	if _, isScript := scriptKeys[strings.ToLower(head)]; isScript {
		report.servercmdBlocked = append(report.servercmdBlocked, "[vscript AddOutput] "+param)
		return "", false
	}
	sub := strings.SplitN(rest, ":", 5)
	if len(sub) < 3 {
		return param, true // a plain keyvalue change
	}
	inp := strings.ToLower(strings.TrimSpace(sub[1]))
	if _, isScript := scriptInputs[inp]; isScript {
		report.servercmdBlocked = append(report.servercmdBlocked, "[vscript AddOutput] "+param)
		return "", false
	}
	if inp == "addoutput" {
		if _, keep := sanitizeAddOutput(sub[2], allowed, report, isClientTarget); keep {
			return param, true
		}
		return "", false
	}
	if inp == "command" && !isClientTarget(sub[0]) {
		cleaned := sanitizeCommandParam(sub[2], allowed, report)
		if cleaned == "" {
			return "", false
		}
		sub[2] = cleaned
		return head + " " + strings.Join(sub, ":"), true
	}
	return param, true
}

// sanitizeServerCommands rewrites the entity list in place.
func sanitizeServerCommands(entities []kvList, report *portReport, extraAllowed []string) {
	allowed := make(map[string]struct{}, len(servercmdAllowed)+len(extraAllowed))
	for k := range servercmdAllowed {
		allowed[k] = struct{}{}
	}
	for _, v := range extraAllowed {
		allowed[strings.ToLower(v)] = struct{}{}
	}

	clientTargets := make(map[string]struct{}, len(clientcmdClasses))
	for k := range clientcmdClasses {
		clientTargets[k] = struct{}{}
	}
	for _, ent := range entities {
		if _, isClient := clientcmdClasses[strings.ToLower(getKV(ent, "classname"))]; isClient {
			if name := getKV(ent, "targetname"); name != "" {
				clientTargets[strings.ToLower(name)] = struct{}{}
			}
		}
	}
	serverNames := map[string]struct{}{}
	for _, ent := range entities {
		if strings.ToLower(getKV(ent, "classname")) == "point_servercommand" {
			if name := getKV(ent, "targetname"); name != "" {
				serverNames[strings.ToLower(name)] = struct{}{}
			}
		}
	}
	for name := range serverNames {
		delete(clientTargets, name) // a name shared with a point_servercommand also hits the server
	}
	isClientTarget := func(target string) bool {
		t := strings.ToLower(strings.TrimSpace(target))
		if strings.Contains(t, "*") {
			return false
		}
		_, ok := clientTargets[t]
		return ok
	}

	for ei := range entities {
		ent := entities[ei]
		newKVs := make(kvList, 0, len(ent))
		for _, kv := range ent {
			if _, isScript := scriptKeys[strings.ToLower(kv.Key)]; isScript {
				report.servercmdBlocked = append(report.servercmdBlocked, "[vscript keyvalue] "+kv.Key+" "+kv.Val)
				continue
			}
			sep := ","
			if strings.Contains(kv.Val, "\x1b") {
				sep = "\x1b"
			}
			parts := strings.SplitN(kv.Val, sep, 5)
			if len(parts) >= 3 {
				target := parts[0]
				inp := strings.ToLower(strings.TrimSpace(parts[1]))
				if _, isScript := scriptInputs[inp]; isScript {
					report.servercmdBlocked = append(report.servercmdBlocked,
						"[vscript input] "+target+":"+parts[1]+" "+parts[2])
					continue
				}
				if inp == "command" && !isClientTarget(target) {
					cleaned := sanitizeCommandParam(parts[2], allowed, report)
					if cleaned == "" {
						continue // nothing safe left
					}
					parts[2] = cleaned
					kv.Val = strings.Join(parts, sep)
				} else if inp == "addoutput" {
					cleaned, keep := sanitizeAddOutput(parts[2], allowed, report, isClientTarget)
					if !keep {
						continue
					}
					parts[2] = cleaned
					kv.Val = strings.Join(parts, sep)
				}
			}
			newKVs = append(newKVs, kv)
		}
		entities[ei] = newKVs
	}
}
