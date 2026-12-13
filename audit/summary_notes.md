## Systemic issues and porter bugs

These come from looking across all maps; the per-map rows above are their instances.

### 1. FastDL archives go stale after an entity patch (BLOCKER) [STATIC-VERIFIED]

`ze_ffvii_mako_reactor_v5_3_tf2` and `ze_infected_tramway_v3_3_tf2` were entity-patched on 2026-12-12
(`tools/entity_patches/*.json`, originals in `~/rlze_map_backups/*.bsp.orig`), but their `maps/*.bsp.bz2` on the
FastDL web root still unpack to the pre-patch BSP (different size and MD5). A new player who downloads either map
gets a file that does not match the server's and cannot join it.

Fix: re-run `bzip2 -k` for a BSP every time it changes, and add "rebuild the FastDL .bz2" to the deploy
checklist in AGENTS.md and to `tools/bsp_entity_patch.py`'s workflow. `tools/audit/run_audit.sh` re-checks every
map's .bz2 byte-for-byte.

### 2. Porter: `parse_vmt_dependencies` drops textures after an unquoted value (MAJOR) [STATIC-VERIFIED]

`css2tf2_porter.py:835` matches `"key" "value"` pairs with one regex. When a VMT line has an unquoted value
(`"$translucent" 1`, the usual style in CS:S decal VMTs), the regex consumes the *next* key as that value, so the
following `"$basetexture" "decals/..."` is never seen and its VTF is never packed. Unquoted keys/values
(`$basetexture decals/x`) are not matched at all.

Reproduce:

```
python -c "import sys; sys.path.insert(0,'tools'); import css2tf2_porter as P; print(P.parse_vmt_dependencies(b'\"LightmappedGeneric\"\n{\n\"\$translucent\" 1\n\"\$basetexture\" \"decals/siteB\"\n}'))"
# -> set()   (expected {'materials/decals/siteb.vtf'})
```

This is why so many maps show `materials/decals/*.vmt` packed without their `.vtf` (purple/black decals): every
one of those VTFs is in the CS:S VPK. The fix belongs in `css2tf2_porter.py` (tokenise the VMT like
`validate_profiles.parse_kv` does instead of one pair regex), plus a unit test with an unquoted value; then
re-pack the affected maps. `tools/audit/bsp_extract.py` uses a tokenising parser and also follows `$envmap`,
`$selfillummask`, `$dudvmap`, `$crackmaterial`, `$bottommaterial`, `$underwateroverlay`, which the porter's
`VMT_TEX_KEYS` does not.

### 3. Porter: map-name-keyed files keep the pre-port name (MINOR) [STATIC-VERIFIED]

The engine loads `maps/<map>_particles.txt`, `scripts/soundscapes_<map>.txt` and default cubemaps from
`materials/maps/<map>/` using the *current* map name. The porter renames the BSP to `<map>_tf2` but packs these
files under the CS:S name, so packed particle manifests and soundscapes are never loaded, and props fall back to
the default cubemap. Fix in `css2tf2_porter.py`: rename those pak entries on pack.

### 4. Ported before the current sanitiser (MAJOR on some maps) [STATIC-VERIFIED]

Several live BSPs still contain `point_servercommand` statements the current porter would drop or rewrite:
`exec <packed cfg>` (the cfgs are CS:S/ZR settings packed in the map), `mp_flashlight`, `mp_roundtime` (not
translated to `roundtime_new`, so the 900 s default applies), and ZR-only `zr_*`/`zombie_*` noise. Their port
logs on the VPS (`~/port_logs/*.log`, 2026-12-05) have no "Server Commands" line, which the current porter
prints (`css2tf2_porter.py:1175`), so they were ported before the sanitiser existed. Re-porting with the current porter, or an entity patch
per map, removes them.

### 5. Existing tools: false positives in `audit_missing.py` (MINOR, tooling) [STATIC-VERIFIED]

`collect_entity_assets` keeps `.spr` in `env_sprite` model paths (`materials/sprites/glow01.spr.vmt`, the
engine uses `materials/sprites/glow01.vmt`) and asks for both `sky<side>` and `sky_hdr<side>` skybox faces when
either one is enough. `audit_missing.py` reports both as missing. It also skips `.vvd`/`.vtx`/`.phy`, sounds,
particles and the extra VMT keys above; `tools/audit/bsp_extract.py` covers those.

## Plugin / profile additions proposed here (status Dec 13)

These were proposals when the audit ran; all four have since landed on `main`, so the matching MAJOR
findings above (templated items, `momentary_rot_button`) describe the plugins as they were then.

- **Template-aware items** (`rlze_items`): DONE. Items marked `templated 1` are picked up after their
  `point_template` spawns them (`OnEntitySpawned`), including `&0001`-style renamed copies.
- **`extra_button_classes`** profile key: DONE (`rlze_mapbridge`). `ze_winter_bash_v3_b3_tf2` and
  `ze_mirrors_edge_reborn_v4_3_tf2` list `momentary_rot_button`; turning them by hitting still needs an
  in-game check.
- **`hurt_scale`** profile key: DONE (`rlze_mapbridge`); multiplies `trigger_hurt` damage per map.
- **Glow budget**: DONE. `rlze_mapbridge` logs once per round when it skips an entity above the edict array
  cap (CODE_REVIEW.md R4), and skips glow orbs when fewer than `sm_rlze_glow_edict_reserve` edicts are free.
- **`ze_minecraft_adventure_v1_2c_tf2` `exec`**: the installed BSP still had both `exec` outputs (checked on
  the VPS Dec 13); `tools/entity_patches/ze_minecraft_adventure_v1_2c_tf2.json` removes them.

## What static analysis could not check

- Narrow gaps, vents, crawlspaces, low ceilings and player-clip gaps (needs collision-geometry analysis; not
  attempted). Whether TF2 scales the player's collision hull with `SetModelScale` (profiles use 0.75) needs an
  in-game test.
- Inputs that no entity accepts (needs per-class input tables).
- Anything that depends on runtime state: boss kill sequences, button chains, item effects, ladder feel, win
  timing. Each map's `_playtest.md` lists these.
- Model skins switched at runtime, and assets referenced only from VScript or plugin code.
