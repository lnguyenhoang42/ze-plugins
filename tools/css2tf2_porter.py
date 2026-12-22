#!/usr/bin/env python3
"""
css2tf2_porter.py - Direct Binary CS:S -> TF2 ZE (.bsp) Porter for Redline ZE
Preserves vvis, vrad lightmaps, displacements, and CONTENTS_LADDER without Hammer.
"""

from __future__ import annotations
import argparse
import io
import lzma
import re
import struct
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable

try:
    import vpk  # pip install vpk
except ImportError:
    vpk = None

HEADER_MAGIC = b"VBSP"
HEADER_LUMPS = 64
LUMP_ENTITIES = 0
LUMP_GAME_LUMP = 35
LUMP_PAKFILE = 40
LUMP_TEXDATA_STRING_DATA = 43
GAMELUMP_SPRP = 0x73707270  # 'sprp'

STRIP_CLASSNAMES = {
    "func_buyzone",
    "func_hostage_rescue",
    "func_bomb_target",
    "hostage_entity",
    "info_hostage_spawn",
    "game_player_equip",
    "info_map_parameters",
    "game_round_end",
    "cs_team_manager",
    "cs_player_manager",
}

# CS:S info_map_parameters FireWinCondition integer codes
CSS_CT_WIN_CODES = {1, 4, 5, 6, 7, 10, 11, 13}
CSS_T_WIN_CODES = {0, 2, 3, 8, 12, 14}

VMT_TEX_KEYS = {
    "$basetexture", "$basetexture2", "$bumpmap", "$bumpmap2",
    "$normalmap", "$envmapmask", "$detail", "$blendmodulatetexture",
    "$lightwarptexture", "$phongexponenttexture", "$refracttinttexture",
    "$envmap", "$selfillummask", "$dudvmap",
    "$crackmaterial", "$bottommaterial", "$underwateroverlay",
    "include",
}
# Keys of VMT_TEX_KEYS whose value is another material (.vmt), not a texture (.vtf)
VMT_MATERIAL_KEYS = {"include", "$crackmaterial", "$bottommaterial", "$underwateroverlay"}
# Values that name an engine-made texture, never a file
VMT_NONFILE_VALUES = ("env_cubemap", "_rt_")
# One VMT token: // comment, "quoted string", { or }, or a bare word
VMT_TOKEN_RE = re.compile(r'//[^\n]*|"([^"]*)"|([{}])|([^\s{}"]+)')

SOUND_PREFIX_CHARS = "*#@><^)(~$!?"

# Entity keyvalues that hold a material path (decals, overlays, beams, smoke, glow sprites...)
MATERIAL_KEYS = {
    "material", "texture", "smokematerial", "overlaymaterial", "lightglowmaterial",
    "spritename", "halomaterial", "trailmaterial", "decalmaterial",
}


def cstr(blob: bytes) -> str:
    head, _, _ = blob.partition(b"\x00")
    return head.decode("latin1", errors="ignore")


def norm_asset_path(p: str) -> str:
    p = p.replace("\\", "/").strip()
    while "//" in p:
        p = p.replace("//", "/")
    while p.startswith("./") or p.startswith("/"):
        p = p[2:] if p.startswith("./") else p[1:]
    return p.lower()


def maybe_decompress_valve_lzma(data: bytes) -> tuple[bytes, bool]:
    """Unpacks Valve's 17-byte 'LZMA' lump header if present."""
    if len(data) < 17 or data[:4] != b"LZMA":
        return data, False
    actual_size, lzma_size = struct.unpack_from("<II", data, 4)
    props = data[12:17]
    stream = data[17 : 17 + lzma_size]
    alone_blob = props + struct.pack("<Q", actual_size) + stream
    return lzma.decompress(alone_blob, format=lzma.FORMAT_ALONE), True


# ---------------------------------------------------------------------------
# 1. Binary BSP Container (v19 / v20 + GameLump Absolute Offset Relocation)
# ---------------------------------------------------------------------------

@dataclass
class LumpEntry:
    fileofs: int
    filelen: int
    version: int
    fourcc: bytes
    data: bytes = b""


class BSPFile:
    def __init__(self, path: Path) -> None:
        self.path = path
        raw = path.read_bytes()
        if len(raw) < 8 + HEADER_LUMPS * 16 + 4:
            raise ValueError(f"Truncated BSP: {len(raw)} bytes is shorter than the header")
        magic, self.version = struct.unpack_from("<4si", raw, 0)
        if magic != HEADER_MAGIC or self.version not in (19, 20):
            raise ValueError(f"Unsupported BSP header: magic={magic!r}, version={self.version}")

        self.lumps: list[LumpEntry] = []
        offset = 8
        for i in range(HEADER_LUMPS):
            fileofs, filelen, ver, fourcc = struct.unpack_from("<iii4s", raw, offset)
            if filelen > 0 and (fileofs < 0 or fileofs + filelen > len(raw)):
                raise ValueError(f"Truncated or corrupt BSP: lump {i} ({fileofs}+{filelen}) is past the end of the file ({len(raw)} bytes)")
            chunk = raw[fileofs : fileofs + filelen] if filelen > 0 else b""
            self.lumps.append(LumpEntry(fileofs, filelen, ver, fourcc, chunk))
            offset += 16

        (self.map_revision,) = struct.unpack_from("<i", raw, offset)

    def read_lump_uncompressed(self, idx: int) -> bytes:
        raw = self.lumps[idx].data
        unpacked, was_lzma = maybe_decompress_valve_lzma(raw)
        if was_lzma:
            self.lumps[idx].data = unpacked
            self.lumps[idx].fourcc = b"\x00\x00\x00\x00"
        return self.lumps[idx].data

    def relocate_gamelump(self, old_base: int, new_base: int) -> None:
        """Lump 35 child dgamelump_t entries store ABSOLUTE file offsets from byte 0."""
        raw = bytearray(self.lumps[LUMP_GAME_LUMP].data)
        if len(raw) < 4 or old_base == new_base:
            return
        (count,) = struct.unpack_from("<i", raw, 0)
        delta = new_base - old_base
        pos = 4
        for _ in range(count):
            gid, flags, ver, fileofs, filelen = struct.unpack_from("<iHHii", raw, pos)
            if fileofs > 0:
                struct.pack_into("<i", raw, pos + 8, fileofs + delta)
            pos += 16
        self.lumps[LUMP_GAME_LUMP].data = bytes(raw)

    def extract_sprp_models(self) -> set[str]:
        """Reads StaticPropDictLump_t (128-byte fixed strings at byte 0 of sprp)."""
        models: set[str] = set()
        raw = self.lumps[LUMP_GAME_LUMP].data
        if len(raw) < 4:
            return models
        old_base = self.lumps[LUMP_GAME_LUMP].fileofs
        (count,) = struct.unpack_from("<i", raw, 0)
        entries: list[tuple[int, int, int, int]] = []
        pos = 4
        for _ in range(count):
            gid, flags, _ver, fileofs, filelen = struct.unpack_from("<iHHii", raw, pos)
            entries.append((gid, flags, fileofs, filelen))
            pos += 16

        for i, (gid, flags, fileofs, filelen) in enumerate(entries):
            if gid != GAMELUMP_SPRP or fileofs <= 0:
                continue
            rel_start = fileofs - old_base
            if flags & 1:
                next_ofs = len(raw) + old_base
                for _, _, n_ofs, _ in entries[i + 1 :]:
                    if n_ofs > fileofs:
                        next_ofs = n_ofs
                        break
                sprp_raw = raw[rel_start : next_ofs - old_base]
                sprp, _ = maybe_decompress_valve_lzma(sprp_raw)
            else:
                sprp = raw[rel_start : rel_start + filelen]

            if len(sprp) >= 4:
                (dict_entries,) = struct.unpack_from("<i", sprp, 0)
                for d_idx in range(dict_entries):
                    start = 4 + d_idx * 128
                    if start + 128 <= len(sprp):
                        name = cstr(sprp[start : start + 128])
                        if name:
                            models.add(norm_asset_path(name))
        return models

    def extract_brush_materials(self) -> set[str]:
        raw = self.read_lump_uncompressed(LUMP_TEXDATA_STRING_DATA)
        if not raw:
            return set()
        mats: set[str] = set()
        for item in raw.split(b"\x00"):
            if item:
                p = norm_asset_path(item.decode("latin1", errors="ignore"))
                if not p.startswith("materials/"):
                    p = f"materials/{p}"
                if not p.endswith(".vmt"):
                    p = f"{p}.vmt"
                mats.add(p)
        return mats

    def save(self, out_path: Path) -> None:
        header_size = 8 + (16 * HEADER_LUMPS) + 4
        out = bytearray(b"\x00" * header_size)
        old_gl_ofs = self.lumps[LUMP_GAME_LUMP].fileofs

        for idx, lump in enumerate(self.lumps):
            if not lump.data:
                lump.fileofs = 0
                lump.filelen = 0
                continue
            pad = (-len(out)) & 3
            if pad:
                out.extend(b"\x00" * pad)
            new_ofs = len(out)
            if idx == LUMP_GAME_LUMP:
                self.relocate_gamelump(old_gl_ofs, new_ofs)
            lump.fileofs = new_ofs
            lump.filelen = len(lump.data)
            out.extend(lump.data)

        struct.pack_into("<4si", out, 0, HEADER_MAGIC, self.version)
        pos = 8
        for lump in self.lumps:
            struct.pack_into("<iii4s", out, pos, lump.fileofs, lump.filelen, lump.version, lump.fourcc)
            pos += 16
        struct.pack_into("<i", out, pos, self.map_revision)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_bytes(out)


# ---------------------------------------------------------------------------
# 2. Lossless Entity Lump Parser & CS:S -> TF2 Rewriter
# ---------------------------------------------------------------------------

KVList = list[tuple[str, str]]
ENT_BLOCK_RE = re.compile(r"\{([^{}]*)\}", re.DOTALL)
KV_PAIR_RE = re.compile(r'"([^"]*)"\s*"([^"]*)"')


ADMIN_BUTTON_RE = re.compile(r"(admin|zm_mode|killall)", re.I)


def get_kv(ent: KVList, key: str, default: str = "") -> str:
    k_low = key.lower()
    for k, v in ent:
        if k.lower() == k_low:
            return v
    return default


def set_kv(ent: KVList, key: str, val: str) -> None:
    k_low = key.lower()
    for i, (k, _) in enumerate(ent):
        if k.lower() == k_low:
            ent[i] = (k, val)
            return
    ent.append((key, val))


def del_kv(ent: KVList, key: str) -> None:
    k_low = key.lower()
    ent[:] = [(k, v) for k, v in ent if k.lower() != k_low]


def parse_entities(raw_lump: bytes) -> list[KVList]:
    text = cstr(raw_lump)
    entities: list[KVList] = []
    for m in ENT_BLOCK_RE.finditer(text):
        kvs = [(km.group(1), km.group(2)) for km in KV_PAIR_RE.finditer(m.group(1))]
        if kvs:
            entities.append(kvs)
    return entities


def serialize_entities(entities: list[KVList]) -> bytes:
    lines: list[str] = []
    for ent in entities:
        lines.append("{")
        for k, v in ent:
            lines.append(f'"{k}" "{v}"')
        lines.append("}")
    return ("\n".join(lines) + "\n\x00").encode("latin1")


@dataclass
class PortReport:
    blu_spawns: int = 0
    red_spawns: int = 0
    team_filters_ported: int = 0
    round_win_ios_ported: int = 0
    nuke_hurts_found: int = 0
    stripped_entities: int = 0
    scale_triggers_created: int = 0
    materia_items: list[dict[str, str]] = field(default_factory=list)
    items: list[dict] = field(default_factory=list)
    admin_buttons: list[str] = field(default_factory=list)
    boss_counters: list[str] = field(default_factory=list)
    boss_breakables: list[str] = field(default_factory=list)
    estimated_setup_time: int = 20
    setup_source: str = "default"
    setup_candidates: list[tuple[int, str]] = field(default_factory=list)
    packed_files: int = 0
    hdr_cubemap_aliases: int = 0
    unshadowed_files: int = 0
    renamed_map_files: int = 0
    servercmd_kept: int = 0
    servercmd_translated: int = 0
    servercmd_inert: int = 0
    servercmd_blocked: list[str] = field(default_factory=list)
    packed_cfgs: list[str] = field(default_factory=list)


# ---------------------------------------------------------------------------
# point_servercommand sanitizing
# Redline turns sv_allow_point_servercommand on, so anything a map sends to a point_servercommand runs
# as server console input. Only allowlisted statements survive the port; everything else is removed
# and listed so a human can review it (and re-allow a verb with --allow-servercmd if it's legitimate).
# ---------------------------------------------------------------------------
SERVERCMD_ALLOWED = {
    # chat / HUD (rlze_mapbridge parses "say" for stage timers)
    "say", "say_team", "sm_say", "sm_csay", "sm_hsay", "sm_tsay",
    # Redline round clock, round restart, map "nuke" slays
    "roundtime_new", "mp_restartgame", "sm_slay",
    # movement / physics settings maps legitimately tune (rlze_mapbridge resets them at map end)
    "sv_gravity", "sv_airaccelerate", "sv_accelerate", "sv_friction", "sv_wateraccelerate",
    "sv_maxspeed", "phys_pushscale", "sv_turbophysics",
}
# CS:S / Zombie:Reloaded settings with no effect in TF2: dropped quietly
SERVERCMD_INERT_PREFIXES = ("zr_", "zombie_", "ammo_")
SERVERCMD_INERT = {"mp_freezetime", "mp_buytime", "mp_startmoney", "sv_enablebunnyhopping", "mat_colorcorrection"}


# Entities whose "Command" input runs on clients, not the server console: left alone
CLIENTCMD_CLASSES = {"point_clientcommand", "point_broadcastclientcommand"}
# TF2 VScript hooks a ported CS:S map never has: inputs and keyvalues that run script code
SCRIPT_INPUTS = {"runscriptcode", "runscriptfile", "callscriptfunction", "callprivatescriptfunction"}
SCRIPT_KEYS = {"vscripts", "thinkfunction"}
CONTROL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f]")


def _sanitize_statement(stmt: str, allowed: set[str], report: PortReport) -> str | None:
    """Return the statement to keep (possibly rewritten), or None to drop it."""
    if CONTROL_CHARS_RE.search(stmt):
        # a newline would start a second, unchecked command in the engine's command buffer
        report.servercmd_blocked.append(repr(stmt))
        return None
    verb = stmt.split(None, 1)[0].lower() if stmt.split() else ""
    if not verb:
        return None
    if verb == "mp_roundtime":
        # CS:S round time is in minutes; Redline's roundtime_new takes seconds
        parts = stmt.split()
        try:
            secs = round(float(parts[1]) * 60)
        except (IndexError, ValueError):
            secs = 0
        if secs > 0:
            report.servercmd_translated += 1
            return f"roundtime_new {secs}"
        report.servercmd_inert += 1
        return None
    if verb in allowed:
        report.servercmd_kept += 1
        return stmt
    if verb.startswith(SERVERCMD_INERT_PREFIXES) or verb in SERVERCMD_INERT:
        report.servercmd_inert += 1
        return None
    report.servercmd_blocked.append(stmt)
    return None


def _sanitize_command_param(param: str, allowed: set[str], report: PortReport) -> str | None:
    """Sanitize a ';'-separated server command line; None when nothing safe is left."""
    kept = [r for st in param.split(";") if (r := _sanitize_statement(st.strip(), allowed, report))]
    return ";".join(kept) if kept else None


def sanitize_server_commands(entities: list[KVList], report: PortReport, extra_allowed: Iterable[str] = ()) -> None:
    """Every "Command" input is treated as server console input, however it is targeted (by name,
    classname, wildcard, !self...) and whether it is a static output or one built by AddOutput.
    Only inputs that unambiguously target a client-command entity by name/classname are skipped.
    VScript inputs and keyvalues are removed outright."""
    allowed = SERVERCMD_ALLOWED | {v.lower() for v in extra_allowed}
    client_targets = set(CLIENTCMD_CLASSES)
    for ent in entities:
        if get_kv(ent, "classname").lower() in CLIENTCMD_CLASSES and get_kv(ent, "targetname"):
            client_targets.add(get_kv(ent, "targetname").lower())
    server_names = {
        get_kv(ent, "targetname").lower()
        for ent in entities
        if get_kv(ent, "classname").lower() == "point_servercommand" and get_kv(ent, "targetname")
    }
    client_targets -= server_names  # a name shared with a point_servercommand also hits the server
    # If any AddOutput changes an entity's targetname or classname at runtime (e.g. a
    # point_servercommand taking a point_clientcommand's name, or the class name itself),
    # that name can no longer be assumed client-only.
    renamed_targets: set[str] = set()
    for ent in entities:
        for _, v in ent:
            sep = "\x1b" if "\x1b" in v else ","
            parts = v.split(sep, 4)
            if len(parts) >= 3 and parts[1].strip().lower() == "addoutput":
                _collect_addoutput_names(parts[2], renamed_targets)
    client_targets -= renamed_targets

    def is_client_target(target: str) -> bool:
        t = target.strip().lower()
        return "*" not in t and t in client_targets

    for ent in entities:
        new_kvs: KVList = []
        for k, v in ent:
            if k.lower() in SCRIPT_KEYS:
                report.servercmd_blocked.append(f"[vscript keyvalue] {k} {v}")
                continue
            sep = "\x1b" if "\x1b" in v else ","
            parts = v.split(sep, 4)
            if len(parts) >= 3:
                target, inp = parts[0], parts[1].strip().lower()
                if inp in SCRIPT_INPUTS:
                    report.servercmd_blocked.append(f"[vscript input] {target}:{parts[1]} {parts[2]}")
                    continue
                if inp == "command" and not is_client_target(target):
                    cleaned = _sanitize_command_param(parts[2], allowed, report)
                    if cleaned is None:
                        continue  # nothing safe left: drop the whole output
                    parts[2] = cleaned
                    v = sep.join(parts)
                elif inp == "addoutput":
                    cleaned = _sanitize_addoutput(parts[2], allowed, report, is_client_target)
                    if cleaned is None:
                        continue
                    parts[2] = cleaned
                    v = sep.join(parts)
            new_kvs.append((k, v))
        ent[:] = new_kvs


def _sanitize_addoutput(param: str, allowed: set[str], report: PortReport, is_client_target) -> str | None:
    """AddOutput "<output> target:input:param:delay:times" (or "<key> <value>") builds IO at runtime."""
    head, _, rest = param.strip().partition(" ")
    if head.lower() in SCRIPT_KEYS:
        report.servercmd_blocked.append(f"[vscript AddOutput] {param}")
        return None
    sub = rest.split(":", 4)
    if len(sub) < 3:
        return param  # a plain keyvalue change
    inp = sub[1].strip().lower()
    if inp in SCRIPT_INPUTS:
        report.servercmd_blocked.append(f"[vscript AddOutput] {param}")
        return None
    if inp == "addoutput":
        # The engine splits on ':' too, so a nested AddOutput's param has no ':' and can only set a
        # keyvalue ("gravity 0.25", "targetname winner"); check it for script keys like any other.
        return param if _sanitize_addoutput(sub[2], allowed, report, is_client_target) is not None else None
    if inp == "command" and not is_client_target(sub[0]):
        # sub[2] is exactly the command the engine would run
        cleaned = _sanitize_command_param(sub[2], allowed, report)
        if cleaned is None:
            return None
        sub[2] = cleaned
        return f"{head} {':'.join(sub)}"
    return param


def _collect_addoutput_names(param: str, out: set[str]) -> None:
    """Collect any targetname or classname written by an AddOutput (including a nested AddOutput)."""
    head, _, rest = param.strip().partition(" ")
    sub = rest.split(":", 4)
    if len(sub) < 3:
        if head.lower() in ("targetname", "classname") and rest.strip():
            out.add(rest.strip().lower())
        return
    if sub[1].strip().lower() == "addoutput":
        _collect_addoutput_names(sub[2], out)


def list_packed_cfgs(raw_pak: bytes) -> list[str]:
    if not raw_pak:
        return []
    try:
        with zipfile.ZipFile(io.BytesIO(raw_pak), "r") as zf:
            return [n for n in zf.namelist() if n.lower().endswith(".cfg")]
    except zipfile.BadZipFile:
        return []


def lift_origin(origin_str: str, z_lift: float) -> str:
    parts = origin_str.split()
    if len(parts) == 3 and z_lift != 0:
        try:
            x_s, y_s, z_s = parts
            x, y, z = float(x_s), float(y_s), float(z_s) + z_lift
            return f"{x:g} {y:g} {z:g}"
        except ValueError:
            pass
    return origin_str


def convert_win_io_value(
    val: str,
    map_param_names: set[str],
    round_end_names: set[str],
) -> tuple[str, str | None]:
    """Rewrites CS:S FireWinCondition / game_round_end outputs to TF2 game_round_win."""
    sep = "\x1b" if "\x1b" in val else ","
    parts = val.split(sep)
    if len(parts) < 5:
        return val, None

    target, inp, param, delay, *rest = parts
    times = sep.join(rest)
    t_low = target.strip().lower()
    i_low = inp.strip().lower()

    winner: str | None = None
    extra_delay = 0.0

    if t_low in map_param_names and i_low == "firewincondition":
        try:
            code = int(param.strip())
        except ValueError:
            code = -1
        if code in CSS_CT_WIN_CODES:
            winner = "blu"
        elif code in CSS_T_WIN_CODES:
            winner = "red"
        else:
            winner = "draw"
    elif t_low in round_end_names:
        if i_low == "endround_counterterroristswin":
            winner = "blu"
        elif i_low == "endround_terroristswin":
            winner = "red"
        elif i_low == "endround_draw":
            winner = "draw"

    if not winner:
        return val, None

    try:
        total_delay = max(0.0, float(delay.strip() or "0") + extra_delay)
        delay_out = f"{total_delay:g}"
    except ValueError:
        delay_out = delay

    new_target = f"rlze_win_{winner}"
    return sep.join([new_target, "RoundWin", "", delay_out, times]), winner


SETUP_BARRIER_RE = re.compile(r"(door|gate|puerta|verja|barrier|barrera|barricade|wall|train|tren|fence|cage|bridge|shutter|grate)", re.I)
SETUP_RELEASE_INPUTS = {"break", "open", "kill", "disable", "toggle", "unlock"}
ITEM_CARRIER_MODEL = "models/items/ammopack_medium.mdl"
ITEM_NAME_NOISE = {"wpn", "weapon", "item", "items", "gun", "pickup", "materia", "w"}


def pretty_item_name(tname: str) -> str:
    words = [w for w in re.split(r"[_\-\s]+", tname) if w]
    kept = [w for w in words if w.lower() not in ITEM_NAME_NOISE] or words
    return " ".join(w.capitalize() for w in kept)[:60] or tname


def build_item_entities(ent: KVList, tname: str, buttons: list[str], templated: bool) -> tuple[KVList, KVList, dict]:
    """Replaces a CS:S item weapon with a TF2 carrier prop + a pickup relay (see rlze_items.sp)."""
    carrier: KVList = [
        ("classname", "prop_dynamic"),
        ("targetname", tname),
        ("origin", get_kv(ent, "origin", "0 0 0")),
        ("angles", get_kv(ent, "angles", "0 0 0")),
        ("model", ITEM_CARRIER_MODEL),
        ("solid", "0"),
        ("DisableShadows", "1"),
        ("spawnflags", "0"),
    ]
    if parent := get_kv(ent, "parentname"):
        carrier.append(("parentname", parent))

    relay_name = f"{tname}_rlze_pickup"
    relay: KVList = [("classname", "logic_relay"), ("targetname", relay_name), ("spawnflags", "0")]
    for k, v in ent:
        if k.lower() == "onplayerpickup":
            sep = "\x1b" if "\x1b" in v else ","
            parts = v.split(sep)
            if parts and parts[0].strip().lower() == "!self":
                parts[0] = tname
            relay.append(("OnTrigger", sep.join(parts)))

    item = {
        "name": tname,
        "display": pretty_item_name(tname),
        "type": "ability" if buttons else "gun",
        "buttons": buttons,
        "relay": relay_name,
        "templated": templated,
        "classname": get_kv(ent, "classname"),
    }
    return carrier, relay, item


def rewrite_entities(
    entities: list[KVList],
    z_lift: float = 8.0,
    player_scale: float | None = 0.72,
    block_fall_damage: bool = False,
) -> tuple[list[KVList], PortReport]:
    report = PortReport()
    out: list[KVList] = []

    parented_to: dict[str, list[str]] = {}
    templated_names: set[str] = set()
    map_param_names: set[str] = {"info_map_parameters"}
    round_end_names: set[str] = {"game_round_end"}

    for ent in entities:
        cls = get_kv(ent, "classname").lower()
        tname = get_kv(ent, "targetname").lower()
        p = get_kv(ent, "parentname")
        if p:
            parented_to.setdefault(p.lower(), []).append(cls)
        if cls == "point_template":
            for k, v in ent:
                if k.lower().startswith("template") and v:
                    templated_names.add(v.lower())
        elif cls == "info_map_parameters" and tname:
            map_param_names.add(tname)
        elif cls == "game_round_end" and tname:
            round_end_names.add(tname)

    # Map items: buttons parented to an item weapon are that item's "use" triggers. Give unnamed ones a name.
    weapon_names = {get_kv(e, "targetname").lower() for e in entities
                    if get_kv(e, "classname").lower().startswith("weapon_") and get_kv(e, "targetname")}
    item_buttons: dict[str, list[str]] = {}
    unnamed_btn = 0
    for e in entities:
        if get_kv(e, "classname").lower() in ("func_button", "func_rot_button"):
            par = get_kv(e, "parentname").lower()
            if par and par in weapon_names:
                if not get_kv(e, "targetname"):
                    unnamed_btn += 1
                    set_kv(e, "targetname", f"rlze_ibtn_{unnamed_btn}")
                item_buttons.setdefault(par, []).append(get_kv(e, "targetname"))
    unnamed_items = 0

    repurposed_buyzone = False
    needed_win_ents: set[str] = set()

    for ent in entities:
        # Rewrite any CS:S round-end I/O outputs on this entity first
        for idx, (k, v) in enumerate(ent):
            if k.lower().startswith("on"):
                new_v, win_kind = convert_win_io_value(v, map_param_names, round_end_names)
                if win_kind:
                    ent[idx] = (k, new_v)
                    needed_win_ents.add(win_kind)
                    report.round_win_ios_ported += 1

        cls = get_kv(ent, "classname").lower()
        tname = get_kv(ent, "targetname")

        # 1. Spawns: CT -> BLU (3), T -> RED (2)
        if cls in ("info_player_counterterrorist", "info_player_terrorist"):
            team = "3" if cls == "info_player_counterterrorist" else "2"
            set_kv(ent, "classname", "info_player_teamspawn")
            set_kv(ent, "TeamNum", team)
            if origin := get_kv(ent, "origin"):
                set_kv(ent, "origin", lift_origin(origin, z_lift))
            if team == "3":
                report.blu_spawns += 1
            else:
                report.red_spawns += 1
            out.append(ent)
            continue

        # 2. Team Filters: filter_activator_team -> filter_activator_tfteam
        if cls == "filter_activator_team":
            ft = get_kv(ent, "filterteam")
            set_kv(ent, "classname", "filter_activator_tfteam")
            del_kv(ent, "filterteam")
            if ft in ("2", "3"):
                set_kv(ent, "TeamNum", ft)
            report.team_filters_ported += 1
            out.append(ent)
            continue

        # 3. Repurpose spawn func_buyzone (*N brush model) -> single-float SetModelScale trigger
        if cls == "func_buyzone" and player_scale and get_kv(ent, "model").startswith("*"):
            bmodel = get_kv(ent, "model")
            trig: KVList = [
                ("classname", "trigger_multiple"),
                ("model", bmodel),
                ("StartDisabled", "0"),
                ("spawnflags", "1"),
                ("wait", "1"),
                ("OnStartTouch", f"!activator,SetModelScale,{player_scale:g},0.1,-1"),
            ]
            if block_fall_damage:
                trig.append(("OnStartTouch", "!activator,SetDamageFilter,rlze_nofall_filter,0.1,-1"))
            out.append(trig)
            repurposed_buyzone = True
            report.scale_triggers_created += 1
            continue

        # 4. Materia / Special Weapon Detector vs Floor Clutter Stripper
        if cls.startswith("weapon_") or cls in ("item_assaultsuit", "item_kevlar", "item_defuser"):
            has_io = any(k.lower().startswith("on") for k, _ in ent)
            children = parented_to.get(tname.lower(), []) if tname else []
            is_templated = tname.lower() in templated_names if tname else False
            if tname or has_io or children or is_templated:
                report.materia_items.append({
                    "classname": cls,
                    "targetname": tname or "<unnamed>",
                    "children": ",".join(children) or "none",
                    "templated": str(is_templated),
                })
                # Translate into a TF2 map item (carrier prop + pickup relay) instead of deleting it
                if cls.startswith("weapon_") and get_kv(ent, "origin") and (tname or has_io):
                    if not tname:
                        unnamed_items += 1
                        tname = f"rlze_item_{unnamed_items}"
                    btns = item_buttons.get(tname.lower(), [])
                    carrier, relay, item = build_item_entities(ent, tname, btns, is_templated)
                    out.append(carrier)
                    out.append(relay)
                    report.items.append(item)
                    report.admin_buttons.extend(btns)  # keep mapbridge from glowing/pressing item buttons
            report.stripped_entities += 1
            continue

        # 5. Strip dead CS:S-only entities
        if cls in STRIP_CLASSNAMES:
            report.stripped_entities += 1
            continue

        # 6. Count finale Nuke trigger_hurts (high damage, disabled at start)
        if cls == "trigger_hurt":
            try:
                dmg = float(get_kv(ent, "damage", "0"))
            except ValueError:
                dmg = 0.0
            if dmg >= 5000 and get_kv(ent, "StartDisabled", "0") == "1":
                report.nuke_hurts_found += 1

        # 7. Scan Redline ZE MapProfile heuristics. Only clear admin-room names: words like "nuke",
        # "stage" or "level" also name real progression buttons (ze_italy_town's button_nuke ends the
        # map, ze_facility's stage1_* buttons open the way), and an ignored button can't be pressed.
        if cls in ("func_button", "func_rot_button") and tname:
            if ADMIN_BUTTON_RE.search(tname):
                report.admin_buttons.append(tname)

        if cls == "math_counter" and tname:
            if re.search(r"(boss|bahamut|sephiroth|hp|health|monster|dragon)", tname, re.I):
                report.boss_counters.append(tname)

        if cls in ("func_breakable", "func_physbox", "func_physbox_multiplayer") and tname:
            try:
                hp = int(get_kv(ent, "health", "0"))
            except ValueError:
                hp = 0
            if hp >= 5000 and re.search(r"(boss|hitbox|crystal|core|monster)", tname, re.I):
                report.boss_breakables.append(tname)

        if cls == "logic_auto":
            for k, v in ent:
                if not k.lower().startswith(("onmapspawn", "onnewgame")):
                    continue
                parts = re.split(r"[,\x1b]", v)
                if len(parts) < 4:
                    continue
                target, inp, _param, delay_str = parts[0], parts[1], parts[2], parts[3]
                try:
                    delay = float(delay_str)
                except ValueError:
                    continue
                # Zombie release / spawn teleport timers
                if re.search(r"(afk|spawn|tele|zombie)", v, re.I) and 10 <= delay <= 45:
                    report.setup_candidates.append((int(delay), f"{target} {inp}"))
                # Round-start barriers (train gates, doors, walls) that hold the zombies back
                if SETUP_BARRIER_RE.search(target) and inp.strip().lower() in SETUP_RELEASE_INPUTS and 10 <= delay <= 60:
                    report.setup_candidates.append((int(delay), f"{target} {inp}"))

        out.append(ent)

    # Setup time = when the last round-start barrier/zombie release fires (default 20s if none found)
    if report.setup_candidates:
        report.estimated_setup_time, report.setup_source = max(report.setup_candidates)

    # Inject global point-entity player scaler (works even with 0 func_buyzones & after teleports)
    if player_scale:
        out.append([
            ("classname", "logic_auto"),
            ("spawnflags", "1"),
            ("OnMapSpawn", f"player,SetModelScale,{player_scale:g},0.5,-1"),
        ])
        # NOTE: no repeating logic_timer here. Re-running SetModelScale every few seconds re-sizes the
        # hull mid-play (stuck players); rlze_core applies sm_rlze_player_scale (from the profile) once per spawn.

    if block_fall_damage:
        out.append([
            ("classname", "filter_damage_type"),
            ("targetname", "rlze_nofall_filter"),
            ("damagetype", "32"),
            ("Negated", "1"),
        ])
        out.append([
            ("classname", "logic_timer"),
            ("targetname", "rlze_nofall_timer"),
            ("UseRandomTime", "0"),
            ("RefireTime", "3"),
            ("StartDisabled", "0"),
            ("OnTimer", "player,SetDamageFilter,rlze_nofall_filter,0,-1"),
        ])

    # Inject TF2 game_round_win entities if the CS:S map fired round-end inputs
    team_map = {"blu": "3", "red": "2", "draw": "0"}
    for kind in sorted(needed_win_ents):
        out.append([
            ("classname", "game_round_win"),
            ("targetname", f"rlze_win_{kind}"),
            ("TeamNum", team_map[kind]),
            ("force_map_reset", "1"),
            ("switch_teams", "0"),
        ])

    return out, report


# ---------------------------------------------------------------------------
# 3. Asset Dependency Crawler & Lump 40 (PAKFILE) ZIP_STORED Packer
# ---------------------------------------------------------------------------

def parse_mdl_materials(mdl_bytes: bytes) -> list[str]:
    if len(mdl_bytes) < 220 or mdl_bytes[:4] != b"IDST":
        return []
    num_tex, tex_idx, num_cd, cd_idx = struct.unpack_from("<iiii", mdl_bytes, 204)
    tex_names: list[str] = []
    for i in range(max(0, min(num_tex, 128))):
        base = tex_idx + i * 64
        if base < 0 or base + 4 > len(mdl_bytes):
            break
        (name_ofs,) = struct.unpack_from("<i", mdl_bytes, base)
        s_pos = base + name_ofs
        if 0 <= s_pos < len(mdl_bytes):
            t = cstr(mdl_bytes[s_pos:])
            if t:
                tex_names.append(norm_asset_path(t))

    cd_dirs: list[str] = []
    for i in range(max(0, min(num_cd, 64))):
        ptr_pos = cd_idx + i * 4
        if ptr_pos < 0 or ptr_pos + 4 > len(mdl_bytes):
            break
        (str_ofs,) = struct.unpack_from("<i", mdl_bytes, ptr_pos)
        if 0 <= str_ofs < len(mdl_bytes):
            cd_dirs.append(norm_asset_path(cstr(mdl_bytes[str_ofs:])))

    candidates: list[str] = []
    for d in (cd_dirs or [""]):
        for t in tex_names:
            rel = f"{d.rstrip('/')}/{t}" if d else t
            p = f"materials/{rel.lstrip('/')}"
            if not p.endswith(".vmt"):
                p += ".vmt"
            candidates.append(norm_asset_path(p))
    return candidates


def tokenize_vmt(text: str) -> list[str]:
    """Split VMT text into strings, '{' and '}'. Quoted and bare words both become strings (quotes
    dropped); // comments and platform conditionals such as [$WIN32] are skipped."""
    tokens: list[str] = []
    for m in VMT_TOKEN_RE.finditer(text):
        if m.group(1) is not None:
            tokens.append(m.group(1))
        elif m.group(2):
            tokens.append(m.group(2))
        elif m.group(3):
            word = m.group(3)
            if word.startswith("[") and word.endswith("]"):
                continue
            tokens.append(word)
    return tokens


def parse_vmt_pairs(vmt_bytes: bytes) -> list[tuple[str, str]]:
    """Every key/value pair of a VMT, from any nesting depth (patch replace/insert blocks, shader
    fallback blocks, proxies). Keys are lower-cased. Tolerates sloppy VMTs instead of raising."""
    pairs: list[tuple[str, str]] = []
    pending: str | None = None
    for tok in tokenize_vmt(vmt_bytes.decode("latin1", errors="ignore")):
        if tok in ("{", "}"):
            pending = None        # a '{' opens the block named by the pending key; '}' closes one
        elif pending is None:
            pending = tok
        else:
            pairs.append((pending.lower(), tok))
            pending = None
    return pairs


def parse_vmt_dependencies(vmt_bytes: bytes) -> set[str]:
    deps: set[str] = set()
    for key, raw in parse_vmt_pairs(vmt_bytes):
        if key not in VMT_TEX_KEYS:
            continue
        val = norm_asset_path(raw)
        if not val or val.startswith(VMT_NONFILE_VALUES):
            continue
        if key == "include":
            deps.add(val if val.endswith(".vmt") else f"{val}.vmt")
        elif key in VMT_MATERIAL_KEYS:
            p = val if val.startswith("materials/") else f"materials/{val}"
            deps.add(p if p.endswith(".vmt") else f"{p}.vmt")
        else:
            p = val if val.startswith("materials/") else f"materials/{val}"
            if not p.endswith(".vtf"):
                p += ".vtf"
            deps.add(p)
    return deps


class AssetSource:
    def __init__(self, source_path: Path | None) -> None:
        self.root: Path | None = None
        self.pak = None
        self.vpk_index: dict[str, str] = {}
        if not source_path:
            return
        if source_path.is_file() and source_path.suffix.lower() == ".vpk":
            if vpk is None:
                raise RuntimeError("Install python 'vpk' package (`pip install vpk`) to read .vpk files.")
            self.pak = vpk.open(str(source_path))
            self.vpk_index = {norm_asset_path(p): p for p in self.pak}
        elif source_path.is_dir():
            self.root = source_path

    def read(self, rel_path: str) -> bytes | None:
        p = norm_asset_path(rel_path)
        if self.pak is not None:
            real = self.vpk_index.get(p)
            return self.pak[real].read() if real else None
        if self.root is not None:
            # A BSP names its own asset paths: "../" or a symlink must not reach outside the asset folder
            # (the file would be packed into the published map)
            root = self.root.resolve()
            fp = (root / p).resolve()
            if fp.is_relative_to(root) and fp.is_file():
                return fp.read_bytes()
        return None


class VpkSet:
    """Read-only lookup over several *_dir.vpk files (first match wins)."""

    def __init__(self, dir_vpks: list[Path]) -> None:
        self.paks = []
        self.index: dict[str, tuple[int, str]] = {}
        if vpk is None:
            return
        for f in dir_vpks:
            pak = vpk.open(str(f))
            n = len(self.paks)
            self.paks.append(pak)
            for p in pak:
                self.index.setdefault(norm_asset_path(p), (n, p))

    def __contains__(self, rel_path: str) -> bool:
        return norm_asset_path(rel_path) in self.index

    def read(self, rel_path: str) -> bytes | None:
        hit = self.index.get(norm_asset_path(rel_path))
        if not hit:
            return None
        try:
            return self.paks[hit[0]][hit[1]].read()
        except OSError:
            # Dedicated servers ship VPK indexes without every numbered archive
            return None


def load_shadow_sources(tf2_root: Path | None) -> tuple[VpkSet | None, VpkSet | None]:
    """TF2's own tf/ VPKs and the hl2/ VPKs CS:S also mounts. A name present in both with
    different content means TF2 would swap in its own version (e.g. TF2-styled concrete)."""
    if not tf2_root or vpk is None:
        return None, None
    tf = VpkSet(sorted((tf2_root / "tf").glob("*_dir.vpk")))
    hl2 = VpkSet(sorted((tf2_root / "hl2").glob("*_dir.vpk")))
    return tf, hl2


def collect_entity_assets(entities: list[KVList]) -> tuple[set[str], set[str], set[str]]:
    models, mats, sounds = set(), set(), set()
    sound_keys = {"message", "noise1", "noise2", "startclosesound", "closesound", "movesound", "stopsound"}
    for ent in entities:
        cls = get_kv(ent, "classname").lower()
        if m := get_kv(ent, "model"):
            if m.lower().endswith(".mdl"):
                models.add(norm_asset_path(m))
            elif m.lower().endswith((".vmt", ".spr")):
                # env_sprite "sprites/glow01.spr" is drawn with materials/sprites/glow01.vmt
                p = norm_asset_path(m)
                if p.endswith(".spr"):
                    p = p[:-4] + ".vmt"
                mats.add(p if p.startswith("materials/") else f"materials/{p}")
        for k, v in ent:
            kl = k.lower()
            vl = v.strip().lower()
            # Generic material / model references (decals, overlays, beams, smoke, shooters, sprites...)
            if kl in MATERIAL_KEYS and vl and not vl.startswith("!") and not vl.isdigit():
                mp = norm_asset_path(v)
                if not mp.startswith("materials/"):
                    mp = f"materials/{mp}"
                if mp.endswith(".spr"):
                    mp = mp[:-4]
                if not mp.endswith(".vmt"):
                    mp += ".vmt"
                mats.add(mp)
            elif vl.endswith(".mdl") and kl != "model":
                models.add(norm_asset_path(v))
            elif vl.endswith(".vmt") and kl != "model":
                mp = norm_asset_path(v)
                mats.add(mp if mp.startswith("materials/") else f"materials/{mp}")
            if k.lower() in sound_keys and v:
                clean = v.lstrip(SOUND_PREFIX_CHARS)
                if clean.lower().endswith((".wav", ".mp3")):
                    p = norm_asset_path(clean)
                    sounds.add(p if p.startswith("sound/") else f"sound/{p}")
            if cls in ("point_clientcommand", "point_servercommand") and "r_screenoverlay" in v.lower():
                om = re.search(r"r_screenoverlay\s+([^\s;\",]+)", v, re.I)
                if om and om.group(1).lower() not in ("0", "off", '""'):
                    ov = norm_asset_path(om.group(1))
                    if not ov.startswith("materials/"):
                        ov = f"materials/{ov}"
                    if not ov.endswith(".vmt"):
                        ov += ".vmt"
                    mats.add(ov)
        if cls in ("env_sky", "worldspawn"):
            if sky := get_kv(ent, "skyname"):
                for side in ("up", "dn", "lf", "rt", "ft", "bk"):
                    mats.add(norm_asset_path(f"materials/skybox/{sky}{side}.vmt"))
                    mats.add(norm_asset_path(f"materials/skybox/{sky}_hdr{side}.vmt"))
    return models, mats, sounds


CUBEMAP_FILE_RE = re.compile(r"(c-?\d+_-?\d+_-?\d+|cubemapdefault)(\.hdr)?\.vtf")


def rename_map_keyed_files(existing: dict[str, bytes], src_map: str, dst_map: str, report: PortReport) -> None:
    """The engine finds some pak files by the *current* map name, which is the ported <map>_tf2 name:
    maps/<map>_particles.txt, scripts/soundscapes_<map>.txt and the cubemaps in materials/maps/<map>/.
    Rename the first two. Copy the cubemap VTFs: the BSP's texdata and the patched VMTs' $envmap still
    point at the old folder, so the originals must stay. The old name is the input file name, or the
    name the map was compiled as (its materials/maps/<name>/ folder), which can differ (ze_nuke_v2 was
    compiled as ze_nuke_v1_2_2)."""
    dst = dst_map.lower()
    srcs = [src_map.lower()] if src_map else []
    for p in sorted(existing):
        parts = p.split("/")
        if len(parts) >= 4 and parts[0] == "materials" and parts[1] == "maps" and parts[2] not in srcs:
            srcs.append(parts[2])
    srcs = [s for s in srcs if s and s != dst]
    if not dst or not srcs:
        return
    for src in srcs:
        for old, new in ((f"maps/{src}_particles.txt", f"maps/{dst}_particles.txt"),
                         (f"scripts/soundscapes_{src}.txt", f"scripts/soundscapes_{dst}.txt")):
            if old in existing and new not in existing:
                existing[new] = existing.pop(old)
                report.renamed_map_files += 1
    new_dir = f"materials/maps/{dst}/"
    for src in srcs:
        old_dir = f"materials/maps/{src}/"
        for p in sorted(existing):
            if p.startswith(old_dir) and CUBEMAP_FILE_RE.fullmatch(p[len(old_dir):]):
                new = new_dir + p[len(old_dir):]
                if new not in existing:
                    existing[new] = existing[p]
                    report.renamed_map_files += 1


MAX_PAK_ENTRY_BYTES = 64 * 1024 * 1024
MAX_PAK_TOTAL_BYTES = 512 * 1024 * 1024


def _read_pak_entry_bounded(
    zf: zipfile.ZipFile,
    info: zipfile.ZipInfo,
    entry_limit: int = MAX_PAK_ENTRY_BYTES,
    remaining: int = MAX_PAK_TOTAL_BYTES,
) -> bytes:
    limit = min(entry_limit, remaining)
    if limit < 0:
        raise ValueError(f"PAK archive exceeds maximum total uncompressed size ({MAX_PAK_TOTAL_BYTES} bytes)")
    with zf.open(info, "r") as stream:
        data = stream.read(limit + 1)
    if len(data) > limit:
        if limit == remaining and remaining < entry_limit:
            raise ValueError(f"PAK archive exceeds maximum total uncompressed size ({MAX_PAK_TOTAL_BYTES} bytes)")
        raise ValueError(f"PAK entry {info.filename!r} exceeds maximum uncompressed size ({entry_limit} bytes)")
    return data


def pack_missing_assets(
    bsp: BSPFile,
    entities: list[KVList],
    css_assets: AssetSource,
    report: PortReport,
    tf_vpks: VpkSet | None = None,
    hl2_vpks: VpkSet | None = None,
    src_map: str = "",
    dst_map: str = "",
) -> None:
    existing: dict[str, bytes] = {}
    raw_pak = bsp.lumps[LUMP_PAKFILE].data
    if raw_pak:
        total_read = 0
        with zipfile.ZipFile(io.BytesIO(raw_pak), "r") as zf:
            for info in zf.infolist():
                if not info.is_dir():
                    data = _read_pak_entry_bounded(
                        zf, info, MAX_PAK_ENTRY_BYTES, MAX_PAK_TOTAL_BYTES - total_read
                    )
                    total_read += len(data)
                    existing[norm_asset_path(info.filename)] = data

    for p, data in list(existing.items()):
        if p.startswith("materials/maps/") and p.endswith(".vtf") and not p.endswith(".hdr.vtf"):
            hdr_p = p[:-4] + ".hdr.vtf"
            if hdr_p not in existing:
                existing[hdr_p] = data
                report.hdr_cubemap_aliases += 1

    ent_models, ent_mats, ent_sounds = collect_entity_assets(entities)
    all_models = bsp.extract_sprp_models() | ent_models
    vmt_queue = list(bsp.extract_brush_materials() | ent_mats)
    visited_vmts: set[str] = set()

    def ensure_packed(rel_path: str) -> bytes | None:
        p = norm_asset_path(rel_path)
        if p in existing:
            return existing[p]
        blob = css_assets.read(p)
        if blob is not None:
            existing[p] = blob
            report.packed_files += 1
            return blob
        if hl2_vpks is None:
            return None
        # CS:S would load this from hl2/. If TF2's tf/ has a different file of the same name,
        # pack the HL2 one so the map keeps its CS:S look; otherwise hand back the HL2 bytes so
        # a material's textures still get checked.
        hl2_blob = hl2_vpks.read(p)
        if hl2_blob is None:
            return None
        if tf_vpks is not None and p in tf_vpks and not p.startswith("materials/tools/"):
            if tf_vpks.read(p) != hl2_blob:
                existing[p] = hl2_blob
                report.unshadowed_files += 1
        return hl2_blob

    for mdl in all_models:
        mdl_bytes = ensure_packed(mdl)
        stem = mdl[:-4]
        for ext in (".vvd", ".dx90.vtx", ".dx80.vtx", ".sw.vtx", ".phy"):
            ensure_packed(stem + ext)
        if mdl_bytes:
            vmt_queue.extend(parse_mdl_materials(mdl_bytes))

    while vmt_queue:
        vmt_path = norm_asset_path(vmt_queue.pop())
        if vmt_path in visited_vmts:
            continue
        visited_vmts.add(vmt_path)
        vmt_bytes = ensure_packed(vmt_path)
        if not vmt_bytes:
            continue
        for dep in parse_vmt_dependencies(vmt_bytes):
            if dep.endswith(".vmt"):
                vmt_queue.append(dep)
            else:
                ensure_packed(dep)

    for snd in ent_sounds:
        ensure_packed(snd)

    rename_map_keyed_files(existing, src_map, dst_map, report)

    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_STORED) as zf:
        for fname in sorted(existing.keys()):
            zf.writestr(fname, existing[fname])
    bsp.lumps[LUMP_PAKFILE].data = buf.getvalue()
    bsp.lumps[LUMP_PAKFILE].fourcc = b"\x00\x00\x00\x00"


# ---------------------------------------------------------------------------
# 4. Redline ZE MapProfile (.cfg) Generator
# ---------------------------------------------------------------------------

def generate_map_profile(map_name: str, report: PortReport, player_scale: float | None) -> str:
    # rlze_mapbridge reads these with KeyValues.GetString(), so they must be flat comma-separated
    # strings ("key" "a,b,c"), not nested sub-blocks. The plugin buffer is PROFILE_CSV_LEN (1024)
    # chars: drop whole trailing names rather than emit a truncated one.
    csv_limit = 1000

    def csv_line(title: str, items: Iterable[str]) -> str:
        names = sorted({n.strip().lower() for n in items if n and n.strip()})
        out: list[str] = []
        size = 0
        for n in names:
            if size + len(n) + 1 > csv_limit:
                print(f"    [!] {title}: list too long for plugin buffer, dropped '{n}' and later entries")
                break
            out.append(n)
            size += len(n) + 1
        return f'    "{title}"    "{",".join(out)}"'

    tier = "Tier 2 (Map Items - needs rlze_items.smx)" if report.materia_items else "Tier 1 (no map items)"
    # sm_rlze_setup_time is clamped to 3..30 by rlze_core; write what will really be used
    setup_time = min(max(int(round(float(report.estimated_setup_time))), 3), 30)

    def items_block() -> str:
        if not report.items:
            return ""
        lines = ['    "items"', "    {"]
        for it in report.items:
            btn_csv = ",".join(it["buttons"])
            lines += [
                f'        "{it["name"]}"',
                "        {",
                f'            "display"       "{it["display"]}"',
                f'            "type"          "{it["type"]}"',
                f'            "buttons"       "{btn_csv}"',
                f'            "pickup_relay"  "{it["relay"]}"',
                f'            "templated"     "{1 if it["templated"] else 0}"',
                "        }",
            ]
        lines += ["    }", ""]
        return "\n".join(lines) + "\n"

    # Player scale is the same on every map (sm_rlze_player_scale in rlze_core), never per profile
    scale_line = ""
    return (
        f"// Auto-generated by css2tf2_porter.py for {map_name}\n"
        f"// Hand edits are lost if the map is ported again. Check with: python3 tools/validate_profiles.py\n"
        f"// Classification: {tier}\n"
        f'"MapProfile"\n'
        f"{{\n"
        f'    "stage_autowin"    "1"\n\n'
        f'{csv_line("ignore_buttons", report.admin_buttons)}\n'
        f'{csv_line("boss_counters", report.boss_counters)}\n'
        f'{csv_line("boss_breakables", report.boss_breakables)}\n\n'
        f'{items_block()}'
        f'    "convars"\n'
        f"    {{\n"
        f"{scale_line}"
        f'        "sm_rlze_setup_time"    "{setup_time}"\n'
        f'        "sm_rlze_ladders"       "1"\n'
        f"    }}\n"
        f"}}\n"
    )


def main() -> None:
    ap = argparse.ArgumentParser(description="Binary CS:S -> TF2 ZE (.bsp) Map Porter for Redline ZE")
    ap.add_argument("input_bsp", type=Path, help="Input CS:S ze_*.bsp")
    ap.add_argument("-o", "--output-bsp", type=Path, help="Output TF2 .bsp (default: <map>_tf2.bsp)")
    ap.add_argument("--css-assets", type=Path, help="Path to cstrike_pak_dir.vpk or extracted cstrike/ folder")
    ap.add_argument("--cfg-out", type=Path, help="Output directory for Redline ZE <map>.cfg")
    ap.add_argument("--scale", type=float, default=0.72, help="Player model/hull scale (default: 0.72, 0 to disable)")
    ap.add_argument("--z-lift", type=float, default=8.0, help="Spawn Z-axis lift in Hammer Units (default: 8.0)")
    ap.add_argument("--no-fall-dmg", action="store_true", help="Block fall damage map-wide via filter_damage_type")
    ap.add_argument("--tf2-root", type=Path, help="TF2 server root (contains tf/ and hl2/): pack HL2 assets that TF2 overrides with its own version")
    ap.add_argument("--allow-servercmd", action="append", default=[], metavar="VERB",
                    help="Keep point_servercommand statements starting with VERB (repeatable). Review them first!")
    args = ap.parse_args()

    out_bsp = args.output_bsp or args.input_bsp.with_name(f"{args.input_bsp.stem}_tf2.bsp")
    scale = args.scale if args.scale and args.scale > 0 else None

    print(f"[*] Loading {args.input_bsp.name}...")
    bsp = BSPFile(args.input_bsp)
    print(f"    BSP Version: v{bsp.version} | Map Revision: {bsp.map_revision}")

    raw_ents = bsp.read_lump_uncompressed(LUMP_ENTITIES)
    entities = parse_entities(raw_ents)
    entities, report = rewrite_entities(
        entities,
        z_lift=args.z_lift,
        player_scale=scale,
        block_fall_damage=args.no_fall_dmg,
    )
    sanitize_server_commands(entities, report, args.allow_servercmd)
    report.packed_cfgs = list_packed_cfgs(bsp.lumps[LUMP_PAKFILE].data)
    bsp.lumps[LUMP_ENTITIES].data = serialize_entities(entities)

    css_source = AssetSource(args.css_assets)
    tf_vpks, hl2_vpks = load_shadow_sources(args.tf2_root)
    pack_missing_assets(bsp, entities, css_source, report, tf_vpks, hl2_vpks,
                        src_map=args.input_bsp.stem, dst_map=out_bsp.stem)

    bsp.save(out_bsp)
    cfg_dir = args.cfg_out or out_bsp.parent
    cfg_dir.mkdir(parents=True, exist_ok=True)
    cfg_path = cfg_dir / f"{out_bsp.stem}.cfg"
    cfg_path.write_text(generate_map_profile(out_bsp.stem, report, scale), encoding="utf-8")

    tier_label = "TIER 2 (Materia / Weapon Logic Detected)" if report.materia_items else "TIER 1 (Pure Run / Hold / Boss)"
    print(f"\n[+] Port Complete -> {out_bsp}")
    print(f"    Classification        : {tier_label}")
    print(f"    Spawns (BLU / RED)    : {report.blu_spawns} / {report.red_spawns}")
    print(f"    Team Filters Ported   : {report.team_filters_ported}")
    print(f"    Round-Win I/Os Ported : {report.round_win_ios_ported} (Finale Nuke Hurts: {report.nuke_hurts_found})")
    print(f"    Player Scale Active   : {scale or 1.0} (logic_timer + {report.scale_triggers_created} spawn zones)")
    print(f"    Stripped CS:S Ents    : {report.stripped_entities}")
    print(f"    Packed CS:S Assets    : {report.packed_files} (+{report.hdr_cubemap_aliases} HDR cubemap aliases)")
    print(f"    HL2 Assets Kept       : {report.unshadowed_files} (TF2 has a different file of the same name)")
    print(f"    Map-Named Pak Files   : {report.renamed_map_files} renamed/copied to {out_bsp.stem}")
    print(f"    Redline MapProfile    : {cfg_path}")

    print(f"    Setup Time Estimate   : {report.estimated_setup_time}s (from: {report.setup_source})")
    print(f"    Server Commands       : {report.servercmd_kept} kept, {report.servercmd_translated} mp_roundtime -> roundtime_new, "
          f"{report.servercmd_inert} CS:S-only dropped, {len(report.servercmd_blocked)} BLOCKED")

    if report.servercmd_blocked:
        print()
        print("[!] point_servercommand statements REMOVED (not on the allowlist) - review before re-allowing:")
        for stmt in sorted(set(report.servercmd_blocked)):
            print(f"    - {stmt}")
    if report.packed_cfgs:
        print()
        print("[!] Map packs its own .cfg files (anything that execs them runs them as server config):")
        for name in report.packed_cfgs:
            print(f"    - {name}")

    if report.items:
        n_ab =sum(1 for i in report.items if i["type"] == "ability")
        n_tpl = sum(1 for i in report.items if i["templated"])
        print(f"    Map Items Translated  : {len(report.items)} ({n_ab} ability, {len(report.items) - n_ab} gun-only, {n_tpl} templated/unsupported)")

    if report.materia_items:
        print("\n[!] Special Weapon / Materia Entities Detected:")
        for item in report.materia_items:
            print(
                f"    - {item['classname']} ('{item['targetname']}') "
                f"| children={item['children']} | templated={item['templated']}"
            )


if __name__ == "__main__":
    main()
