package main

// porter_parity_test.go - the parity gate for the BSP tools.
//
// A synthetic CS:S map is generated here, so the gate needs no downloaded map
// and runs in CI. It exercises every rewrite branch: spawns, team filters,
// buyzones, items, stripping, round-win outputs, setup timers, the
// point_servercommand filter, pak packing, HDR cubemap aliases and the
// map-named file renames. The Go port must produce the same stdout, the same
// profile and the same lumps as the Python reference.

import (
	"archive/zip"
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// runCmdDir is runCmd with a working directory, so both tools can be pointed at
// the same relative output name in separate directories.
func runCmdDir(t *testing.T, dir string, args ...string) runResult {
	t.Helper()
	cmd := exec.Command(args[0], args[1:]...)
	cmd.Dir = dir
	var buf bytes.Buffer
	cmd.Stdout = &buf
	cmd.Stderr = &buf
	err := cmd.Run()
	code := 0
	if err != nil {
		if ee, ok := err.(*exec.ExitError); ok {
			code = ee.ExitCode()
		} else {
			t.Fatalf("run %s: %v", strings.Join(args, " "), err)
		}
	}
	return runResult{output: normalizeNewlines(buf.String()), code: code}
}
func filepathAbs(t *testing.T, p string) string {
	t.Helper()
	a, err := filepath.Abs(p)
	if err != nil {
		t.Fatal(err)
	}
	return a
}

// entityText serialises entities the way a map stores them.
func entityText(ents []kvList) []byte {
	var sb strings.Builder
	for _, e := range ents {
		sb.WriteString("{\n")
		for _, kv := range e {
			sb.WriteString("\"" + kv.Key + "\" \"" + kv.Val + "\"\n")
		}
		sb.WriteString("}\n")
	}
	return []byte(sb.String() + "\x00")
}

// buildPak zips the given entries with STORED compression.
func buildPak(t *testing.T, entries map[string][]byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, data := range entries {
		hdr := &zip.FileHeader{Name: name, Method: zip.Store}
		w, err := zw.CreateHeader(hdr)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(data); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// buildFixtureMap writes a CS:S-shaped BSP plus a cstrike asset folder.
func buildFixtureMap(t *testing.T, bspPath, assetDir string) {
	t.Helper()

	ents := []kvList{
		{{"classname", "worldspawn"}, {"skyname", "fixture"}, {"message", "unit test"}},
		{{"classname", "info_player_counterterrorist"}, {"origin", "0 0 16"}, {"angles", "0 0 0"}},
		{{"classname", "info_player_counterterrorist"}, {"origin", "64 0 16"}},
		{{"classname", "info_player_terrorist"}, {"origin", "128 0 16"}},
		{{"classname", "filter_activator_team"}, {"filterteam", "2"}, {"targetname", "tf_filter"}},
		{{"classname", "filter_activator_team"}, {"filterteam", "4"}},
		{{"classname", "func_buyzone"}, {"model", "*1"}, {"targetname", "buyzone"}},
		{{"classname", "func_buyzone"}, {"targetname", "buyzone_2"}},
		{{"classname", "trigger_hurt"}, {"damage", "6000"}, {"StartDisabled", "1"}, {"targetname", "nuke_hurt"}},
		{{"classname", "trigger_hurt"}, {"damage", "10"}, {"StartDisabled", "1"}, {"targetname", "small_hurt"}},
		{{"classname", "func_button"}, {"targetname", "admin_button_stage_1"}},
		{{"classname", "func_rot_button"}, {"targetname", "gate_train"}},
		{{"classname", "math_counter"}, {"targetname", "boss_hp"}},
		{{"classname", "func_breakable"}, {"targetname", "boss_core"}, {"health", "9000"}},
		{{"classname", "func_breakable"}, {"targetname", "crate"}, {"health", "9000"}},
		{{"classname", "logic_auto"},
			{"OnMapSpawn", "gate_train,Open,,15,-1"},
			{"OnMapSpawn", "zombie_spawn,ForceSpawn,,30,-1"},
			{"OnMapSpawn", "door_side,Open,,90,-1"},
			{"OnNewGame", "tele_hint,Enable,,12,-1"}},
		{{"classname", "point_servercommand"}, {"targetname", "psc"},
			{"OnMapSpawn", "psc,Command,say hello; mp_roundtime 2; mp_freezetime 5; exec evil.cfg,0,-1"}},
		{{"classname", "point_clientcommand"}, {"targetname", "pcc"},
			{"OnMapSpawn", "pcc,Command,say client side,0,-1"}},
		{{"classname", "point_template"}, {"Template01", "tpl_item"}, {"targetname", "tpl_holder"}},
		{{"classname", "weapon_knife"}, {"targetname", "item_knife"}, {"origin", "10 20 30"},
			{"OnPlayerPickup", "!self,Kill,,0,-1"}},
		{{"classname", "func_button"}, {"parentname", "item_knife"}},
		{{"classname", "weapon_elite"}, {"targetname", "tpl_item"}, {"origin", "5 5 5"},
			{"OnPlayerPickup", "!self,Kill,,0,-1"}},
		{{"classname", "item_kevlar"}, {"origin", "0 0 0"}},
		{{"classname", "func_hostage_rescue"}},
		{{"classname", "env_sprite"}, {"model", "sprites/glow01.spr"}, {"origin", "0 0 40"}},
		{{"classname", "trigger_multiple"}, {"targetname", "nested"},
			{"OnStartTouch", "psc,AddOutput,OnMapSpawn psc:Command:say nested,0,-1"}},
		{{"classname", "trigger_once"}, {"targetname", "vscripted"}, {"vscripts", "bad.nut"}},
		{{"classname", "logic_relay"}, {"targetname", "relay_esc"},
			{"OnTrigger", "\x1bpsc\x1bCommand\x1bsay esc; sv_gravity 200\x1b0\x1b-1"}},
		{{"classname", "info_map_parameters"}, {"targetname", "mapparams"}},
		{{"classname", "game_round_end"}, {"targetname", "roundend"}},
		{{"classname", "trigger_once"}, {"targetname", "win_trigger"},
			{"OnTrigger", "mapparams,FireWinCondition,1,2,-1"},
			{"OnTrigger", "roundend,EndRound_TerroristsWin,,3,-1"}},
		{{"classname", "env_entity_maker"}, {"targetname", "maker"}, {"parentname", "item_knife"}},
	}

	// Minimal IDST model: one texture and one content dir.
	mdl := make([]byte, 420)
	copy(mdl, "IDST")
	putI32 := func(off, v int32) { binaryPut(mdl[off:], uint32(v)) }
	putI32(204, 1)   // numTex
	putI32(208, 240) // texIdx
	putI32(212, 1)   // numCd
	putI32(216, 256) // cdIdx
	putI32(240, 80)  // tex name at 320
	putI32(256, 104) // cd string at 360
	copy(mdl[320:], "thingmat")
	copy(mdl[360:], "models/props/fixture/")

	pak := buildPak(t, map[string][]byte{
		"materials/maps/fixture/c0_0_0.vtf":           []byte("cubemap-ldr"),
		"materials/maps/fixture/c0_0_0.hdr.vtf":       []byte("cubemap-hdr"),
		"maps/fixture_particles.txt":                  []byte("particles"),
		"scripts/soundscapes_fixture.txt":             []byte("soundscapes"),
		"materials/fixture/packed.vmt":                []byte("\"VertexLitGeneric\"\n{\n\"$basetexture\" \"fixture/packed\"\n\"include\" \"fixture/inc.vmt\"\n}\n"),
		"models/props/fixture/thing.mdl":              mdl,
		"docs/README-keep-me.txt":                     []byte("keep"),
	})

	// cs_ / hl2-style asset folder the porter can pack from.
	assets := map[string][]byte{
		"materials/sprites/glow01.vmt":            []byte("\"SpriteCard\"\n{\n\"$basetexture\" \"sprites/glow01\"\n}\n"),
		"materials/sprites/glow01.vtf":            []byte("glow-vtf"),
		"materials/fixture/packed.vtf":            []byte("packed-vtf"),
		"materials/fixture/inc.vmt":               []byte("\"VertexLitGeneric\"\n{\n\"$basetexture\" \"fixture/inc\"\n}\n"),
		"materials/fixture/inc.vtf":               []byte("inc-vtf"),
		"materials/models/props/fixture/thingmat.vmt": []byte("\"VertexLitGeneric\"\n{\n\"$basetexture\" \"fixture/packed\"\n}\n"),
		"models/props/fixture/thing.vvd":          []byte("vvd"),
		"models/props/fixture/thing.dx90.vtx":     []byte("vtx90"),
		"models/props/fixture/thing.dx80.vtx":     []byte("vtx80"),
		"models/props/fixture/thing.sw.vtx":       []byte("vt xsw"),
		"models/props/fixture/thing.phy":          []byte("phy"),
	}
	for name, data := range assets {
		full := filepath.Join(assetDir, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, data, 0o644); err != nil {
			t.Fatal(err)
		}
	}

	// Game lump 35: one sprp child holding one static prop name.
	sprp := make([]byte, 4+128)
	binaryPut(sprp[0:], 1)
	copy(sprp[4:], "models/props/fixture/thing.mdl")

	gameLump := make([]byte, 4+16+len(sprp))
	binaryPut(gameLump[0:], 1)
	copy(gameLump[4:], "sprp")
	binaryPutU16(gameLump[4+4:], 0)                        // flags: not compressed
	binaryPut(gameLump[4+8:], uint32(0))                   // patched once the offset is known
	binaryPut(gameLump[4+12:], uint32(len(sprp)))          // length
	copy(gameLump[4+16:], sprp)

	lumps := make([][]byte, 64)
	lumps[0] = entityText(ents)
	lumps[35] = gameLump
	lumps[40] = pak

	// Lay the file out exactly like the porter's save(): header then lumps.
	headerSize := 8 + 64*16 + 4
	out := make([]byte, headerSize)
	offsets := make([]int64, 64)
	for i, data := range lumps {
		if len(data) == 0 {
			continue
		}
		for len(out)%4 != 0 {
			out = append(out, 0)
		}
		offsets[i] = int64(len(out))
		out = append(out, data...)
	}
	copy(out[0:4], "VBSP")
	binaryPut(out[4:], 20)
	pos := 8
	for i := 0; i < 64; i++ {
		binaryPut(out[pos:], uint32(offsets[i]))
		binaryPut(out[pos+4:], uint32(len(lumps[i])))
		binaryPut(out[pos+8:], 0)
		copy(out[pos+12:pos+16], []byte{0, 0, 0, 0})
		pos += 16
	}
	binaryPut(out[pos:], 42) // map revision

	// Patch the sprp child offset now that the game lump is placed.
	glOfs := int32(offsets[35])
	binaryPut(out[int(glOfs)+4+8:], uint32(glOfs+4+16))

	if err := os.WriteFile(bspPath, out, 0o644); err != nil {
		t.Fatal(err)
	}
}

func binaryPut(b []byte, v uint32) {
	b[0] = byte(v)
	b[1] = byte(v >> 8)
	b[2] = byte(v >> 16)
	b[3] = byte(v >> 24)
}

func binaryPutU16(b []byte, v uint16) {
	b[0] = byte(v)
	b[1] = byte(v >> 8)
}

// comparePortOutputs asserts the two ported maps carry the same content.
func comparePortOutputs(t *testing.T, pyPath, goPath string) {
	t.Helper()
	pa, err := parseBSPFile(pyPath)
	if err != nil {
		t.Fatalf("parse python output: %v", err)
	}
	pb, err := parseBSPFile(goPath)
	if err != nil {
		t.Fatalf("parse go output: %v", err)
	}
	if pa.version != pb.version || pa.mapRevision != pb.mapRevision {
		t.Fatalf("header differs: %d/%d vs %d/%d", pa.version, pa.mapRevision, pb.version, pb.mapRevision)
	}
	for i := 0; i < 64; i++ {
		if i == lumpPakfile {
			continue
		}
		if !bytes.Equal(pa.lumps[i].data, pb.lumps[i].data) {
			t.Fatalf("lump %d differs (%d vs %d bytes)", i, len(pa.lumps[i].data), len(pb.lumps[i].data))
		}
	}
	ea, err := readPak(pa.lumps[lumpPakfile].data)
	if err != nil {
		t.Fatal(err)
	}
	eb, err := readPak(pb.lumps[lumpPakfile].data)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Join(ea.order, "\n") != strings.Join(eb.order, "\n") {
		t.Fatalf("pak entry order differs")
	}
	for _, name := range ea.order {
		if !bytes.Equal(ea.get(name), eb.get(name)) {
			t.Fatalf("pak entry %s differs", name)
		}
	}
}

func TestPorterParity(t *testing.T) {
	py := pythonExe(t)
	rlze := rlzeBinary(t)
	repoRoot := filepathAbs(t, "../..")
	base := t.TempDir()

	fixture := filepath.Join(base, "fixture.bsp")
	assets := filepath.Join(base, "cstrike")
	if err := os.MkdirAll(assets, 0o755); err != nil {
		t.Fatal(err)
	}
	buildFixtureMap(t, fixture, assets)

	variants := []struct {
		name string
		args []string
	}{
		{"default", nil},
		{"nofall", []string{"--no-fall-dmg", "--scale", "0", "--z-lift", "0", "--allow-servercmd", "exec"}},
	}
	for _, v := range variants {
		t.Run(v.name, func(t *testing.T) {
			pyDir := filepath.Join(base, "out-py-"+v.name)
			goDir := filepath.Join(base, "out-go-"+v.name)
			for _, d := range []string{pyDir, goDir} {
				if err := os.MkdirAll(d, 0o755); err != nil {
					t.Fatal(err)
				}
			}
			pyArgs := append([]string{filepath.Join(repoRoot, "tools", "css2tf2_porter.py"), fixture,
				"-o", "ze_fixture_tf2.bsp", "--css-assets", assets}, v.args...)
			goArgs := append([]string{"port", fixture, "-o", "ze_fixture_tf2.bsp", "--css-assets", assets}, v.args...)

			pyRes := runCmdDir(t, pyDir, append([]string{py}, pyArgs...)...)
			goRes := runCmdDir(t, goDir, append([]string{rlze}, goArgs...)...)

			if pyRes.output != goRes.output || pyRes.code != goRes.code {
				t.Fatalf("stdout/exit disagree (py %d, go %d)\n%s",
					pyRes.code, goRes.code, diffOutput(pyRes.output, goRes.output))
			}

			pyCfg, err := os.ReadFile(filepath.Join(pyDir, "ze_fixture_tf2.cfg"))
			if err != nil {
				t.Fatalf("python cfg: %v", err)
			}
			goCfg, err := os.ReadFile(filepath.Join(goDir, "ze_fixture_tf2.cfg"))
			if err != nil {
				t.Fatalf("go cfg: %v", err)
			}
			if normalizeNewlines(string(pyCfg)) != normalizeNewlines(string(goCfg)) {
				t.Fatalf("cfg differs:\n--- python ---\n%s\n--- go ---\n%s", pyCfg, goCfg)
			}

			comparePortOutputs(t,
				filepath.Join(pyDir, "ze_fixture_tf2.bsp"),
				filepath.Join(goDir, "ze_fixture_tf2.bsp"))
		})
	}
}

// TestPatchEntitiesParity runs a reviewed-style patch through both tools.
func TestPatchEntitiesParity(t *testing.T) {
	py := pythonExe(t)
	rlze := rlzeBinary(t)
	repoRoot := filepathAbs(t, "../..")
	base := t.TempDir()
	fixture := filepath.Join(base, "ze_fixture_tf2.bsp")
	assets := filepath.Join(base, "cstrike")
	if err := os.MkdirAll(assets, 0o755); err != nil {
		t.Fatal(err)
	}
	buildFixtureMap(t, fixture, assets)

	patch := filepath.Join(base, "patch.json")
	patchText := `{
  "map": "ze_fixture_tf2",
  "edits": [
    {"why": "set a value", "match": {"classname": "worldspawn"}, "set": {"rlze_probe": "1"}},
    {"why": "drop an output", "match": {"classname": "logic_auto"}, "remove_outputs": ["door_side,Open"]},
    {"why": "add an entity", "add": {"classname": "logic_relay", "targetname": "rlze_added", "spawnflags": "0"}}
  ]
}`
	if err := os.WriteFile(patch, []byte(patchText), 0o644); err != nil {
		t.Fatal(err)
	}

	pyRes := runCmdDir(t, base, py, filepath.Join(repoRoot, "tools", "bsp_entity_patch.py"), fixture, patch, "--check")
	goRes := runCmdDir(t, base, rlze, "patch-entities", fixture, patch, "--check")
	if pyRes.output != goRes.output || pyRes.code != goRes.code {
		t.Fatalf("patch output disagrees (py %d, go %d)\n%s", pyRes.code, goRes.code,
			diffOutput(pyRes.output, goRes.output))
	}

	// Failure path: a match that hits nothing.
	badPatch := filepath.Join(base, "bad.json")
	if err := os.WriteFile(badPatch, []byte(`{"map":"ze_fixture_tf2","edits":[{"why":"bad","match":{"classname":"nope"}}]}`), 0o644); err != nil {
		t.Fatal(err)
	}
	pyRes = runCmdDir(t, base, py, filepath.Join(repoRoot, "tools", "bsp_entity_patch.py"), fixture, badPatch, "--check")
	goRes = runCmdDir(t, base, rlze, "patch-entities", fixture, badPatch, "--check")
	if pyRes.output != goRes.output || pyRes.code != goRes.code {
		t.Fatalf("patch error disagrees (py %d, go %d)\n%s", pyRes.code, goRes.code,
			diffOutput(pyRes.output, goRes.output))
	}
}

// TestAuditMissingParity compares the missing-asset report on the fixture.
func TestAuditMissingParity(t *testing.T) {
	py := pythonExe(t)
	rlze := rlzeBinary(t)
	repoRoot := filepathAbs(t, "../..")
	base := t.TempDir()
	fixture := filepath.Join(base, "fixture.bsp")
	assets := filepath.Join(base, "cstrike")
	if err := os.MkdirAll(assets, 0o755); err != nil {
		t.Fatal(err)
	}
	buildFixtureMap(t, fixture, assets)

	tf2 := filepath.Join(base, "tf2server")
	for _, d := range []string{"tf", "hl2"} {
		if err := os.MkdirAll(filepath.Join(tf2, d), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	fixtureArchive := filepath.Join(tf2, "tf", "materials", "fixture", "loose.vmt")
	if err := os.MkdirAll(filepath.Dir(fixtureArchive), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(fixtureArchive, []byte("loose"), 0o644); err != nil {
		t.Fatal(err)
	}

	pyRes := runCmdDir(t, base, py, filepath.Join(repoRoot, "tools", "audit_missing.py"), fixture, "--tf2", tf2)
	goRes := runCmdDir(t, base, rlze, "audit-missing", fixture, "--tf2", tf2)
	if pyRes.output != goRes.output || pyRes.code != goRes.code {
		t.Fatalf("audit output disagrees (py %d, go %d)\n%s", pyRes.code, goRes.code,
			diffOutput(pyRes.output, goRes.output))
	}
}
