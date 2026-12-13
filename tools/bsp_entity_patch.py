#!/usr/bin/env python3
"""
bsp_entity_patch.py - apply a reviewed entity-lump patch to an installed TF2 .bsp

Some maps need small entity fixes after porting (a CS:S trick that TF2 doesn't support, an output that
loops the round, ...). This tool rewrites only the entity lump, from a JSON patch kept in the repo
(tools/entity_patches/<map>.json), so the fix is reviewable and can be re-applied after a re-port.

Clients don't need a new download: the engine's map CRC skips the entity lump, and every other lump
is copied byte for byte.

Patch format:
{
  "map": "ze_example_tf2",
  "edits": [
    {
      "why": "free text, shown when applying",
      "match": {"classname": "trigger_once", "targetname": "foo"},   // every key must match (case-insensitive)
      "expect": 1,                                                    // number of entities that must match (default 1)
      "remove_outputs": ["final_nuke,Enable"],                        // drop outputs whose value contains any of these
      "replace_in_outputs": [["old text", "new text"]],               // text swap inside output values
      "set": {"StartDisabled": "1"}                                   // set (or add) keyvalues
    },
    {
      "why": "a new entity (no 'match'); its targetname must not exist yet",
      "add": {"classname": "trigger_push", "targetname": "rlze_new", "model": "*59", "origin": "0 0 0"}
    }
  ]
}
Output values are compared with the ESC separator shown as a comma, so "target,Input" works for both
comma- and ESC-separated lumps.

Usage:
  python3 -I tools/bsp_entity_patch.py <in.bsp> <patch.json> -o <out.bsp>
  python3 -I tools/bsp_entity_patch.py <in.bsp> <patch.json> --check     # dry run, report only
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import sys
from pathlib import Path

_porter_spec = importlib.util.spec_from_file_location(
    "css2tf2_porter", Path(__file__).with_name("css2tf2_porter.py"))
porter = importlib.util.module_from_spec(_porter_spec)
sys.modules["css2tf2_porter"] = porter
_porter_spec.loader.exec_module(porter)

ESC = "\x1b"
OUTPUT_PREFIX = "on"
EXTRA_OUTPUT_KEYS = {"outvalue", "outangle", "outremainingtime", "outentity"}


class PatchError(Exception):
    pass


def is_output_key(key: str) -> bool:
    k = key.lower()
    return k.startswith(OUTPUT_PREFIX) or k in EXTRA_OUTPUT_KEYS


def norm_output(value: str) -> str:
    return value.replace(ESC, ",")


def entity_matches(ent: porter.KVList, match: dict[str, str]) -> bool:
    for key, want in match.items():
        if porter.get_kv(ent, key).lower() != str(want).lower():
            return False
    return True


def add_entity(entities: list[porter.KVList], edit: dict) -> list[str]:
    new = {str(k): str(v) for k, v in (edit.get("add") or {}).items()}
    if edit.get("match") or not new.get("classname") or not new.get("targetname"):
        raise PatchError("an 'add' edit needs a classname and a targetname, and no 'match'")
    name = new["targetname"].lower()
    if any(porter.get_kv(ent, "targetname").lower() == name for ent in entities):
        raise PatchError(f"an entity named {new['targetname']!r} already exists (already patched?)")
    entities.append([(k, v) for k, v in new.items()])
    return [f"  + added {new['classname']} {new['targetname']!r}"]


def apply_edit(entities: list[porter.KVList], edit: dict) -> list[str]:
    if "add" in edit:
        return add_entity(entities, edit)
    match = edit.get("match") or {}
    if not match:
        raise PatchError("edit has no 'match'")
    expect = int(edit.get("expect", 1))
    hits = [ent for ent in entities if entity_matches(ent, match)]
    if len(hits) != expect:
        raise PatchError(f"match {match} found {len(hits)} entities, expected {expect}")

    log: list[str] = []
    removals = [str(s) for s in edit.get("remove_outputs", [])]
    replacements = [(str(a), str(b)) for a, b in edit.get("replace_in_outputs", [])]
    sets = {str(k): str(v) for k, v in (edit.get("set") or {}).items()}

    removed_by_pattern = {pat: 0 for pat in removals}
    replaced_by_pattern = {old: 0 for old, _ in replacements}
    for ent in hits:
        kept: porter.KVList = []
        for key, value in ent:
            if is_output_key(key):
                shown = norm_output(value)
                hit = next((pat for pat in removals if pat in shown), None)
                if hit is not None:
                    removed_by_pattern[hit] += 1
                    log.append(f"  - removed {key} \"{shown}\"")
                    continue
                for old, new in replacements:
                    if old in value:
                        value = value.replace(old, new)
                        replaced_by_pattern[old] += 1
                        log.append(f"  ~ {key}: \"{old}\" -> \"{new}\"")
            kept.append((key, value))
        ent[:] = kept
        for key, value in sets.items():
            before = porter.get_kv(ent, key, "(unset)")
            porter.set_kv(ent, key, value)
            log.append(f"  = {key}: {before!r} -> {value!r}")

    for pat, count in removed_by_pattern.items():
        if count == 0:
            raise PatchError(f"match {match}: no output contains {pat!r} (already patched, or the map changed?)")
    for old, count in replaced_by_pattern.items():
        if count == 0:
            raise PatchError(f"match {match}: no output contains {old!r} (already patched, or the map changed?)")
    return log


def apply_patch(entities: list[porter.KVList], patch: dict) -> list[str]:
    edits = patch.get("edits")
    if not isinstance(edits, list) or not edits:
        raise PatchError("patch has no 'edits' list")
    log: list[str] = []
    for i, edit in enumerate(edits, 1):
        log.append(f"[{i}] {edit.get('why', '(no reason given)')}")
        log.extend(apply_edit(entities, edit))
    return log


def main() -> int:
    ap = argparse.ArgumentParser(description="Apply a JSON entity-lump patch to a TF2 .bsp")
    ap.add_argument("input_bsp", type=Path)
    ap.add_argument("patch", type=Path)
    ap.add_argument("-o", "--output-bsp", type=Path, help="Where to write the patched map")
    ap.add_argument("--check", action="store_true", help="Dry run: apply in memory and report")
    args = ap.parse_args()

    if not args.check and not args.output_bsp:
        ap.error("give -o OUT.bsp or --check")
    if args.output_bsp and args.output_bsp.resolve() == args.input_bsp.resolve():
        ap.error("refusing to overwrite the input map in place; write a new file and swap it after checking")

    patch = json.loads(args.patch.read_text(encoding="utf-8"))
    want_map = patch.get("map", "")
    if want_map and args.input_bsp.stem.lower() != want_map.lower():
        print(f"[!] patch is for {want_map}, input is {args.input_bsp.stem}", file=sys.stderr)
        return 2

    bsp = porter.BSPFile(args.input_bsp)
    entities = porter.parse_entities(bsp.read_lump_uncompressed(porter.LUMP_ENTITIES))
    try:
        log = apply_patch(entities, patch)
    except PatchError as exc:
        print(f"[!] {exc}", file=sys.stderr)
        return 1
    print("\n".join(log))

    if args.check:
        print("[i] dry run OK, nothing written")
        return 0
    bsp.lumps[porter.LUMP_ENTITIES].data = porter.serialize_entities(entities)
    bsp.save(args.output_bsp)
    print(f"[+] wrote {args.output_bsp}")
    print(f"[!] after moving it into the maps folder, rebuild the FastDL archive: "
          f"bash tools/fastdl_sync.sh {args.output_bsp.stem}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
