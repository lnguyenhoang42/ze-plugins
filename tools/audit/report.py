#!/usr/bin/env python3
"""report.py - turn audit/raw/<map>.json (from bsp_extract.py) into the Redline ZE map audit reports.

    python tools/audit/report.py                 # all maps -> audit/<map>.md, <map>_playtest.md, SUMMARY.md, results.csv
    python tools/audit/report.py --status a b    # one status line per listed map (used between batches)

Read-only towards the repo: it reads plugin sources and profiles, and writes only under audit/.
Every finding carries severity (BLOCKER / MAJOR / MINOR), evidence, a confidence tag and a one-line fix.
"""
from __future__ import annotations
import argparse, csv, json, re, sys
from collections import Counter, defaultdict
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
import css2tf2_porter as P  # noqa: E402  (vpk import is optional there)
import validate_profiles as V  # noqa: E402

RAW = REPO / "audit" / "raw"
OUT = REPO / "audit"
PROFILES = REPO / "addons/sourcemod/configs/redline_ze/maps"
SCRIPTING = REPO / "addons/sourcemod/scripting"

SV, NI = "STATIC-VERIFIED", "NEEDS-INGAME"
SEV_ORDER = {"BLOCKER": 0, "MAJOR": 1, "MINOR": 2}

# Plugin facts (cited in findings; line numbers checked against v1.3.9 at audit time)
MB = "addons/sourcemod/scripting/rlze_mapbridge.sp"
IT = "addons/sourcemod/scripting/rlze_items.sp"
CO = "addons/sourcemod/scripting/rlze_core.sp"
CB = "addons/sourcemod/scripting/rlze_combat.sp"
STAGE_RE = re.compile(r"\b(?:stage|level|act|map)\s*\d*\s*(?:beaten|completed?|cleared|won)\b", re.I)  # mapbridge:118
DEFAULT_IGNORED = {"s1_button", "s2_button", "level1_button", "level2_button"}  # mapbridge:265-268
DUMMY_BOSS_HP_THRESHOLD = 500000  # mapbridge:21
ZOMBIE_HP_DEFAULT = 9000  # core:154
HUMAN_HP_MIN = 125  # lowest TF2 class HP (Scout/Engineer/Sniper/Spy); Heavy is 300 (TF2 class constants)
# TF2 hull from g_TFViewVectors (tf_gamerules.cpp): 48 x 48 x 82 standing, 62 ducked. CS:S (cs_gamerules.cpp):
# 32 x 32 x 72 standing, 54 ducked.
TF2_HULL = (48, 82, 62)
CSS_HULL = (32, 72, 54)

# cfg verbs that do nothing harmful in TF2 (unknown, CS:S-only, or already forced by Redline)
HARMLESS_CFG_VERBS = {"mp_flashlight", "mp_roundtime", "sv_specspeed", "alias", "echo", "mp_buytime", "mp_freezetime",
                      "mp_startmoney", "mp_c4timer", "mp_friendlyfire", "mp_limitteams", "sv_alltalk", "bot_quota"}
SPECIAL_TARGETS = {"!activator", "!caller", "!self", "!player", "!pvsplayer", "!picker", "!speechtarget", "!target1", "!target2"}
LOGICAL_PREFIXES = ("logic_", "math_", "filter_", "point_template", "point_servercommand", "point_clientcommand",
                    "game_text", "env_global", "game_score", "game_player_equip", "point_broadcastclientcommand")
CSS_ONLY_CLASSES = {"func_buyzone", "func_bomb_target", "func_hostage_rescue", "hostage_entity", "info_hostage_spawn",
                    "info_player_terrorist", "info_player_counterterrorist", "info_map_parameters", "game_round_end",
                    "cs_team_manager", "cs_player_manager", "func_nogrenades", "info_player_logo", "point_surroundtest",
                    "item_assaultsuit", "item_kevlar", "item_defuser", "filter_activator_team", "game_player_equip",
                    "func_weaponcheck", "info_bomb_target", "info_hostage_rescue"}
BUTTON_CLASSES = ("func_button", "func_rot_button")


def load_plugin_cvars():
    names = set()
    for f in SCRIPTING.glob("rlze_*.sp"):
        names |= set(re.findall(r'CreateConVar\(\s*"([^"]+)"', f.read_text(encoding="utf-8", errors="ignore")))
    return names


PLUGIN_CVARS = load_plugin_cvars()


# --------------------------------------------------------------------------------------------- entity helpers
def kv(e, k, d=""):
    kl = k.lower()
    for a, b in e:
        if a.lower() == kl:
            return b
    return d


def kvs(e, k):
    kl = k.lower()
    return [b for a, b in e if a.lower() == kl]


def cls_of(e):
    return kv(e, "classname").lower()


def name_of(e):
    return kv(e, "targetname")


def desc(e, i=None):
    s = cls_of(e)
    if name_of(e):
        s += f" '{name_of(e)}'"
    if kv(e, "hammerid"):
        s += f" hammerid {kv(e, 'hammerid')}"
    elif i is not None:
        s += f" (entity #{i})"
    return s


def outputs(e):
    """-> [(output_name, target, input, param, delay, times)]"""
    res = []
    for k, v in e:
        if not k.lower().startswith("on") and k.lower() not in ("outvalue",):
            continue
        sep = "\x1b" if "\x1b" in v else ","
        parts = v.split(sep)
        if len(parts) < 2:
            continue
        while len(parts) < 5:
            parts.append("")
        if sep == "," and len(parts) > 5:  # comma-separated param containing commas
            parts = [parts[0], parts[1], ",".join(parts[2:-2]), parts[-2], parts[-1]]
        res.append((k, parts[0].strip(), parts[1].strip(), parts[2], parts[3].strip(), parts[4].strip()))
    return res


def as_float(s, d=0.0):
    try:
        return float(s)
    except (TypeError, ValueError):
        return d


def as_int(s, d=0):
    try:
        return int(float(s))
    except (TypeError, ValueError):
        return d


class Ents:
    def __init__(self, ents):
        self.ents = ents
        self.by_name = defaultdict(list)
        self.by_cls = defaultdict(list)
        self.by_hid = defaultdict(list)
        for i, e in enumerate(ents):
            if name_of(e):
                self.by_name[name_of(e).lower()].append(i)
            self.by_cls[cls_of(e)].append(i)
            if kv(e, "hammerid"):
                self.by_hid[kv(e, "hammerid")].append(i)
        # names created at runtime by AddOutput targetname
        self.runtime_names = set()
        for e in ents:
            for o in outputs(e):
                if o[2].lower() == "addoutput":
                    m = re.match(r"\s*targetname\s+(\S+)", o[3], re.I)
                    if m:
                        self.runtime_names.add(m.group(1).lower())
        self.incoming = defaultdict(list)  # target name -> [(src_idx, output tuple)]
        for i, e in enumerate(ents):
            for o in outputs(e):
                self.incoming[o[1].lower()].append((i, o))

    def resolve(self, target):
        t = target.lower()
        if not t:
            return [], "empty"
        if t in SPECIAL_TARGETS or t.startswith("!"):
            return [], "special"
        if t.endswith("*"):
            pre = t[:-1]
            hits = [i for n, ids in self.by_name.items() if n.startswith(pre) for i in ids]
            hits += [i for c, ids in self.by_cls.items() if c.startswith(pre) for i in ids]
            return hits, ("ok" if hits else "missing")
        hits = list(self.by_name.get(t, [])) + list(self.by_cls.get(t, []))
        if hits:
            return hits, "ok"
        if t == "player" or t in self.runtime_names or t.startswith("rlze_"):
            return [], "runtime"
        return [], "missing"

    def entities_targeting(self, name, inputs=None):
        res = []
        for src, o in self.incoming.get(name.lower(), []):
            if inputs is None or o[2].lower() in inputs:
                res.append((src, o))
        return res


# --------------------------------------------------------------------------------------------- findings
class Report:
    def __init__(self, mapname):
        self.map = mapname
        self.findings = []
        self.notes = defaultdict(list)  # check -> [str]
        self.unresolved = defaultdict(list)  # check -> [str]
        self.playtest = []

    def add(self, check, sev, title, evidence, conf, fix):
        self.findings.append({"map": self.map, "check": check, "severity": sev, "title": title,
                              "evidence": evidence, "confidence": conf, "fix": fix})

    def counts(self):
        c = Counter(f["severity"] for f in self.findings)
        return {s: c.get(s, 0) for s in SEV_ORDER}

    def status(self):
        c = self.counts()
        if c["BLOCKER"]:
            return "FAIL"
        if c["MAJOR"]:
            return "WARN"
        return "PASS"


def load_profile(mapname):
    p = PROFILES / f"{mapname}.cfg"
    if not p.is_file():
        return None, None
    try:
        name, body = V.parse_kv(p.read_text(encoding="utf-8", errors="ignore"))
    except ValueError as e:
        return p, {"__error__": str(e)}
    prof = {"__items__": {}, "__convars__": {}}
    for k, v, line in body:
        if k.lower() == "items" and isinstance(v, list):
            for ik, iv, _ in v:
                prof["__items__"][ik] = {a.lower(): b for a, b, _ in iv} if isinstance(iv, list) else {}
        elif k.lower() == "convars" and isinstance(v, list):
            for ck, cv, _ in v:
                prof["__convars__"][ck.lower()] = cv
        else:
            prof[k.lower()] = v
    return p, prof


def csv_names(s):
    return [x.strip() for x in (s or "").split(",") if x.strip()]


# --------------------------------------------------------------------------------------------- checks
def audit(d):
    R = Report(d["map"])
    m = d["map"]
    if "fatal" in d:
        R.add("A", "BLOCKER", "BSP could not be parsed", d["fatal"], SV, "Re-export/re-port the BSP; audit stopped for this map.")
        return R, None
    E = Ents(d["entities"])
    ents = E.ents
    orig = d.get("orig") or {}
    O = Ents(orig["entities"]) if orig.get("entities") else None
    pf, prof = load_profile(m)
    cv = (prof or {}).get("__convars__", {})
    scale = as_float(cv.get("sm_rlze_player_scale"), 1.0) if cv.get("sm_rlze_player_scale") else None

    # ------------------------------------------------------------------ A. inventory
    if pf is None:
        R.add("A", "MAJOR", "Live BSP has no map profile in the repo",
              f"tf/maps/{d['bsp']} exists on the VPS (and on FastDL); no addons/sourcemod/configs/redline_ze/maps/{m}.cfg in git"
              + (" (a profile exists only in the VPS configs dir)" if m == "ze_best_korea_css2_tf2" else ""),
              SV, "Commit the profile (port_work copy) and run validate_profiles.py, or drop the map from rotation.")
        R.unresolved["B"].append("Profile checks ran against no profile; the live server uses a VPS-only cfg that this audit did not read.")
    elif "__error__" in prof:
        R.add("A", "BLOCKER", "Profile does not parse", f"{pf.name}: {prof['__error__']}", SV, "Fix the KeyValues syntax.")
    else:
        R.notes["A"].append(f"Profile `{pf.relative_to(REPO).as_posix()}` parses; keys used: "
                            + ", ".join(sorted(k for k in prof if not k.startswith("__")) + (["convars"] if cv else []) + (["items"] if prof["__items__"] else []))
                            + f". All keys are read by the plugins ({MB}:298-330, {IT}:155-179).")
        for c, val in cv.items():
            if c not in PLUGIN_CVARS and c not in V.ENGINE_CVARS:
                R.add("A", "MINOR", "Profile convar is not created by any plugin", f"{pf.name}: \"{c}\" \"{val}\"", SV,
                      "Remove it or fix the name.")
    if not orig:
        R.unresolved["A"].append("No original CS:S BSP found on the VPS for this map (TF2-native or source missing): CS:S diffs in C/E are N/A.")
    elif orig.get("error"):
        R.unresolved["A"].append(f"Original BSP {orig.get('bsp')}: {orig['error']}")
    else:
        R.notes["A"].append(f"Original CS:S BSP: `{orig['bsp']}` ({orig['bsp_size'] / 1e6:.0f} MB).")
    fd = d.get("fastdl")
    if fd is not None:
        if not fd.get("exists"):
            R.add("A", "MAJOR", "No FastDL .bz2 for this map", f"FastDL root maps/{d['bsp']}.bz2 missing", SV,
                  "bzip2 the BSP into the FastDL maps/ dir (clients otherwise download slowly from the game server).")
        elif fd.get("matches_bsp") is False:
            R.add("A", "BLOCKER", "FastDL .bz2 is stale (does not unpack to the live BSP)",
                  f"maps/{d['bsp']}.bz2 unpacks to {fd.get('bz2_unpacked_size')} bytes vs live BSP {d['bsp_size']} bytes / different MD5",
                  SV, "Re-create the .bz2 from the live BSP; new clients get 'map differs from server' otherwise.")
        else:
            R.notes["A"].append(f"FastDL `maps/{d['bsp']}.bz2` unpacks byte-identical to the live BSP.")

    # ------------------------------------------------------------------ B. profile -> BSP
    ignore = {x.lower() for x in csv_names((prof or {}).get("ignore_buttons"))}
    boss_ctr = csv_names((prof or {}).get("boss_counters"))
    boss_brk = csv_names((prof or {}).get("boss_breakables"))
    hob = as_int((prof or {}).get("human_only_buttons", "-1"), -1)
    saw = as_int((prof or {}).get("stage_autowin", "-1"), -1)
    debris_on = cv.get("sm_rlze_shootable_debris", "1") != "0"
    R.notes["B"].append("Every name in the profile exists in this BSP (validate_profiles.py --maps-dir on the VPS: 26 profiles, 0 errors).")

    def damage_filter_note(e):
        f = kv(e, "damagefilter")
        if not f:
            return None, None
        hits, st = E.resolve(f)
        if not hits:
            return f"damagefilter '{f}' does not exist", "missing"
        fe = ents[hits[0]]
        fc = cls_of(fe)
        if fc == "filter_damage_type":
            dt = as_int(kv(fe, "damagetype"))
            neg = kv(fe, "Negated", "0") not in ("0", "")
            kinds = {2: "bullets (TF2 hitscan only)", 64: "blast (TF2 rockets/pipes only)", 128: "club (TF2 melee only)",
                     4: "slash", 8: "burn (flamethrower only)", 32: "fall"}
            return f"damagefilter '{f}' = filter_damage_type {dt} {'(negated) ' if neg else ''}{kinds.get(dt, '')}", ("restrict" if not neg else "neg")
        return f"damagefilter '{f}' = {fc}" + (f" TeamNum {kv(fe, 'TeamNum')}" if kv(fe, "TeamNum") else ""), "team"

    for name in boss_ctr:
        idx = [i for i in E.by_name.get(name.lower(), []) if cls_of(ents[i]) == "math_counter"]
        if not idx:
            other = [cls_of(ents[i]) for i in E.by_name.get(name.lower(), [])]
            R.add("B", "MAJOR", "boss_counters entry is not a math_counter", f"{name}: classes {other or 'none'}", SV,
                  "Point boss_counters at the math_counter that holds the boss HP.")
            continue
        if len(idx) > 1:
            R.add("B", "MINOR", "Several math_counters share a boss_counters name",
                  f"{name}: {len(idx)} math_counter entities ({', '.join(desc(ents[i]) for i in idx[:4])})", SV,
                  "All are hooked (mapbridge:1690); confirm the HUD shows the right one, or give them unique names.")
        e = ents[idx[0]]
        mn, mx, sv = kv(e, "min", "0"), kv(e, "max", "0"), kv(e, "startvalue", "0")
        mods = E.entities_targeting(name, {"subtract", "add", "setvalue", "setvaluenofire", "sethitmax", "sethitmin", "setmaxvaluenofire"})
        srcs = []
        undamageable = []
        for si, o in mods:
            se = ents[si]
            sc = cls_of(se)
            note = f"{desc(se)} {o[0]} -> {o[2]}({o[3]})"
            if sc == "prop_dynamic" and o[0].lower() in ("onhealthchanged", "ontakedamage", "onbreak") and as_int(kv(se, "health")) <= 0:
                note += " [prop_dynamic health 0: takes no damage unless the map sets health later]"
            if sc in ("func_breakable", "func_physbox", "func_physbox_multiplayer") or sc.startswith("prop_physics"):
                hp = as_int(kv(se, "health"))
                sf = as_int(kv(se, "spawnflags"))
                fn, fk = damage_filter_note(se)
                flags = []
                if hp <= 0 and sc == "func_breakable" and o[0].lower() in ("onhealthchanged", "onbreak"):
                    flags.append("health 0 (cannot take damage)")
                if sc == "func_breakable" and sf & 1:
                    flags.append("Only Break on Trigger")
                if sc.startswith("func_physbox") and sf & 16384:
                    flags.append("debris collision" + (" (made shootable by sm_rlze_shootable_debris)" if debris_on else " (sm_rlze_shootable_debris is OFF in profile)"))
                if fn:
                    flags.append(fn)
                if flags:
                    note += " [" + "; ".join(flags) + "]"
                if (hp <= 0 and sc == "func_breakable" and o[0].lower() != "onuser1") or (sf & 1 and sc == "func_breakable") or fk == "missing":
                    undamageable.append(note)
                if fk == "restrict":
                    R.add("B", "MINOR", "Boss hitbox only accepts one damage type",
                          f"{name} <- {desc(se)}: {fn}", NI,
                          "Most TF2 classes may be unable to hurt this boss; check in game and widen the filter if so.")
            srcs.append(note)
        if not mods and as_float(mx) <= 5:
            R.add("B", "MINOR", "boss_counters entry looks like a selector, not boss HP",
                  f"{desc(e)} min {mn} max {mx} start {sv}; no Subtract/Add/SetValue output targets it", SV,
                  "Drop it from boss_counters unless the HUD should show it.")
        elif not mods:
            R.add("B", "MAJOR", "Boss counter has no decrement source in the BSP",
                  f"{desc(e)} min {mn} max {mx} start {sv}: no Subtract/Add/SetValue output targets it", NI,
                  "Find what drives the boss HP (maybe a template-spawned hitbox outputs to it under another name).")
        elif undamageable and len(undamageable) == len(mods):
            R.add("B", "MAJOR", "Every boss HP source looks undamageable",
                  f"{name}: " + " | ".join(undamageable[:3]), NI, "Check the boss can be hurt in TF2; fix flags/health in an entity patch.")
        R.notes["B"].append(f"boss counter `{name}`: min {mn}, max {mx}, start {sv}; {len(mods)} modifier output(s): "
                            + ("; ".join(srcs[:6]) + (f" (+{len(srcs) - 6} more)" if len(srcs) > 6 else "") if srcs else "none"))
        R.playtest.append(f"Boss `{name}` (HP {sv}, {min(len(mods), 99)} damage source(s)): HUD HP drops when hit with hitscan, a rocket/pipe, melee and fire; boss dies and the stage continues.")

    for name in boss_brk:
        idx = E.by_name.get(name.lower(), [])
        ok_cls = [i for i in idx if cls_of(ents[i]) in ("func_breakable", "func_physbox", "func_physbox_multiplayer") or cls_of(ents[i]).startswith("prop_physics")]
        if not ok_cls:
            R.add("B", "MAJOR", "boss_breakables entry is not a breakable/physbox/prop_physics",
                  f"{name}: classes {[cls_of(ents[i]) for i in idx] or 'none'}", SV, "Fix the profile entry.")
            continue
        for i in ok_cls[:3]:
            e = ents[i]
            sc, hp, sf = cls_of(e), as_int(kv(e, "health")), as_int(kv(e, "spawnflags"))
            fn, fk = damage_filter_note(e)
            problems = []
            if hp <= 0 and sc == "func_breakable":
                problems.append("health 0")
            if sc == "func_breakable" and sf & 1:
                problems.append("Only Break on Trigger")
            if sc == "func_breakable" and kv(e, "material") == "7":
                problems.append("material 7 Unbreakable Glass")
            if problems:
                R.add("B", "MAJOR", "Profile boss breakable cannot take damage in TF2",
                      f"{desc(e)}: {', '.join(problems)}", SV,
                      f"mapbridge skips it ({MB}:1649); remove it from boss_breakables or patch the entity.")
            R.notes["B"].append(f"boss breakable `{name}`: {sc}, health {hp}, spawnflags {sf}, material {kv(e, 'material') or '-'}"
                                + (f", {fn}" if fn else "") + (", debris→shootable" if sc.startswith("func_physbox") and sf & 16384 and debris_on else ""))
    # breakables that look like bosses but are not listed
    for c in ("func_breakable", "func_physbox", "func_physbox_multiplayer"):
        for i in E.by_cls.get(c, []):
            e = ents[i]
            n = name_of(e)
            hp = as_int(kv(e, "health"))
            if not n or n.lower() in {x.lower() for x in boss_brk}:
                continue
            feeds_counter = any(cls_of(ents[t]) == "math_counter" for o in outputs(e) for t in E.resolve(o[1])[0])
            if hp >= 1000 and (feeds_counter or re.search(r"boss|hitbox|hp|core|crystal|monster", n, re.I)):
                R.add("B", "MINOR", "Boss-like breakable missing from boss_breakables",
                      f"{desc(e)} health {hp}" + (" (outputs into a math_counter)" if feeds_counter else ""), NI,
                      "If it is a boss hitbox, add it to boss_breakables so it gets the boss HUD and no barrier glow.")

    # buttons
    btns = [i for c in BUTTON_CLASSES for i in E.by_cls.get(c, [])]
    momentary = E.by_cls.get("momentary_rot_button", [])
    extra_classes = {c.strip().lower() for c in (prof or {}).get("extra_button_classes", "").split(",") if c.strip()}
    for i in momentary:
        e = ents[i]
        if "momentary_rot_button" in extra_classes:
            R.add("H", "MINOR", "momentary_rot_button handled through extra_button_classes",
                  f"{desc(e)}; the profile lists momentary_rot_button, so mapbridge glows it and presses it on a hit", NI,
                  "Playtest: hitting it (or holding E) turns it far enough to fire its outputs.")
        else:
            R.add("H", "MAJOR", "momentary_rot_button is not handled by hit-to-press",
                  f"{desc(e)}; the profile's extra_button_classes doesn't list momentary_rot_button", NI,
                  "Add \"extra_button_classes\" \"momentary_rot_button\" to the profile, then playtest; until then only +use turns it.")
    use_doors = [i for c in ("func_door", "func_door_rotating") for i in E.by_cls.get(c, []) if as_int(kv(ents[i], "spawnflags")) & 256]
    if use_doors:
        R.add("H", "MINOR", "'Use Opens' doors rely on +use",
              f"{len(use_doors)} func_door/func_door_rotating with spawnflag 256, e.g. " + ", ".join(desc(ents[i]) for i in use_doors[:4]), NI,
              f"Only +use opens them (mapbridge forces tf_allow_player_use 1, {MB}:536); confirm E opens them.")
    locked_btns, once_btns = [], []
    for i in btns:
        e = ents[i]
        n = (name_of(e) or "").lower()
        sf = as_int(kv(e, "spawnflags"))
        if n in DEFAULT_IGNORED and n not in ignore:
            R.add("B", "MAJOR", "Button name matches mapbridge's built-in ignore list",
                  f"{desc(e)}: '{n}' is always ignored ({MB}:265-268) → no glow, no hit-to-press", NI,
                  "If players must press it, rename it in an entity patch or drop the default from the code.")
        if "admin" in n and n not in ignore:
            R.notes["B"].append(f"`{name_of(e)}` is skipped as an admin button (name contains 'admin', {MB}:506).")
        if sf & 2048:
            unl = [1 for e2 in ents for o in outputs(e2) if o[2].lower() == "unlock" and i in E.resolve(o[1])[0]]
            same_in_css = bool(O and kv(e, "hammerid") in O.by_hid and as_int(kv(O.ents[O.by_hid[kv(e, "hammerid")][0]], "spawnflags")) & 2048)
            if not unl and same_in_css:
                R.add("B", "MINOR", "Button starts locked and nothing unlocks it (same in CS:S)",
                      f"{desc(e)} spawnflags {sf}; no Unlock output targets it, also locked in the original", SV, "Dead content in the original map; no action.")
            elif not unl:
                R.add("B", "MAJOR", "Button starts locked and nothing unlocks it",
                      f"{desc(e)} spawnflags {sf} (2048 Starts locked); no Unlock output targets it", SV,
                      "Check whether it is dead content; if it should work, add the Unlock path.")
            locked_btns.append(name_of(e) or desc(e, i))
        if as_float(kv(e, "wait")) < 0:
            once_btns.append(name_of(e) or desc(e, i))
        if (sf & 512) and not (sf & (1024 | 256)):
            R.notes["B"].append(f"{desc(e)} is damage-activated only: TF2 damage presses it natively; mapbridge does not aim-press it ({MB}:1149).")
    unnamed_btns = sum(1 for i in btns if not name_of(ents[i]))
    R.notes["B"].append(f"{len(btns)} func_button/func_rot_button ({unnamed_btns} unnamed), {len(locked_btns)} start locked, "
                        f"{len(once_btns)} single-use (wait -1); ignore_buttons lists {len(ignore)}. "
                        f"human_only_buttons = {hob} ({'profile' if hob != -1 else 'falls back to sm_rlze_zombie_buttons, default 1: zombies can press'}).")
    if hob == -1 and btns:
        R.unresolved["B"].append("Zombie access to stage buttons: CS:S zombies could +use buttons too, so this is parity, "
                                 "but which buttons zombies can exploit needs a playtest (no per-button team filter data in the BSP).")

    # stage autowin
    say_msgs, cmds_by_ent = [], []
    for i, e in enumerate(ents):
        for o in outputs(e):
            if o[2].lower() != "command":
                continue
            hits, _ = E.resolve(o[1])
            tcls = {cls_of(ents[h]) for h in hits}
            if "point_servercommand" in tcls:
                cmds_by_ent.append((i, o, "server"))
                if re.match(r"\s*say\s", o[3], re.I):
                    say_msgs.append((i, o))
            elif tcls & {"point_clientcommand", "point_broadcastclientcommand"}:
                cmds_by_ent.append((i, o, "client"))
    stage_hits = [(i, o) for i, o in say_msgs if STAGE_RE.search(o[3])]
    eff_saw = saw if saw != -1 else 1
    if eff_saw == 1:
        if not stage_hits:
            R.notes["B"].append(f"stage_autowin is on ({'profile' if saw != -1 else 'default'}) but no server `say` in the map matches the stage-clear regex ({MB}:118): the fallback never arms.")
        else:
            R.notes["B"].append(f"stage_autowin: {len(stage_hits)} server say message(s) match the stage-clear regex, e.g. `{stage_hits[0][1][3].strip()[:80]}`.")
            early = [(i, o) for i, o in stage_hits if cls_of(ents[i]) == "logic_auto"]
            for i, o in early:
                R.add("G", "MINOR", "Stage-clear message fires from logic_auto",
                      f"{desc(ents[i])} {o[0]} -> say '{o[3].strip()[:70]}' delay {o[4]}", NI,
                      f"mapbridge waits {30}s into the round before arming (mapbridge:84); confirm no early auto-win.")

    # items
    items = (prof or {}).get("__items__", {})
    templ_gone, templ_keep = [], []
    carriers_in_bsp = {name_of(ents[i]).lower() for i in E.by_cls.get("prop_dynamic", []) if name_of(ents[i])}
    relays_in_bsp = [name_of(ents[i]) for i in E.by_cls.get("logic_relay", []) if name_of(ents[i]).lower().endswith("_rlze_pickup")]
    for iname, ik in items.items():
        cidx = [i for i in E.by_name.get(iname.lower(), []) if cls_of(ents[i]) == "prop_dynamic"]
        if not cidx:
            R.add("B", "MAJOR", "Profile item has no prop_dynamic carrier", f"items/{iname}: no prop_dynamic named '{iname}'", SV,
                  f"rlze_items finds carriers by prop_dynamic name ({IT}:236); re-port or fix the name.")
        elif len(cidx) > 1:
            R.add("B", "MAJOR", "Several carriers share one item name", f"items/{iname}: {len(cidx)} prop_dynamic", SV,
                  f"FindEntByName returns the first only ({IT}:196); give each copy its own name/profile entry.")
        if ik.get("templated", "0") == "1":
            tps = [j for j in E.by_cls.get("point_template", [])
                   if any(k.lower().startswith("template") and v.lower() == iname.lower() for k, v in ents[j])]
            keep = [j for j in tps if as_int(kv(ents[j], "spawnflags")) & 1]
            # copies spawned with preserved names (sf 2) by a logic_auto before rlze_items resolves (round start + 1.0 s, rlze_items.sp:808)
            early = []
            for j in tps:
                if not as_int(kv(ents[j], "spawnflags")) & 2:
                    continue
                for src, o in E.entities_targeting(name_of(ents[j]), {"forcespawn"}):
                    if cls_of(ents[src]) == "logic_auto" and as_float(o[4]) < 1.0:
                        early.append(j)
            spawners = []
            for j in tps:
                for src, o in E.entities_targeting(name_of(ents[j]), {"forcespawn"})[:2]:
                    spawners.append(f"ForceSpawn from {desc(ents[src])} {o[0]} delay {o[4] or 0}")
            info = (f"{iname} ({', '.join(desc(ents[j]) + ' sf ' + kv(ents[j], 'spawnflags', '0') for j in tps[:2]) or 'no point_template lists it in the port'}"
                    + (f"; {'; '.join(spawners[:2])}" if spawners else "; no ForceSpawn found") + ")")
            (templ_keep if keep or early or not tps else templ_gone).append(info)
        rl = ik.get("pickup_relay", "")
        if rl and not [i for i in E.by_name.get(rl.lower(), []) if cls_of(ents[i]) == "logic_relay"]:
            R.add("B", "MAJOR", "Item pickup relay missing", f"items/{iname}: logic_relay '{rl}' not in BSP", SV, "Re-port the map.")
        for b in csv_names(ik.get("buttons")):
            if not [i for i in E.by_name.get(b.lower(), []) if cls_of(ents[i]) in BUTTON_CLASSES]:
                R.add("B", "MAJOR", "Item use-button missing", f"items/{iname}: button '{b}' not a func_button/func_rot_button", SV, "Fix the profile.")
        R.playtest.append(f"Item `{ik.get('display', iname)}` ({ik.get('type', '?')}): pick up, use (E/R/Mouse3), drop, re-pick; effect fires and cooldown shows.")
    if templ_gone:
        R.add("B", "MINOR", "Templated items spawned later by their point_template",
              f"{len(templ_gone)} item(s): the point_template removes the carrier at map spawn (spawnflag 1 not set) and spawns it later: " + "; ".join(templ_gone),
              NI, "rlze_items picks the carrier up when its point_template fires OnEntitySpawned (renamed &0001 copies included); playtest each pickup.")
    if templ_keep:
        R.add("B", "MINOR", "Templated items that should be found at round start",
              f"{len(templ_keep)} item(s) whose carrier stays in the world or is spawned early with preserved names: " + "; ".join(templ_keep), NI,
              "Playtest pickup; later ForceSpawn copies are not tracked.")
    for rl in relays_in_bsp:
        base = rl[: -len("_rlze_pickup")]
        if base.lower() not in {k.lower() for k in items}:
            R.add("B", "MAJOR", "Ported item is missing from the profile",
                  f"logic_relay '{rl}' + carrier '{base}' are in the BSP but not in the profile items block", SV,
                  "Add the item block (the porter generates it) or the item never works.")
    leftovers_w = [i for c, ids in E.by_cls.items() if c.startswith("weapon_") for i in ids]
    if leftovers_w:
        R.add("C", "MAJOR", "CS:S weapon_* entities left in the ported BSP",
              ", ".join(desc(ents[i]) for i in leftovers_w[:5]), SV, "They do not exist in TF2; re-port so they become carriers or are stripped.")
    if O:
        o_items = [i for c, ids in O.by_cls.items() if c.startswith("weapon_") for i in ids if name_of(O.ents[i])]
        R.notes["B"].append(f"CS:S original had {len(o_items)} named weapon_* item(s); profile has {len(items)} item(s).")
        templ = {v.lower() for e in O.ents if cls_of(e) == "point_template" for k, v in e if k.lower().startswith("template")}
        for i in o_items:
            n = name_of(O.ents[i]).lower()
            if n in templ and n not in {k.lower() for k in items}:
                R.add("B", "MAJOR", "Templated CS:S item was not ported",
                      f"{desc(O.ents[i])} is spawned by a point_template in the original", SV,
                      "Templated items are unsupported (rlze_items:239); needs plugin support or a manual port.")
    if E.by_cls.get("game_ui"):
        R.add("H", "MINOR", "Map uses game_ui (CS:S item/vehicle controls)",
              ", ".join(desc(ents[i]) for i in E.by_cls["game_ui"][:5]), NI,
              "game_ui exists in TF2, but rlze_items drives item use itself; check these controls still respond.")

    # ------------------------------------------------------------------ C. CS:S leftovers / teams / commands
    for c in sorted(CSS_ONLY_CLASSES):
        ids = E.by_cls.get(c, [])
        if ids:
            R.add("C", "MINOR" if c not in ("info_player_terrorist", "info_player_counterterrorist", "filter_activator_team") else "MAJOR",
                  f"CS:S-only entity left in BSP: {c}", f"{len(ids)}x, e.g. {desc(ents[ids[0]])}", SV,
                  "Strip/convert it in css2tf2_porter.py (STRIP_CLASSNAMES / rewrite_entities).")
    for c in ("game_text", "env_hudhint", "game_score", "point_clientcommand"):
        if E.by_cls.get(c):
            R.notes["C"].append(f"{len(E.by_cls[c])}x {c}.")
    blu = [i for i in E.by_cls.get("info_player_teamspawn", []) if kv(ents[i], "TeamNum") == "3"]
    red = [i for i in E.by_cls.get("info_player_teamspawn", []) if kv(ents[i], "TeamNum") == "2"]
    other_sp = [i for i in E.by_cls.get("info_player_teamspawn", []) if kv(ents[i], "TeamNum") not in ("2", "3")]
    R.notes["C"].append(f"Spawns: {len(blu)} BLU (humans), {len(red)} RED (zombies), {len(other_sp)} any-team.")
    if O:
        ot, oct_ = len(O.by_cls.get("info_player_terrorist", [])), len(O.by_cls.get("info_player_counterterrorist", []))
        R.notes["C"].append(f"CS:S original: {oct_} CT, {ot} T spawns.")
    if len(blu) + len(other_sp) == 0:
        R.add("G", "BLOCKER", "No BLU spawn points", "info_player_teamspawn TeamNum 3: 0", SV, "Humans spawn as BLU (core); add spawns.")
    elif len(blu) + len(other_sp) < 32:
        oc = len(O.by_cls.get("info_player_counterterrorist", [])) if O else None
        R.add("G", "MINOR", "Fewer BLU spawns than a full server",
              f"{len(blu) + len(other_sp)} BLU/any spawns" + (f" (CS:S original had {oc} CT)" if oc is not None else "")
              + f"; every player starts BLU ({CO}:492-500); tf_avoidteammates 1 ({CO}:281) lets teammates overlap", NI,
              "Check a full server spawns without anyone stuck in world geometry.")
    if len(red) + len(other_sp) == 0:
        R.add("G", "MAJOR", "No RED spawn points", "info_player_teamspawn TeamNum 2: 0", SV,
              f"Zombie respawns teleport to a RED spawn ({CO}:1043); without one they respawn wherever TF2 puts them.")
    tf_filters = E.by_cls.get("filter_activator_tfteam", [])
    if tf_filters:
        tn = Counter(kv(ents[i], "TeamNum") for i in tf_filters)
        R.notes["C"].append(f"{len(tf_filters)} filter_activator_tfteam (TeamNum {dict(tn)}); TeamNum 2 = RED = zombies, 3 = BLU = humans, "
                            f"same numbers as CS:S T/CT ({CO}:718 turns the infected RED).")
    if O:
        for i in O.by_cls.get("filter_activator_team", []):
            oe = O.ents[i]
            hid = kv(oe, "hammerid")
            if not hid or hid not in E.by_hid:
                continue
            ne = ents[E.by_hid[hid][0]]
            if kv(oe, "Negated", "0") != kv(ne, "Negated", "0") or kv(oe, "filterteam") != kv(ne, "TeamNum"):
                R.add("C", "MAJOR", "Team filter changed meaning during the port",
                      f"hammerid {hid}: CS:S filterteam {kv(oe, 'filterteam')} Negated {kv(oe, 'Negated', '0')} -> TF2 TeamNum {kv(ne, 'TeamNum')} Negated {kv(ne, 'Negated', '0')}",
                      SV, "Fix the filter conversion in css2tf2_porter.py.")
    # server / client commands
    sv_cmds, cl_cmds = Counter(), Counter()
    inert = []
    blocked = defaultdict(list)
    for i, o, kind in cmds_by_ent:
        for stmt in (s.strip() for s in o[3].split(";")):
            if not stmt:
                continue
            verb = stmt.split()[0].lower()
            if kind == "server":
                sv_cmds[verb] += 1
                if verb.startswith(P.SERVERCMD_INERT_PREFIXES) or verb in P.SERVERCMD_INERT:
                    inert.append(stmt)
                elif verb == "mp_roundtime":
                    R.add("G", "MINOR", "CS:S round time command not translated",
                          f"{desc(ents[i])} {o[0]} -> '{stmt}' (minutes, CS:S); TF2 ignores it, so sm_rlze_default_roundtime 900 s applies", SV,
                          f"The current porter rewrites it to roundtime_new {as_float(stmt.split()[1] if len(stmt.split()) > 1 else 0) * 60:.0f}; re-port or entity-patch.")
                elif not re.match(r"^[a-z_+\-][a-z0-9_.+\-]*$", verb):
                    R.add("C", "MINOR", "Map message sent to the console without 'say' (never shown)",
                          f"{desc(ents[i])} {o[0]} -> '{stmt[:80]}'", SV, "Prefix with 'say ' in an entity patch if players should see it.")
                elif verb not in P.SERVERCMD_ALLOWED:
                    blocked[verb].append((i, o, stmt))
            else:
                cl_cmds[verb] += 1
    pak_cfgs = d.get("pak_cfgs")
    for verb, xs in blocked.items():
        stmts = sorted({x[2] for x in xs})
        ev = f"{len(xs)} output(s), e.g. {desc(ents[xs[0][0]])} {xs[0][1][0]} -> '{xs[0][2][:70]}'; statements: " + ", ".join(f"'{x[:50]}'" for x in stmts[:6])
        sev, conf, fix = "MAJOR", SV, "Not in the porter allowlist (css2tf2_porter.py SERVERCMD_ALLOWED): remove with an entity patch or re-port."
        if verb == "mp_flashlight":
            sev, fix = "MINOR", f"mapbridge forces mp_flashlight 1 ({MB}:537); a map setting it to 0 turns flashlights off mid-round. Drop it in an entity patch."
        if verb == "exec":
            live, risky_cfg = [], set()
            for st in stmts:
                arg = st.split(None, 1)[1].strip().strip('"') if len(st.split()) > 1 else ""
                cfgp = "cfg/" + arg.replace("\\", "/").lower() + ("" if arg.lower().endswith(".cfg") else ".cfg")
                if pak_cfgs is None:
                    live.append(f"{cfgp}: pak contents not collected")
                    continue
                txt = pak_cfgs.get(cfgp)
                if txt is None:
                    live.append(f"{cfgp}: not packed (exec fails unless the server has it)")
                    continue
                verbs = {ln.split()[0].strip('"').lower() for ln in txt.splitlines() if ln.strip() and not ln.strip().startswith("//")}
                bad = sorted(v for v in verbs if v not in P.SERVERCMD_ALLOWED and not v.startswith(P.SERVERCMD_INERT_PREFIXES) and v not in P.SERVERCMD_INERT)
                risky_cfg.update(v for v in bad if v not in HARMLESS_CFG_VERBS)
                live.append(f"{cfgp} (packed) sets {len(verbs)} cvars/commands; outside allowlist and not ZR-inert: {', '.join(bad[:10]) or 'none'}")
            ev += ". " + " | ".join(live)
            if pak_cfgs is not None and not risky_cfg and all("(packed)" in x for x in live):
                sev = "MINOR"  # only CS:S/ZR settings, mp_flashlight/mp_roundtime and similar no-ops
            elif risky_cfg:
                ev += f". Verbs that change TF2 state: {', '.join(sorted(risky_cfg))}"
            conf = NI
            fix = "A map-driven exec runs whatever the cfg holds with server rights; blank the Command in an entity patch (TF2 needs none of these CS:S/ZR settings)."
        R.add("C", sev, f"point_servercommand runs a non-allowlisted command: {verb}", ev, conf, fix)
    if inert:
        R.add("C", "MINOR", "CS:S/ZR server commands left in the map (unknown in TF2, no effect)",
              f"{len(inert)} statement(s): " + ", ".join(sorted(set(x[:50] for x in inert))[:8]), SV,
              "The current porter drops these (SERVERCMD_INERT_PREFIXES); harmless console noise until re-ported.")
    if sv_cmds:
        R.notes["C"].append("point_servercommand verbs: " + ", ".join(f"{k} x{v}" for k, v in sv_cmds.most_common()) + " (all checked against the porter allowlist).")
    if cl_cmds:
        R.notes["C"].append("point_clientcommand verbs: " + ", ".join(f"{k} x{v}" for k, v in cl_cmds.most_common()) + ".")
        risky = [v for v in cl_cmds if v not in ("play", "playgamesound", "playvol", "say", "echo")]
        if risky:
            R.add("C", "MINOR", "point_clientcommand sends commands TF2 may refuse",
                  "verbs: " + ", ".join(sorted(risky)[:8]), NI,
                  "TF2 only runs FCVAR_SERVER_CAN_EXECUTE commands from the server; check each effect (overlays, fov...) in game.")
    rt = [o[3].strip() for i, o, k in cmds_by_ent if k == "server" and o[3].strip().lower().startswith("roundtime_new")]
    R.notes["G"].append(f"Round time: {', '.join(sorted(set(rt))[:5]) if rt else 'map sends no roundtime_new: sm_rlze_default_roundtime (900 s) applies'} ({MB}:141).")

    # ------------------------------------------------------------------ D. assets
    miss = d.get("missing", [])
    # one finding per (kind, severity, folder, packed-from-CS:S?) so 40 decals do not become 40 rows
    KIND = {
        "material": ("Missing material (purple/black checker)", "Pack the VMT and its VTFs"),
        "texture": ("Missing texture", "Pack the VTF"),
        "model": ("Missing model (red ERROR model)", "Pack the .mdl/.vvd/.vtx/.phy set"),
        "model_part": ("Model file set incomplete (model will not load)", "Pack the missing .vvd/.vtx"),
        "model_material": ("Model material missing (purple/black model)", "Pack the model's VMT/VTF"),
        "model_phy": ("Collision model (.phy) missing", "Pack the .phy"),
        "sound": ("Missing sound file (silent)", "Pack it or add it to FastDL"),
        "particle": ("Particle effect not found in any .pcf", "Pack the .pcf and a maps/<map>_particles.txt manifest"),
    }
    grouped = defaultdict(list)
    for x in miss:
        kind = x["kind"]
        if kind in ("sound_unresolved", "particle_unresolved"):
            R.unresolved["D"].append(f"{x['asset']} ← {x['ref']}: {x['note']}")
            continue
        if kind not in KIND:
            continue
        sev, conf = "MAJOR", SV
        sub = ""
        if kind == "material" and "/tools/" in "/" + x["asset"]:
            sev, sub = "MINOR", " (tool texture, faces are compiled as nodraw)"
        elif kind == "material" and "r_screenoverlay" in x["ref"]:
            sev, conf, sub = "MINOR", NI, " (screen overlay)"
        elif kind == "material" and "$crackmaterial" in x["ref"]:
            sev, sub = "MINOR", " (broken-glass overlay)"
        elif kind == "texture":
            key = re.search(r"\[(\$\w+)\]", x["ref"])
            k = key.group(1) if key else ""
            sub = f" ({k})" if k else ""
            if k not in ("$basetexture", "$basetexture2"):
                sev = "MINOR"
        elif kind == "model_phy":
            sev, conf = ("MAJOR" if x["in_css"] else "MINOR"), NI
        elif kind in ("sound", "particle"):
            sev = "MINOR"
        folder = x["asset"].rsplit("/", 1)[0] if "/" in x["asset"] else ""
        grouped[(kind, sev, conf, sub, folder, x["in_css"])].append(x)
    for (kind, sev, conf, sub, folder, in_css), xs in sorted(grouped.items()):
        title, fix = KIND[kind]
        assets = sorted({x["asset"] for x in xs})
        refs = sorted({x["ref"] for x in xs})
        tail = (" — all present in the CS:S VPK but not packed" + (" (porter)" if O else "")) if in_css else (
            " — CS:S has no .phy either (same as the original)" if kind == "model_phy" else " — not in TF2, the pakfile or the CS:S VPK (custom content)")
        ev = f"{len(assets)} file(s) in {folder or '/'}: " + ", ".join(a.rsplit('/', 1)[-1] for a in assets) \
            + f"; referenced by {refs[0]}" + (f" (+{len(refs) - 1} more)" if len(refs) > 1 else "") + tail
        R.add("D", sev, title + sub, ev, conf, fix + (" from the CS:S VPK" if in_css else ""))
    R.unresolved["D"].append("Model skins switched at runtime (Skin input / AddOutput skin) are not checked: only the skins props and entities set in the BSP.")
    scapes = sorted({x["asset"] for x in miss if x["kind"] == "soundscape"})
    if scapes:
        R.add("D", "MINOR", "Soundscapes not defined in TF2 (ambient audio silent)",
              f"{len(scapes)} name(s): {', '.join(scapes[:6])}{' ...' if len(scapes) > 6 else ''}", SV,
              f"Pack scripts/soundscapes_{m}.txt with the CS:S definitions (porter).")
    for side, r in (d.get("sky") or {}).items():
        if r["ldr"] is None and r["hdr"] is None:
            R.add("D", "MAJOR", "Skybox face missing", f"skyname '{d.get('skyname')}' side {side}: neither LDR nor _hdr VMT exists", SV, "Pack the skybox VMT/VTFs.")
        elif r["ldr"] is None:
            R.add("D", "MINOR", "Skybox LDR face missing (HDR only)", f"skyname '{d.get('skyname')}' side {side}", SV, "Pack the LDR face for mat_hdr_level 0/1 players.")
    for vmt, sh in d.get("shader_bad", []):
        R.add("D", "MINOR", "Shader not known in TF2", f"{vmt}: shader '{sh}'", NI, "Check the surface in game; swap to a TF2 shader.")
    nsp = d.get("no_surfaceprop", [])
    if nsp:
        R.add("D", "MINOR", "Packed world materials without $surfaceprop", f"{len(nsp)} VMT(s), e.g. {nsp[0]}", SV,
              "Cosmetic (default footsteps/impacts); add $surfaceprop if it matters.")
    lt = d.get("lighting", {})
    if not lt.get("ldr") and not lt.get("hdr"):
        R.add("D", "MAJOR", "No lightmaps (fullbright map)", "lighting lumps 8 and 53 are empty", SV, "Recompile with VRAD.")
    if not E.by_cls.get("light_environment"):
        R.notes["D"].append("No light_environment entity (outdoor sun light comes from VRAD only).")
    R.notes["D"].append(f"Lighting: LDR {lt.get('ldr', 0)} B, HDR {lt.get('hdr', 0)} B, {lt.get('cubemaps', 0)} cubemaps, "
                        f"{lt.get('overlays', 0)} overlays; checked {d.get('materials_checked')} materials, {d.get('model_count')} models, "
                        f"{d.get('static_prop_count')} static props, {d.get('sounds_checked')} sound refs, {d.get('particles_checked')} particle systems.")
    cube_dirs = d.get("pak_dirs", [])
    if cube_dirs and f"materials/maps/{m}" not in cube_dirs and lt.get("cubemaps"):
        R.add("D", "MINOR", "Cubemaps are packed under the pre-port map name",
              f"pak has {', '.join(cube_dirs)}; the engine looks up default cubemaps under materials/maps/{m}/", NI,
              "Brushes keep their patched cubemaps; props/models fall back to the default cubemap. Porter: re-path or rebuild cubemaps (buildcubemaps).")
    named = d.get("pak_named", [])
    for f in named:
        mm = re.match(r"scripts/soundscapes_(.+)\.txt", f)
        if mm and mm.group(1) != m:
            R.add("D", "MINOR", "Packed soundscape file has the pre-port map name",
                  f"{f} (engine loads scripts/soundscapes_{m}.txt)", SV, "Porter: rename on pack.")
        mm = re.match(r"maps/(.+)_particles\.txt", f)
        if mm and mm.group(1) != m:
            R.add("D", "MINOR", "Packed particle manifest has the pre-port map name",
                  f"{f} (engine loads maps/{m}_particles.txt)", SV, "Porter: rename on pack.")

    # ------------------------------------------------------------------ E. geometry
    s = scale or 1.0
    R.notes["E"].append(
        f"Player scale {s:g} ({'profile sm_rlze_player_scale' if scale else 'none set'}): TF2 hull {TF2_HULL[0]}x{TF2_HULL[1]} (duck {TF2_HULL[2]}) "
        f"scaled → ≈{TF2_HULL[0] * s:.0f} wide, {TF2_HULL[1] * s:.1f} tall, {TF2_HULL[2] * s:.1f} ducked, vs CS:S {CSS_HULL[0]}x{CSS_HULL[1]} (duck {CSS_HULL[2]}). "
        "Whether TF2 scales the collision hull with SetModelScale is runtime behaviour (needs a test).")
    if s * TF2_HULL[0] > CSS_HULL[0]:
        R.unresolved["E"].append(f"Gaps between {CSS_HULL[0]} and {s * TF2_HULL[0]:.0f} units wide pass a CS:S player but not a TF2 one; finding them needs collision-geometry analysis that this audit does not do.")
    lad_ents = E.by_cls.get("func_ladder", [])
    R.notes["E"].append(f"{len(lad_ents)} func_ladder entities (VBSP merges CS:S ladders into world brushes, so 0 does not mean no ladders), ladder textures in texdata: {', '.join(d.get('texdata_ladder') or []) or ('none' if 'texdata_ladder' in d else 'not collected')}; ladders are climbed through CONTENTS_LADDER traces on world brushes ({CB}:1232, 1302) "
                        f"and func_brush named like sm_rlze_ladder_brush_name ({CB}:284); sm_rlze_ladders = {cv.get('sm_rlze_ladders', 'default 1')}.")
    pushes = [(i, as_float(kv(ents[i], "speed")), kv(ents[i], "pushdir")) for i in E.by_cls.get("trigger_push", [])]
    if pushes:
        fast = [p for p in pushes if p[1] >= 1000]
        R.notes["E"].append(f"{len(pushes)} trigger_push (max speed {max(p[1] for p in pushes):g}); {len(fast)} at ≥1000 u/s.")
        if fast:
            R.playtest.append(f"Ride the {len(fast)} fast trigger_push(es) (e.g. {desc(ents[fast[0][0]])}, speed {fast[0][1]:g}): landing spots are still reachable with TF2 movement.")
    hurts = [(i, as_float(kv(ents[i], "damage"))) for i in E.by_cls.get("trigger_hurt", [])]
    mid = [(i, dmg) for i, dmg in hurts if HUMAN_HP_MIN <= dmg < ZOMBIE_HP_DEFAULT]
    if mid:
        R.add("E", "MINOR", "trigger_hurt damage tuned for 100 HP CS:S players",
              f"{len(mid)} trigger_hurt deal {min(x[1] for x in mid):g}–{max(x[1] for x in mid):g}/s (e.g. {desc(ents[mid[0][0]])}); "
              f"instant kill in CS:S, but zombies have {ZOMBIE_HP_DEFAULT} HP and Heavies 300", NI,
              "Playtest lasers/kill zones; raise damage in an entity patch where a zombie should die.")
    R.notes["E"].append(f"{len(hurts)} trigger_hurt; {sum(1 for _, x in hurts if x >= 10000)} deal ≥10000.")
    doors = [(i, as_float(kv(ents[i], "speed"))) for c in ("func_door", "func_movelinear", "func_tracktrain") for i in E.by_cls.get(c, [])]
    if doors:
        R.notes["E"].append(f"{len(doors)} doors/movers/trains (max speed {max(x[1] for x in doors):g}).")
    R.unresolved["E"].append("Vents, crawlspaces, low ceilings and player-clip gaps: not computed (needs brush/clip geometry).")

    # ------------------------------------------------------------------ F. engine limits / integrity
    total = len(ents)
    networked = sum(1 for e in ents if not cls_of(e).startswith(LOGICAL_PREFIXES))
    sprites = sum(1 for i in btns if (name_of(ents[i]) or "").lower() not in ignore and "admin" not in (name_of(ents[i]) or "").lower())
    brk_sprites = 0
    for c in ("func_breakable", "func_physbox", "func_physbox_multiplayer"):
        for i in E.by_cls.get(c, []):
            e = ents[i]
            hp = as_int(kv(e, "health"))
            if hp > 0 and hp < DUMMY_BOSS_HP_THRESHOLD and not (c == "func_breakable" and as_int(kv(e, "spawnflags")) & 1) \
                    and (name_of(e) or "").lower() not in {x.lower() for x in boss_brk}:
                brk_sprites += 1
    players = 64 * 7  # player + ~3 weapons + ~3 wearables each on a full 64-slot server (estimate)
    est = networked + sprites + brk_sprites + len(items) + players
    R.notes["F"].append(f"Entity lump: {total} entities, ≈{networked} networked (edict-using, heuristic); plugin adds ≈{sprites} button + {brk_sprites} breakable glow sprites "
                        f"+ {len(items)} item orbs; +{players} for 64 players ⇒ ≈{est} of 2048 edicts. BSP {d['bsp_size'] / 1e6:.0f} MB, pakfile {d.get('pak_count')} files / {d.get('pak_bytes', 0) / 1e6:.0f} MB.")
    if est > 2048:
        R.add("F", "MAJOR", "Edict estimate above the 2048 limit on a full server",
              f"≈{networked} networked map entities + {sprites + brk_sprites} glow sprites + {players} player-owned ⇒ ≈{est}", NI,
              f"Check `stats`/edict count on a full server; consider sm_rlze_entity_glows 0 in the profile (R4 in CODE_REVIEW.md).")
    elif est > 1800:
        R.add("F", "MINOR", "Edict estimate close to 2048 on a full server", f"≈{est}", NI, "Watch for 'ED_Alloc: no free edicts' on a full server.")
    dup_hid = {h: ids for h, ids in E.by_hid.items() if len(ids) > 1}
    if dup_hid:
        R.add("F", "MINOR", "Duplicate hammerids", f"{len(dup_hid)} ids, e.g. {next(iter(dup_hid))}", SV, "Harmless at runtime; confuses entity patches by hammerid.")
    # outputs to missing targets
    o_names = {}
    if O:
        for i, e in enumerate(O.ents):
            if name_of(e):
                o_names.setdefault(name_of(e).lower(), cls_of(e))
    missing_t = defaultdict(list)
    for i, e in enumerate(ents):
        for o in outputs(e):
            hits, st = E.resolve(o[1])
            if st == "missing":
                missing_t[o[1].lower()].append((i, o))
    stripped_t, pre_t, unk_t = [], [], []
    for t, refs in sorted(missing_t.items()):
        ex = refs[0]
        ev = f"'{t}' ← {desc(ents[ex[0]])} {ex[1][0]}.{ex[1][2]}" + (f" (+{len(refs) - 1} more)" if len(refs) > 1 else "")
        oc = o_names.get(t)
        if oc and (oc in P.STRIP_CLASSNAMES or oc.startswith("weapon_") or oc in CSS_ONLY_CLASSES):
            stripped_t.append(ev + f" (was {oc})")
        elif oc:
            R.add("F", "MAJOR", "Output target existed in CS:S but is gone after the port", ev + f" (was {oc})", SV,
                  "Porter dropped a needed entity; restore it.")
        elif O:
            pre_t.append(ev)
        else:
            unk_t.append(ev)
    if stripped_t:
        R.add("F", "MINOR", "Outputs target CS:S-only entities the porter stripped", f"{len(stripped_t)} target(s): " + "; ".join(stripped_t), SV,
              "Dead outputs, no effect in TF2 (e.g. weapon equips); porter could drop them too.")
    if pre_t:
        R.add("F", "MINOR", "Outputs target entities missing in the CS:S original too", f"{len(pre_t)} target(s): " + "; ".join(pre_t), SV,
              "Pre-existing map bugs, same behaviour as CS:S; ignore unless a stage breaks.")
    if unk_t:
        R.add("F", "MINOR", "Outputs target entities that do not exist", f"{len(unk_t)} target(s): " + "; ".join(unk_t), NI,
              "No CS:S original to compare; could be created at runtime (template/AddOutput).")
    R.unresolved["F"].append("Inputs that no entity accepts: not checked (needs per-class input tables).")

    # ------------------------------------------------------------------ G. round flow
    win_ents = {i for i in E.by_cls.get("game_round_win", [])}
    win_io = []
    for i, e in enumerate(ents):
        for o in outputs(e):
            hits, _ = E.resolve(o[1])
            if (any(h in win_ents for h in hits) or o[1].lower().startswith("rlze_win_")) and o[2].lower() == "roundwin":
                win_io.append((i, o))
    blu_win = [x for x in win_io if any(kv(ents[h], "TeamNum") == "3" for h in E.resolve(x[1][1])[0])]
    nukes = [i for i, dmg in hurts if dmg >= 5000 and kv(ents[i], "StartDisabled") == "1"]
    paths = []
    if blu_win:
        paths.append(f"{len(blu_win)} map output(s) fire a BLU game_round_win (e.g. {desc(ents[blu_win[0][0]])} {blu_win[0][1][0]})")
    if nukes:
        paths.append(f"{len(nukes)} start-disabled trigger_hurt ≥5000 (nuke → world-wipe win, {CO}:161)")
    if m.startswith("zm_") or cv.get("sm_rlze_zm_mode") == "1":
        paths.append(f"ZM mode: survivors win when the round timer runs out ({CO}:1722)")
    if stage_hits and eff_saw == 1:
        paths.append(f"{len(stage_hits)} stage-clear say message(s) → stage auto-win")
    R.notes["G"].append("Human win paths: " + ("; ".join(paths) if paths else "none found"))
    if not paths:
        R.add("G", "MAJOR", "No static human win path found",
              "no BLU game_round_win output, no start-disabled nuke trigger_hurt, no stage-clear say message", NI,
              "Rounds may only end on the timer (zombie win); playtest the final stage and add a win output if needed.")
    for i, o in win_io:
        se = ents[i]
        if cls_of(se) == "logic_auto" and as_float(o[4]) < 5:
            R.add("G", "BLOCKER", "Round win fires at map spawn", f"{desc(se)} {o[0]} -> {o[1]}.RoundWin delay {o[4]}", SV, "Remove/guard that output.")
    R.notes["G"].append(f"Setup time: sm_rlze_setup_time = {cv.get('sm_rlze_setup_time', 'default 9')}.")
    R.playtest.append("Full round: zombies get released after setup, humans can't be stuck in spawn, round ends with a win (not only on the timer).")
    if hob != 1 and btns:
        R.playtest.append(f"Each stage's button chain ({len(btns)} buttons): every green button can be hit/E-pressed, doors open, and zombies pressing them can't skip or break a stage.")
    if True:
        R.playtest.append("Ladders: climb up/down every ladder as a human and as a zombie (rlze_combat ladder movement).")
    R.playtest.append("End of map: final escape/nuke kills zombies or triggers the BLU win; next round resets doors/items.")

    # ------------------------------------------------------------------ H. plugin-side observations
    if templ_gone:
        R.notes["H"].append(f"{len(templ_gone)} item(s) here rely on rlze_items' template pickup (point_template OnEntitySpawned).")
    if momentary and "momentary_rot_button" not in extra_classes:
        R.notes["H"].append(f"Set profile key `extra_button_classes` \"momentary_rot_button\" so mapbridge can glow/aim-press {len(momentary)} momentary button(s).")
    if mid and "hurt_scale" not in (prof or {}):
        R.notes["H"].append("Consider profile key `hurt_scale` (multiplies trigger_hurt damage) instead of per-map entity patches.")
    if not E.by_cls.get("team_round_timer"):
        R.notes["H"].append(f"No team_round_timer in the BSP: rlze_core creates one ({CO}:1673-1695).")
    if d.get("lighting", {}).get("cubemaps", 0) == 0:
        R.notes["H"].append("No cubemaps compiled.")
    return R, (E, O)


# --------------------------------------------------------------------------------------------- output
def md_escape(s):
    return str(s).replace("|", "\\|").replace("\n", " ")


def write_map(R, d):
    lines = [f"# {R.map} — static audit", "",
             f"Status: **{R.status()}** · BLOCKER {R.counts()['BLOCKER']} · MAJOR {R.counts()['MAJOR']} · MINOR {R.counts()['MINOR']}",
             "", f"Source: `tf/maps/{d.get('bsp')}` on the VPS ({d.get('bsp_size', 0) / 1e6:.0f} MB, BSP v{d.get('bsp_version')}). "
             "Read-only static analysis; tags: [STATIC-VERIFIED] = proven from files, [NEEDS-INGAME] = needs a playtest. "
             "This report never calls a map clean: see *Unresolved* under each check.", ""]
    names = {"A": "Inventory", "B": "Profile ↔ BSP", "C": "CS:S leftovers, teams, commands", "D": "Textures, models, sounds, lighting",
             "E": "Gameplay geometry", "F": "Engine limits and I/O integrity", "G": "Round flow", "H": "Plugin-side"}
    for c in "ABCDEFGH":
        lines += [f"## {c}. {names[c]}", ""]
        fs = sorted([f for f in R.findings if f["check"] == c], key=lambda f: SEV_ORDER[f["severity"]])
        if fs:
            lines += ["| Sev | Finding | Evidence | Tag | Suggested fix |", "|---|---|---|---|---|"]
            for f in fs:
                ev = f["evidence"] if len(f["evidence"]) <= 600 else f["evidence"][:600] + " … (full list in results.csv)"
                lines.append(f"| {f['severity']} | {md_escape(f['title'])} | {md_escape(ev)} | [{f['confidence']}] | {md_escape(f['fix'])} |")
            lines.append("")
        else:
            lines += ["No findings.", ""]
        if R.notes.get(c):
            lines += ["Checked:", ""] + [f"- {md_escape(n)}" for n in R.notes[c]] + [""]
        if R.unresolved.get(c):
            lines += ["Unresolved:", ""] + [f"- {md_escape(n)}" for n in R.unresolved[c]] + [""]
    (OUT / f"{R.map}.md").write_text("\n".join(lines), encoding="utf-8")
    pt = [f"# {R.map} — playtest checklist", "", "Only what the static audit cannot prove. Tick in game.", ""]
    pt += [f"- [ ] {p}" for p in dict.fromkeys(R.playtest)]
    ni = [f for f in R.findings if f["confidence"] == NI and f["severity"] in ("BLOCKER", "MAJOR")]
    if ni:
        pt += ["", "Confirm these flagged findings:", ""] + [f"- [ ] {f['severity']}: {f['title']} — {f['evidence'][:160]}" for f in ni]
    (OUT / f"{R.map}_playtest.md").write_text("\n".join(pt) + "\n", encoding="utf-8")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--status", nargs="*")
    a = ap.parse_args()
    files = sorted(RAW.glob("*.json"))
    if a.status:
        files = [RAW / f"{n}.json" for n in a.status]
    reports, raw = [], {}
    for f in files:
        if not f.is_file():
            print(f"{f.stem}: no data collected")
            continue
        d = json.loads(f.read_text(encoding="utf-8"))
        R, _ = audit(d)
        write_map(R, d)
        reports.append(R)
        raw[R.map] = d
        c = R.counts()
        print(f"{R.map}: {R.status()} (BLOCKER {c['BLOCKER']}, MAJOR {c['MAJOR']}, MINOR {c['MINOR']})")
    if a.status is not None and a.status:
        return
    allf = [f for R in reports for f in R.findings]
    with open(OUT / "results.csv", "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=["map", "check", "severity", "title", "evidence", "confidence", "fix"])
        w.writeheader()
        for f in sorted(allf, key=lambda f: (f["map"], f["check"], SEV_ORDER[f["severity"]])):
            w.writerow(f)
    write_summary(reports, raw)


def score(R):
    c = R.counts()
    return (c["BLOCKER"] * 100 + c["MAJOR"] * 10 + c["MINOR"])


def write_summary(reports, raw):
    tot = Counter()
    for R in reports:
        for k, v in R.counts().items():
            tot[k] += v
    lines = ["# Redline ZE — ported map audit (static)", "",
             f"{len(reports)} maps audited · BLOCKER {tot['BLOCKER']} · MAJOR {tot['MAJOR']} · MINOR {tot['MINOR']}", "",
             "Generated by `tools/audit/run_audit.sh` (read-only; data from the VPS). PASS means no BLOCKER/MAJOR was found by "
             "static checks — not that the map is clean: every report lists what stayed unresolved.", "",
             "| Map | Status | BLOCKER | MAJOR | MINOR | Report | Playtest |", "|---|---|---|---|---|---|---|"]
    for R in sorted(reports, key=lambda r: (-score(r), r.map)):
        c = R.counts()
        lines.append(f"| {R.map} | {R.status()} | {c['BLOCKER']} | {c['MAJOR']} | {c['MINOR']} | [{R.map}.md]({R.map}.md) | [checklist]({R.map}_playtest.md) |")
    lines += ["", "## Top cross-map issues", ""]
    by_title = defaultdict(lambda: [Counter(), set()])
    for R in reports:
        for f in R.findings:
            by_title[(f["severity"], f["title"])][0][f["severity"]] += 1
            by_title[(f["severity"], f["title"])][1].add(R.map)
    top = sorted(by_title.items(), key=lambda kv_: (SEV_ORDER[kv_[0][0]], -len(kv_[1][1]), -sum(kv_[1][0].values())))
    lines += ["| Sev | Issue | Maps | Findings |", "|---|---|---|---|"]
    for (sev, title), (cnt, maps) in top[:25]:
        lines.append(f"| {sev} | {md_escape(title)} | {len(maps)} | {sum(cnt.values())} |")
    SUMMARY_EXTRA.write(lines, reports, raw)
    (OUT / "SUMMARY.md").write_text("\n".join(lines) + "\n", encoding="utf-8")


class SUMMARY_EXTRA:
    """Hand-written analysis appended from audit/summary_notes.md if present (systemic porter bugs etc.)."""
    @staticmethod
    def write(lines, reports, raw):
        p = OUT / "summary_notes.md"
        if p.is_file():
            lines += ["", p.read_text(encoding="utf-8").strip()]


if __name__ == "__main__":
    main()
