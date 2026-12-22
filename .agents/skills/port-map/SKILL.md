---
name: Port map
description: Use when porting a CS:S Zombie Escape map to TF2 for Redline ZE, adding a map profile, or re-porting an existing map. Covers the porter pipeline, profile review, profile/BSP validation, entity patches, FastDL and mapcycle.
license: GPL-3.0
---

# Port map

`tools/port_map.sh` does the mechanical part (download, port, profile, FastDL). This skill is the judgement
around it: what to review, what to validate, and what never to commit.

## Preconditions

- Run on the VPS (or a machine with the CS:S VPK, a TF2 server tree, and a FastDL dir).
- Paths come from the environment; defaults are the live VPS layout:
  `CSS_VPK`, `RAW_MAPS_DIR`, `TF2_DIR`, `FASTDL_MAPS_DIR`.
- Read `AGENTS.md` first. Hard rules apply: never `start.sh`, never kill tmux `tf2`, no `*.bsp`/`*.bz2`
  in git.

## Step 1 — port

```
bash tools/port_map.sh <css_map_name>          # auto-downloads <name>.bsp.bz2 from public FastDL
bash tools/port_map.sh /path/to/local.bsp      # or use a BSP you already have
```

Useful flags (anything else is forwarded to `css2tf2_porter.py`):

| Flag | Meaning |
|---|---|
| `--scale 0.72` | player model/hull scale; 0.72 is the project default, `0` disables |
| `--no-fall-dmg` | block fall damage map-wide via `filter_damage_type` |
| `--allow-servercmd VERB` | keep `point_servercommand` statements starting with `VERB` — **review the map's commands first**, the sanitiser blocks them by default |
| `--mapcycle` / `--force-mapcycle` | register in mapcycle/maplists; off by default, and Tier 2 (Materia) maps are skipped unless forced |

Expected output: `<map>_tf2.bsp` in `TF2_DIR/maps`, `<map>_tf2.cfg` written to the repo profile dir **and**
the live server config dir, and a FastDL `.bz2`.

If the sanitiser rewrote or dropped commands, read the porter report before continuing — that is a map that
tried to run server commands.

## Step 2 — review the generated profile

The header says `Classification: Tier 1` (buttons/triggers) or `Tier 2 (Map Items — needs rlze_items.smx)`.
Check by hand; the porter guesses:

- `stage_autowin`, `human_only_buttons` — only `-1`, `0`, `1`.
- `ignore_buttons`, `boss_counters`, `boss_breakables`, `homing_targets` — CSV, each ≤ 1023 chars.
- `items { "<name>" { ... } }` — every item needs `type`, `pickup_relay`, `templated`; `buttons` ≤ 255 chars
  and must also appear in `ignore_buttons`, otherwise hitting the item button presses the map switch.
  Add `"team" "zombie"` by hand to an item only Zombies may hold (a Zombie boss knife); the porter doesn't, so
  add it again after a re-port.
- `convars` — allowed, but **not** global-only mechanics. `sm_rlze_player_scale` in particular must stay in
  `cfg/sourcemod/redline_ze_core.cfg`; a profile override is rejected by the validator.

An item that is spawned by a `point_template` is supported now; do not "fix" it by hand.

## Step 3 — validate (both levels)

```
python3 tools/validate_profiles.py                                  # keys, types, ranges — no BSP needed
python3 tools/validate_profiles.py --maps-dir ~/tf2server/tf/maps   # every entity name must exist in the BSP
```

Both must report 0 errors. `--maps-dir` is the one that catches a profile written for the wrong map — run it
on the VPS, not just locally.

## Step 4 — missing content

```
python3 tools/audit_missing.py ~/tf2server/tf/maps/<map>_tf2.bsp --tf2 ~/tf2server --css-vpk <cstrike_pak_dir.vpk>
```

Needs the `vpk` module (`tools/requirements-port.txt`, the porter's `.venv` has it). Anything listed shows as
a purple/black checker or an ERROR model in game. Assets that exist in the CS:S VPK should have been packed —
that is a porter bug, not something to patch on the server.

## Step 5 — binary on/off state (the TF2 trap)

CS:S keeps `func_brush` on/off state across rounds; TF2 does not. Maps that store "which stage/difficulty is
next" in brush state therefore reset every round. When a map loops or skips a stage:

1. Check `tools/entity_patches/README.md` — the known cases are already documented.
2. Fix the entity lump with `tools/bsp_entity_patch.py <bsp> <patch.json> --check`, then `-o /tmp/...`,
   back up the original, move it in.
3. Add a reviewed JSON patch under `tools/entity_patches/` and a row in that README.
Never hand-edit a BSP, and never patch a map while it is running.

## Step 6 — FastDL (always after a BSP change)

```
bash tools/fastdl_sync.sh <map>_tf2      # one line: OK | REBUILT | STALE
bash tools/fastdl_sync.sh --check        # report only, exit 1 if stale
```

Every map must print `OK` or `REBUILT`. A stale `.bz2` means players download a BSP the server is not
running, which shows up as a checksum/disconnect loop.

## Step 7 — commit

Commit the **profile** (and the entity patch + README row if you made one). Never commit `*.bsp`, `*.bz2`
or `*.smx`. Register the map in the mapcycle only after a playtest, via `--mapcycle` or by editing
`mapcycle.txt` — the rotation is curated on purpose.

## Done when

- 0 errors from both `validate_profiles.py` modes.
- `audit_missing.py` clean, or every remaining item explained.
- `fastdl_sync.sh` reports `OK`/`REBUILT` for the map.
- The profile is committed, the BSP is not.
