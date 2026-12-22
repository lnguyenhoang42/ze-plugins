#!/usr/bin/env python3
"""validate_profiles.py - check Redline ZE map profiles (configs/redline_ze/maps/*.cfg).

CI mode (no BSPs):   validate_profiles.py
VPS mode (+ maps):   validate_profiles.py --maps-dir ~/tf2server/tf/maps
In VPS mode every entity name a profile mentions must exist in the map's BSP.
Exit code 1 if any ERROR was found. WARN lines never fail the build.
"""
from __future__ import annotations
import argparse, re, sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
PROFILE_DIR = REPO / "addons/sourcemod/configs/redline_ze/maps"
SCRIPTING = REPO / "addons/sourcemod/scripting"

CSV_KEYS = {"ignore_buttons", "boss_counters", "boss_breakables", "homing_targets"}
INT_KEYS = {"stage_autowin": {-1, 0, 1}, "human_only_buttons": {-1, 0, 1}}
BLOCK_KEYS = {"convars", "items"}
# Mechanics that must be identical on every map: a profile may not override them
GLOBAL_ONLY_CVARS = {
    "sm_rlze_player_scale": "set it in cfg/sourcemod/redline_ze_core.cfg",
}
CLASS_LIST_KEYS = {"extra_button_classes"}  # comma-separated entity classnames (not targetnames)
DEFAULT_BUTTON_CLASSES = {"func_button", "func_rot_button"}
FLOAT_KEYS = {"hurt_scale"}                 # must be a number above 0
ITEM_KEYS = {"display", "type", "buttons", "pickup_relay", "templated", "cooldown", "team"}
ITEM_REQUIRED = {"type", "pickup_relay", "templated"}
CSV_MAX = 1023                     # PROFILE_CSV_LEN 1024 in rlze_mapbridge.sp, minus the NUL
ITEM_BUTTONS_MAX = 255             # g_sItemButtons is BUF_TEXT (256) in rlze_items.sp
NAME_MAX = 63                      # BUF_MED (64)
MAX_ITEMS = 64                     # rlze_items.sp
ENGINE_CVARS = {"sv_gravity", "sv_airaccelerate", "sv_accelerate", "sv_friction",
                "sv_wateraccelerate", "sv_maxspeed", "phys_pushscale", "sv_turbophysics"}

TOKEN_RE = re.compile(r'\s*(?://[^\n]*\n?|"((?:[^"\\]|\\.)*)"|([{}])|([^\s{}"]+))')


def parse_kv(text: str):
    """Tiny Valve KeyValues parser -> (name, [(key, value_or_children, line)]). Keeps duplicates."""
    tokens, pos = [], 0
    while pos < len(text):
        m = TOKEN_RE.match(text, pos)
        if not m or m.end() == pos:
            if text[pos:].strip() == "":
                break
            raise ValueError(f"bad token at line {text.count(chr(10), 0, pos) + 1}")
        line = text.count("\n", 0, m.start()) + 1
        pos = m.end()
        if m.group(1) is not None:
            tokens.append(("str", m.group(1), line))
        elif m.group(2):
            tokens.append((m.group(2), m.group(2), line))
        elif m.group(3):
            tokens.append(("str", m.group(3), line))
    it = iter(tokens)

    def block():
        out = []
        for kind, val, line in it:
            if kind == "}":
                return out
            if kind != "str":
                raise ValueError(f"line {line}: expected a key, got '{val}'")
            nxt = next(it, None)
            if nxt is None:
                raise ValueError(f"line {line}: key '{val}' has no value")
            if nxt[0] == "{":
                out.append((val, block(), line))
            elif nxt[0] == "str":
                out.append((val, nxt[1], line))
            else:
                raise ValueError(f"line {nxt[2]}: unexpected '}}'")
        raise ValueError("missing closing '}'")

    kind, name, _ = next(it, (None, None, None))
    if kind != "str" or next(it, (None,))[0] != "{":
        raise ValueError("file must start with \"MapProfile\" {")
    return name, block()


CVAR_RE = re.compile(r'CreateConVar\(\s*"([^"]+)"\s*,\s*"[^"]*"\s*,\s*"(?:[^"\\]|\\.)*"\s*'
                     r'(?:,\s*[^,]*,\s*(true|false)\s*,\s*([-\d.]+)\s*(?:,\s*(true|false)\s*,\s*([-\d.]+))?)?')


def plugin_cvars() -> dict[str, tuple[float | None, float | None]]:
    """name -> (min, max) from every CreateConVar() in the plugins."""
    out = {}
    for sp in SCRIPTING.glob("rlze_*.sp"):
        for m in CVAR_RE.finditer(sp.read_text(encoding="utf-8", errors="replace")):
            lo = float(m.group(3)) if m.group(2) == "true" else None
            hi = float(m.group(5)) if m.group(4) == "true" else None
            out[m.group(1)] = (lo, hi)
    return out


def describe_range(lo: float | None, hi: float | None) -> str:
    if lo is not None and hi is not None:
        return f"{lo:g}..{hi:g}"
    if lo is not None:
        return f">= {lo:g}"
    if hi is not None:
        return f"<= {hi:g}"
    return "any value"


def cvar_range_problem(value: str, lo: float | None, hi: float | None) -> str | None:
    """Why a profile value doesn't fit a cvar's CreateConVar bounds, or None if it fits.
    Cvars without bounds (including text cvars) accept anything."""
    if lo is None and hi is None:
        return None
    try:
        num = float(value)
    except ValueError:
        return f"needs a number, got {value!r}"
    if (lo is not None and num < lo) or (hi is not None and num > hi):
        return f"= {value} is outside its range {describe_range(lo, hi)}; SourceMod silently clamps it"
    return None


def csv(v: str) -> list[str]:
    return [x.strip().lower() for x in v.split(",") if x.strip()]


def check(path: Path, known_cvars: dict, bsp_names: set[str] | None):
    errs, warns = [], []
    E = lambda line, msg: errs.append(f"{path.name}:{line}: ERROR {msg}")
    W = lambda line, msg: warns.append(f"{path.name}:{line}: WARN  {msg}")

    if path.stem != path.stem.lower():
        E(0, "file name must be lower case (the plugins lower-case the map name before loading)")
    text = path.read_text(encoding="utf-8", errors="replace")
    if not text.lstrip().startswith("// Auto-generated") and "// hand-written" not in text:
        W(1, "no '// Auto-generated' or '// hand-written' header")
    try:
        root, body = parse_kv(text)
    except ValueError as ex:
        E(0, f"parse error: {ex}")
        return errs, warns
    if root != "MapProfile":
        E(1, f"root section is '{root}', must be 'MapProfile'")

    seen, ignore, entity_refs = {}, set(), []
    for key, val, line in body:
        k = key.lower()
        if k in seen:
            E(line, f"duplicate key '{key}' (SourceMod only reads the first, line {seen[k]})")
        seen[k] = line
        if k in CSV_KEYS:
            if not isinstance(val, str):
                E(line, f"'{key}' must be a comma-separated string, not a block")
                continue
            if len(val) > CSV_MAX:
                E(line, f"'{key}' is {len(val)} chars; the plugin silently cuts it at {CSV_MAX}")
            names = csv(val)
            if k == "ignore_buttons":
                ignore |= set(names)
            entity_refs += [(n, line, key) for n in names]
        elif k in CLASS_LIST_KEYS:
            if not isinstance(val, str):
                E(line, f"'{key}' must be a comma-separated string, not a block")
                continue
            if len(val) > CSV_MAX:
                E(line, f"'{key}' is {len(val)} chars; the plugin silently cuts it at {CSV_MAX}")
            for cls in csv(val):
                if not re.fullmatch(r"[a-z_][a-z0-9_]*", cls):
                    E(line, f"'{key}': '{cls}' is not a valid entity classname")
                elif cls in DEFAULT_BUTTON_CLASSES:
                    W(line, f"'{key}': '{cls}' is always scanned, no need to list it")
        elif k in FLOAT_KEYS:
            if not isinstance(val, str) or not re.fullmatch(r"\d+(\.\d+)?|\.\d+", val) or float(val) <= 0:
                E(line, f"'{key}' must be a number above 0, got {val!r}")
        elif k in INT_KEYS:
            if not isinstance(val, str) or not re.fullmatch(r"-?\d+", val) or int(val) not in INT_KEYS[k]:
                E(line, f"'{key}' must be one of {sorted(INT_KEYS[k])}, got {val!r}")
        elif k == "convars":
            if not isinstance(val, list):
                E(line, "'convars' must be a block")
                continue
            for cname, cval, cline in val:
                if not isinstance(cval, str):
                    E(cline, f"convar '{cname}' must have a string value")
                elif cname in GLOBAL_ONLY_CVARS:
                    E(cline, f"convar '{cname}' is the same on every map and can't be set per map ({GLOBAL_ONLY_CVARS[cname]})")
                elif cname not in known_cvars and cname not in ENGINE_CVARS:
                    E(cline, f"unknown convar '{cname}' (typo? not created by any rlze_*.sp and not on the engine allowlist)")
                elif cname in known_cvars:
                    problem = cvar_range_problem(cval, *known_cvars[cname])
                    if problem:
                        E(cline, f"convar '{cname}' {problem}")
        elif k == "items":
            if not isinstance(val, list):
                E(line, "'items' must be a block")
                continue
            if len(val) > MAX_ITEMS:
                E(line, f"{len(val)} items; rlze_items.sp only loads the first {MAX_ITEMS}")
            item_names = set()
            for iname, ibody, iline in val:
                if iname.lower() in item_names:
                    E(iline, f"duplicate item '{iname}'")
                item_names.add(iname.lower())
                if len(iname) > NAME_MAX:
                    E(iline, f"item name longer than {NAME_MAX} chars")
                if not isinstance(ibody, list):
                    E(iline, f"item '{iname}' must be a block")
                    continue
                # SourceMod KeyValues reads the FIRST of two equal keys; keep that one and flag the rest
                fields = {}
                for fk, fv, fl in ibody:
                    if fk.lower() in fields:
                        E(fl, f"item '{iname}': duplicate key '{fk}' (the plugin only reads the first one)")
                    else:
                        fields[fk.lower()] = (fv, fl)
                for fk, _, fl in ibody:
                    if fk.lower() not in ITEM_KEYS:
                        E(fl, f"item '{iname}': unknown key '{fk}'")
                # Every item field is a plain "key" "value": a nested block would crash the checks below
                bad = [(fk, fl) for fk, (fv, fl) in fields.items() if not isinstance(fv, str)]
                for fk, fl in bad:
                    E(fl, f"item '{iname}': '{fk}' must be a value, not a block")
                if bad:
                    continue
                for req in sorted(ITEM_REQUIRED - fields.keys()):
                    E(iline, f"item '{iname}': missing required key '{req}'")
                itype = fields.get("type", ("ability", 0))[0]
                if itype not in ("ability", "gun"):
                    E(fields["type"][1], f"item '{iname}': type must be 'ability' or 'gun'")
                tpl = fields.get("templated", ("0", 0))[0]
                if tpl not in ("0", "1"):
                    E(fields["templated"][1], f"item '{iname}': templated must be 0 or 1")
                if fields.get("team", ("human", 0))[0].lower() not in ("human", "zombie"):
                    E(fields["team"][1], f"item '{iname}': team must be 'human' or 'zombie'")
                if "cooldown" in fields and not re.fullmatch(r"\d+(\.\d+)?", fields["cooldown"][0]):
                    E(fields["cooldown"][1], f"item '{iname}': cooldown must be a number")
                btns_raw, bline = fields.get("buttons", ("", iline))
                if len(btns_raw) > ITEM_BUTTONS_MAX:
                    E(bline, f"item '{iname}': buttons list longer than {ITEM_BUTTONS_MAX} chars")
                btns = csv(btns_raw)
                if itype == "ability" and not btns:
                    E(iline, f"item '{iname}': type 'ability' needs at least one button")
                for b in btns:
                    if b not in ignore:
                        E(bline, f"item '{iname}': button '{b}' is not in ignore_buttons "
                                 "(it would glow green and could be pressed without holding the item)")
                if tpl == "0":
                    entity_refs.append((iname.lower(), iline, "item carrier"))
                    entity_refs += [(b, bline, "item button") for b in btns]
                    if fields.get("pickup_relay", ("", 0))[0]:
                        entity_refs.append((fields["pickup_relay"][0].lower(), fields["pickup_relay"][1], "pickup_relay"))
        else:
            E(line, f"unknown key '{key}' (typo? the plugins ignore it)")

    if bsp_names is not None:
        for name, line, what in entity_refs:
            if name not in bsp_names and "admin" not in name:
                E(line, f"{what} '{name}' does not exist in the map")
    return errs, warns


def bsp_entity_names(bsp: Path) -> set[str]:
    sys.path.insert(0, str(REPO / "tools"))
    import css2tf2_porter as P  # only needed in VPS mode
    b = P.BSPFile(bsp)
    ents = P.parse_entities(b.read_lump_uncompressed(P.LUMP_ENTITIES))
    return {P.get_kv(e, "targetname").lower() for e in ents if P.get_kv(e, "targetname")}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("profiles", nargs="*", type=Path, help="default: every profile in the repo")
    ap.add_argument("--maps-dir", type=Path, help="folder with the ported .bsp files: also check entity names")
    a = ap.parse_args()
    files = a.profiles or sorted(PROFILE_DIR.glob("*.cfg"))
    known = plugin_cvars()
    n_err = 0
    for f in files:
        names = None
        if a.maps_dir:
            bsp = a.maps_dir / f"{f.stem}.bsp"
            if bsp.exists():
                names = bsp_entity_names(bsp)
            else:
                print(f"{f.name}: WARN  no {bsp.name} in {a.maps_dir}, entity names not checked")
        errs, warns = check(f, known, names)
        for line in errs + warns:
            print(line)
        n_err += len(errs)
    print(f"{len(files)} profile(s) checked, {n_err} error(s).")
    return 1 if n_err else 0


if __name__ == "__main__":
    sys.exit(main())
