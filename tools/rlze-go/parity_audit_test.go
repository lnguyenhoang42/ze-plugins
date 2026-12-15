package main

// parity_audit_test.go - the audit-report parity gate.
//
// Builds a corpus of raw audit JSON in a throw-away repo, runs the Python
// reference (tools/audit/report.py) there, then runs `rlze audit-report` on the
// same tree and requires identical output files. The Python is copied into the
// temp tree so its REPO constant resolves there, leaving the checkout untouched.

import (
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"testing"
)

// auditCorpus is the raw JSON the gate feeds both implementations. Between them
// the documents reach every section of the report: profile and item checks,
// CS:S diffs, skybox and asset findings, command allowlisting and round flow.
var auditCorpus = map[string]string{
	"ze_corpus": zeCorpusJSON,
	"ze_light":  zeLightJSON,
	"ze_broken": zeBrokenJSON,
}

// auditCorpusProfiles are the profiles the corpus maps use.
var auditCorpusProfiles = map[string]string{
	"ze_corpus": `"MapProfile"
{
    "ignore_buttons"       "s1_button"
    "boss_counters"        "boss1,boss2,sel,missing_ctr"
    "boss_breakables"      "boss1_hitbox,glass_brk,nope"
    "extra_button_classes" ""
    "human_only_buttons"   "0"
    "stage_autowin"        "1"
    "convars"
    {
        "sm_rlze_setup_time" "12"
        "sm_rlze_nonsense"   "1"
        "sv_gravity"         "800"
    }
    "items"
    {
        "key_carrier"
        {
            "type"         "key"
            "pickup_relay" "key_rlze_pickup"
            "buttons"      "door_btn,ghost_btn"
            "templated"    "1"
            "display"      "Cell Key"
        }
        "ghost_carrier"
        {
            "type"         "boost"
            "pickup_relay" "nope_relay"
            "templated"    "0"
        }
    }
}
`,
	"ze_broken": `"MapProfile"
{
    "ignore_buttons" "x"
`,
}

func findRepoRoot(t *testing.T) string {
	t.Helper()
	dir, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 8; i++ {
		if _, err := os.Stat(filepath.Join(dir, "tools", "audit", "report.py")); err == nil {
			return dir
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	t.Skip("repository root not found")
	return ""
}

func copyFileT(t *testing.T, src, dst string) {
	t.Helper()
	data, err := os.ReadFile(src)
	if err != nil {
		t.Fatalf("read %s: %v", src, err)
	}
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dst, data, 0o644); err != nil {
		t.Fatalf("write %s: %v", dst, err)
	}
}

func auditPython(t *testing.T) string {
	t.Helper()
	for _, name := range []string{"python", "python3"} {
		if p, err := exec.LookPath(name); err == nil {
			return p
		}
	}
	t.Skip("no python interpreter on PATH")
	return ""
}

// readAuditOutputs returns every generated report file, keyed by name, with
// CRLF folded to LF (Python's text-mode writes translate newlines on Windows).
func readAuditOutputs(t *testing.T, repo string) map[string]string {
	t.Helper()
	entries, err := os.ReadDir(filepath.Join(repo, "audit"))
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".md") && !strings.HasSuffix(e.Name(), ".csv") {
			continue
		}
		data, err := os.ReadFile(filepath.Join(repo, "audit", e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		out[e.Name()] = strings.ReplaceAll(string(data), "\r\n", "\n")
	}
	return out
}

func auditOutputNames(m map[string]string) []string {
	names := make([]string, 0, len(m))
	for k := range m {
		names = append(names, k)
	}
	sort.Strings(names)
	return names
}

// firstDiff renders the first differing line so a failure is actionable.
func firstDiff(want, got string) string {
	wl := strings.Split(want, "\n")
	gl := strings.Split(got, "\n")
	for i := 0; i < len(wl) || i < len(gl); i++ {
		var w, g string
		if i < len(wl) {
			w = wl[i]
		}
		if i < len(gl) {
			g = gl[i]
		}
		if w != g {
			return "line " + strconv.Itoa(i+1) + ":\n  python: " + w + "\n  go    : " + g
		}
	}
	return "no line differs"
}

func TestParityAuditReport(t *testing.T) {
	python := auditPython(t)
	src := findRepoRoot(t)

	work := t.TempDir()
	for _, rel := range []string{
		"tools/audit/report.py",
		"tools/css2tf2_porter.py",
		"tools/validate_profiles.py",
	} {
		copyFileT(t, filepath.Join(src, filepath.FromSlash(rel)), filepath.Join(work, filepath.FromSlash(rel)))
	}
	profilesDir := filepath.Join(work, "addons", "sourcemod", "configs", "redline_ze", "maps")
	cfgPaths, err := filepath.Glob(filepath.Join(src, "addons", "sourcemod", "configs", "redline_ze", "maps", "*.cfg"))
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range cfgPaths {
		copyFileT(t, p, filepath.Join(profilesDir, filepath.Base(p)))
	}
	spPaths, err := filepath.Glob(filepath.Join(src, "addons", "sourcemod", "scripting", "rlze_*.sp"))
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range spPaths {
		copyFileT(t, p, filepath.Join(work, "addons", "sourcemod", "scripting", filepath.Base(p)))
	}

	rawDir := filepath.Join(work, "audit", "raw")
	if err := os.MkdirAll(rawDir, 0o755); err != nil {
		t.Fatal(err)
	}
	for name, body := range auditCorpus {
		if err := os.WriteFile(filepath.Join(rawDir, name+".json"), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for name, body := range auditCorpusProfiles {
		if err := os.WriteFile(filepath.Join(profilesDir, name+".cfg"), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	cmd := exec.Command(python, filepath.Join(work, "tools", "audit", "report.py"))
	cmd.Dir = work
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("python report.py failed: %v\n%s", err, out)
	}
	want := readAuditOutputs(t, work)
	if len(want) < 5 {
		t.Fatalf("python wrote only %d report files", len(want))
	}

	// Clear Python's output so the Go run cannot pass by leaving stale files.
	for name := range want {
		if err := os.Remove(filepath.Join(work, "audit", name)); err != nil {
			t.Fatal(err)
		}
	}
	if code := cmdAuditReport([]string{"--repo", work}); code != 0 {
		t.Fatalf("rlze audit-report exit %d", code)
	}
	got := readAuditOutputs(t, work)

	wantNames := auditOutputNames(want)
	gotNames := auditOutputNames(got)
	if strings.Join(wantNames, ",") != strings.Join(gotNames, ",") {
		t.Fatalf("file sets differ:\n  python: %v\n  go    : %v", wantNames, gotNames)
	}
	for _, name := range wantNames {
		if want[name] != got[name] {
			t.Errorf("%s is not byte-identical:\n%s", name, firstDiff(want[name], got[name]))
		}
	}
}

// ----------------------------------------------------------------- corpus

const zeCorpusJSON = `{"map": "ze_corpus", "bsp": "ze_corpus_tf2.bsp", "bsp_size": 50000000, "bsp_mtime": 1700000000.25, "bsp_version": 20, "map_revision": 7,
"lump_sizes": {"0": 100, "40": 5000},
"entities": [
[["classname","worldspawn"],["skyname","ze_corpus_sky"],["maxpropscreenwidth","-1"]],
[["classname","math_counter"],["targetname","boss1"],["hammerid","101"],["min","0"],["max","5000"],["startvalue","5000"]],
[["classname","func_breakable"],["targetname","boss1_hitbox"],["hammerid","102"],["health","0"],["spawnflags","0"],["damagefilter","bossfilter"],["OnHealthChanged","boss1,Subtract,1,,0,-1"]],
[["classname","filter_damage_type"],["targetname","bossfilter"],["hammerid","103"],["damagetype","64"],["Negated","0"]],
[["classname","func_button"],["targetname","s1_button"],["hammerid","104"],["spawnflags","2048"],["wait","-1"]],
[["classname","func_button"],["targetname","level1_button"],["hammerid","105"],["spawnflags","0"],["wait","0"]],
[["classname","func_button"],["targetname","door_btn"],["hammerid","106"],["spawnflags","0"],["OnPressed","door,Open,,,0,-1"]],
[["classname","momentary_rot_button"],["targetname","spin"],["hammerid","107"]],
[["classname","func_door"],["targetname","door"],["hammerid","108"],["spawnflags","256"],["speed","150"]],
[["classname","func_door_rotating"],["targetname","rdoor"],["hammerid","109"],["spawnflags","256"],["speed","90"]],
[["classname","info_player_teamspawn"],["targetname","sp_blu"],["hammerid","110"],["TeamNum","3"]],
[["classname","info_player_teamspawn"],["targetname","sp_red"],["hammerid","111"],["TeamNum","2"]],
[["classname","logic_relay"],["targetname","key_rlze_pickup"],["hammerid","112"]],
[["classname","point_template"],["targetname","item_tpl"],["hammerid","113"],["template01","key_carrier"],["spawnflags","0"]],
[["classname","prop_dynamic"],["targetname","key_carrier"],["hammerid","114"],["model","models/props/key.mdl"],["skin","0"]],
[["classname","logic_auto"],["targetname","auto1"],["hammerid","115"],["OnMapSpawn","win_ent,RoundWin,,,0,-1"],["OnMapSpawn","svcmd,Command,say Stage 1 beaten,,0,-1"]],
[["classname","game_round_win"],["targetname","win_ent"],["hammerid","116"],["TeamNum","3"]],
[["classname","trigger_hurt"],["targetname","laser"],["hammerid","117"],["damage","200"],["StartDisabled","0"]],
[["classname","trigger_hurt"],["targetname","nuke"],["hammerid","118"],["damage","10000"],["StartDisabled","1"]],
[["classname","trigger_push"],["targetname","boost"],["hammerid","119"],["speed","1200"],["pushdir","0 0 100"]],
[["classname","env_soundscape"],["targetname","ss"],["hammerid","120"],["soundscape","amb.myscape"]],
[["classname","info_particle_system"],["targetname","fx"],["hammerid","121"],["effect_name","boom_fx"]],
[["classname","ambient_generic"],["targetname","snd"],["hammerid","122"],["message","ambience/bird.wav"]],
[["classname","point_servercommand"],["targetname","svcmd"],["hammerid","123"]],
[["classname","point_servercommand"],["targetname","sv_bad"],["hammerid","124"]],
[["classname","point_clientcommand"],["targetname","cl"],["hammerid","125"]],
[["classname","logic_relay"],["targetname","svtalk"],["hammerid","126"],["OnTrigger","svcmd,Command,exec zombie.cfg,,0,-1"],["OnTrigger","sv_bad,Command,sv_cheats 1,,0,-1"]],
[["classname","logic_relay"],["targetname","svtalk2"],["hammerid","127"],["OnTrigger","sv_bad,Command,mp_flashlight 0,,0,-1"],["OnTrigger","svcmd,Command,roundtime_new 600,,0,-1"]],
[["classname","logic_relay"],["targetname","svtalk3"],["hammerid","128"],["OnTrigger","sv_bad,Command,Hello, world,,0,-1"],["OnTrigger","svcmd,Command,exec nosuch.cfg,,0,-1"]],
[["classname","logic_relay"],["targetname","oldrefs"],["hammerid","129"],["OnTrigger","old_gun,Trigger,,,0,-1"],["OnTrigger","old_prop,Trigger,,,0,-1"],["OnTrigger","nowhere_at_all,Trigger,,,0,-1"]],
[["classname","logic_relay"],["targetname","cltalk"],["hammerid","130"],["OnTrigger","cl,Command,r_screenoverlay overlay/x,,0,-1"]],
[["classname","game_text"],["targetname","txt"],["hammerid","131"]],
[["classname","weapon_ak47"],["targetname","ak"],["hammerid","132"]],
[["classname","func_ladder"],["targetname","lad"],["hammerid","133"]],
[["classname","light_environment"],["targetname","sun"],["hammerid","134"]],
[["classname","func_breakable"],["targetname","boss_crystal"],["hammerid","135"],["health","2000"],["spawnflags","0"]],
[["classname","func_breakable"],["targetname","glass_brk"],["hammerid","136"],["health","500"],["spawnflags","0"],["material","7"]],
[["classname","func_physbox"],["targetname","crate"],["hammerid","137"],["health","300"],["spawnflags","16384"]],
[["classname","math_counter"],["targetname","boss2"],["hammerid","138"],["min","0"],["max","100"],["startvalue","100"]],
[["classname","math_counter"],["targetname","boss2"],["hammerid","139"],["min","0"],["max","100"],["startvalue","100"]],
[["classname","math_counter"],["targetname","sel"],["hammerid","140"],["min","0"],["max","3"],["startvalue","3"]],
[["classname","info_map_parameters"],["targetname","mp"],["hammerid","141"]],
[["classname","filter_activator_tfteam"],["targetname","teamf"],["hammerid","400"],["TeamNum","2"],["Negated","0"]],
[["classname","func_button"],["targetname","dupe_a"],["hammerid","150"]],
[["classname","func_button"],["targetname","dupe_b"],["hammerid","150"]]
],
"lighting": {"ldr": 0, "hdr": 0, "worldlights_ldr": 0, "worldlights_hdr": 0, "cubemaps": 0, "overlays": 0},
"pak_count": 40, "pak_bytes": 5000000,
"pak_dirs": ["materials/maps/ze_cssname"],
"pak_named": ["scripts/soundscapes_ze_cssname.txt", "maps/ze_cssname_particles.txt", "maps/ze_corpus.nav"],
"pak_cfgs": {"cfg/zombie.cfg": "sv_cheats 1\nzr_foo 1\nmp_flashlight 0\n"},
"texdata_count": 12, "texdata_ladder": ["materials/metal/ladder01.vmt"],
"skyname": "ze_corpus_sky",
"sky": {"up": {"ldr": "pak", "hdr": null}, "dn": {"ldr": null, "hdr": null}, "lf": {"ldr": "tf", "hdr": "pak"}, "rt": {"ldr": "pak", "hdr": "pak"}, "ft": {"ldr": "pak", "hdr": "pak"}, "bk": {"ldr": "pak", "hdr": "pak"}},
"vmt_in_pak_checked": 20,
"shader_bad": [["materials/bad.vmt", "Water"]],
"no_surfaceprop": ["materials/plain.vmt"],
"materials_checked": 20, "model_count": 3,
"sprp_version": 10, "static_prop_count": 2, "static_prop_models": 2,
"sounds_checked": 4, "particles_checked": 1,
"missing": [
 {"kind":"material","asset":"materials/maps/ze_corpus/a.vmt","ref":"world surface (texdata)","in_css":false,"note":""},
 {"kind":"material","asset":"materials/tools/toolsnodraw.vmt","ref":"world surface (texdata)","in_css":false,"note":""},
 {"kind":"material","asset":"materials/overlay/o.vmt","ref":"logic_relay#5 'x' [r_screenoverlay]","in_css":false,"note":""},
 {"kind":"material","asset":"materials/crack/c.vmt","ref":"logic_relay#5 'x' [$crackmaterial]","in_css":false,"note":""},
 {"kind":"texture","asset":"materials/maps/ze_corpus/b.vtf","ref":"materials/maps/ze_corpus/b.vmt [$bumpmap]","in_css":false,"note":""},
 {"kind":"texture","asset":"materials/maps/ze_corpus/c.vtf","ref":"materials/maps/ze_corpus/c.vmt [$basetexture]","in_css":true,"note":""},
 {"kind":"model","asset":"models/props/gone.mdl","ref":"prop_dynamic#3 'x'","in_css":true,"note":""},
 {"kind":"model_part","asset":"models/props/gone.vvd","ref":"prop_dynamic#3 'x'","in_css":true,"note":""},
 {"kind":"model_material","asset":"models/props/mat.vmt","ref":"models/props/gone.mdl (2 $cdmaterials dirs tried)","in_css":false,"note":""},
 {"kind":"model_phy","asset":"models/props/phys.phy","ref":"prop_physics#4 'y'","in_css":true,"note":""},
 {"kind":"model_phy","asset":"models/props/nophys.phy","ref":"prop_physics#5 'z'","in_css":false,"note":""},
 {"kind":"sound","asset":"sound/ambience/bird.wav","ref":"ambient_generic#21 'snd' hammerid 122 [message]","in_css":false,"note":""},
 {"kind":"particle","asset":"boom_fx","ref":"info_particle_system#20 'fx' hammerid 121","in_css":false,"note":""},
 {"kind":"sound_unresolved","asset":"soundscript:explode_1","ref":"ambient_generic#9 'x' [message]","in_css":false,"note":"soundscript list unavailable"},
 {"kind":"particle_unresolved","asset":"spark_fx","ref":"info_particle_system#8 'y'","in_css":false,"note":"stock .pcf files unreadable on this server"},
 {"kind":"soundscape","asset":"amb.myscape","ref":"env_soundscape#19 'ss'","in_css":false,"note":""}
],
"fastdl": {"exists": true, "mtime": 1700000001.5, "older_than_bsp": true, "matches_bsp": false, "bz2_unpacked_size": 49000000},
"orig": {"bsp": "ze_cssname.bsp", "bsp_size": 40000000, "entities": [
[["classname","worldspawn"],["skyname","ze_cssname"]],
[["classname","func_breakable"],["targetname","boss1_hitbox"],["hammerid","102"],["health","0"]],
[["classname","filter_activator_team"],["targetname","oldfilter"],["hammerid","400"],["filterteam","3"],["Negated","0"]],
[["classname","info_player_counterterrorist"],["targetname","ct1"],["hammerid","401"]],
[["classname","info_player_terrorist"],["targetname","t1"],["hammerid","402"]],
[["classname","weapon_ak47"],["targetname","old_gun"],["hammerid","403"]],
[["classname","prop_dynamic"],["targetname","old_prop"],["hammerid","404"],["model","models/old.mdl"]],
[["classname","point_template"],["targetname","tpl2"],["hammerid","405"],["template01","old_gun"]]
]},
"content_index": {"tf": 1, "hl2": 1, "css": 1, "loose": 0, "soundscripts": 1, "soundscripts_ok": true, "soundscapes": 1, "soundscapes_ok": true, "pcf_ok": true, "pcf_files": 1}}`

const zeLightJSON = `{"map": "ze_light", "bsp": "ze_light.bsp", "bsp_size": 9000000, "bsp_mtime": 1700000100.5, "bsp_version": 20, "map_revision": 2,
"lump_sizes": {"0": 10},
"entities": [
[["classname","info_player_teamspawn"],["targetname","sp_blu"],["hammerid","1"],["TeamNum","3"]],
[["classname","info_player_teamspawn"],["targetname","sp_red"],["hammerid","2"],["TeamNum","2"]],
[["classname","logic_relay"],["targetname","r"],["hammerid","3"],["OnTrigger","ghost_target,Trigger,,,0,-1"]],
[["classname","team_round_timer"],["targetname","timer"],["hammerid","4"]],
[["classname","logic_auto"],["targetname","auto"],["hammerid","5"],["OnMapSpawn","r,Trigger,,,0,-1"]]
],
"lighting": {"ldr": 200000, "hdr": 100000, "worldlights_ldr": 4, "worldlights_hdr": 4, "cubemaps": 5, "overlays": 2},
"pak_count": 3, "pak_bytes": 700000,
"pak_dirs": ["materials/maps/ze_oldname"],
"pak_named": ["scripts/soundscapes_ze_oldname.txt", "maps/ze_oldname_particles.txt"],
"pak_cfgs": {},
"texdata_count": 4, "texdata_ladder": [],
"skyname": "ze_light_sky",
"sky": {"up": {"ldr": "pak", "hdr": "pak"}, "dn": {"ldr": "pak", "hdr": "pak"}, "lf": {"ldr": "pak", "hdr": "pak"}, "rt": {"ldr": "pak", "hdr": "pak"}, "ft": {"ldr": "pak", "hdr": "pak"}, "bk": {"ldr": "pak", "hdr": "pak"}},
"vmt_in_pak_checked": 4,
"shader_bad": [],
"no_surfaceprop": [],
"materials_checked": 4, "model_count": 0,
"sprp_version": null, "static_prop_count": 0, "static_prop_models": 0,
"sounds_checked": 0, "particles_checked": 0,
"missing": [
 {"kind":"material","asset":"materials/maps/ze_light/x.vmt","ref":"world surface (texdata)","in_css":false,"note":""}
],
"content_index": {"tf": 1, "hl2": 1, "css": 0, "loose": 0, "soundscripts": 0, "soundscripts_ok": false, "soundscapes": 0, "soundscapes_ok": false, "pcf_ok": false, "pcf_files": 0}}`

const zeBrokenJSON = `{"map": "ze_broken", "bsp": "ze_broken.bsp", "bsp_size": 1000000, "bsp_mtime": 1700000200.75, "bsp_version": 20, "map_revision": 1,
"entities": [
[["classname","logic_relay"],["targetname","r"],["hammerid","1"],["OnTrigger","ghost_target,Trigger,,,0,-1"]],
[["classname","team_round_timer"],["targetname","timer"],["hammerid","2"]]
],
"lighting": {"ldr": 100, "hdr": 0, "cubemaps": 0, "overlays": 0},
"pak_count": 0, "pak_bytes": 0, "pak_dirs": [], "pak_named": [], "pak_cfgs": {},
"texdata_count": 0, "texdata_ladder": [], "skyname": "", "sky": {},
"vmt_in_pak_checked": 0, "shader_bad": [], "no_surfaceprop": [],
"materials_checked": 0, "model_count": 0, "sprp_version": null,
"static_prop_count": 0, "static_prop_models": 0, "sounds_checked": 0, "particles_checked": 0,
"missing": [], "content_index": {}}`
