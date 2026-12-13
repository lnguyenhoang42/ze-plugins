#!/usr/bin/env python3
"""bsp_extract.py - read-only fact collector for the Redline ZE map audit.

Runs where the BSPs and the TF2 VPKs live (the VPS) and prints one JSON object per map on stdout.
It never writes a file. Usually piped over ssh by tools/audit/run_audit.sh:

    ssh tf2-vps '~/redline-ze/.venv/bin/python - --tools ~/redline-ze/tools --tf2 ~/tf2server \
        --css-vpk ~/css_assets/cstrike/cstrike_pak_dir.vpk --fastdl /var/www/html/tf \
        ~/tf2server/tf/maps/ze_x_tf2.bsp=~/raw_css_maps/ze_x.bsp ...' < tools/audit/bsp_extract.py

It reuses css2tf2_porter's BSP / entity / VMT / MDL readers (same as tools/audit_missing.py) and adds what
audit_missing.py does not cover: .vvd/.vtx/.phy, sounds, soundscripts, soundscapes, particles, skybox
HDR/LDR pairs, extra VMT keys ($envmap, $selfillummask, $bottommaterial ...), shaders, $surfaceprop,
lighting/cubemap lumps, static prop solidity, map-name-keyed pak files and FastDL .bz2 freshness.
"""
import argparse, bz2, hashlib, io, json, lzma, os, re, struct, sys, zipfile
from pathlib import Path

ap = argparse.ArgumentParser()
ap.add_argument("--tools", required=True, type=Path, help="repo tools/ dir (for css2tf2_porter)")
ap.add_argument("--tf2", required=True, type=Path, help="tf2server root (contains tf/ and hl2/)")
ap.add_argument("--css-vpk", type=Path)
ap.add_argument("--fastdl", type=Path, help="FastDL web root for tf/ (contains maps/*.bsp.bz2)")
ap.add_argument("--no-bz2-hash", action="store_true", help="skip decompressing .bz2 files")
ap.add_argument("maps", nargs="+", help="ported.bsp[=original_css.bsp]")
A = ap.parse_args()

sys.path.insert(0, str(A.tools.expanduser()))
import css2tf2_porter as P  # noqa: E402
import vpk  # noqa: E402

norm = P.norm_asset_path
TF2 = A.tf2.expanduser()

VMT_KEYS_TEX = P.VMT_TEX_KEYS - {"include"} | {
    "$envmap", "$selfillummask", "$dudvmap", "$texture2", "$iris", "$ambientoccltexture",
    "$corneatexture", "$phongwarptexture", "$tintmasktexture", "$flowmap", "$normalmap2",
    "$detail2", "$blendmodulatetexture2", "$selfillumtexture", "$emissiveblendtexture",
    "$emissiveblendbasetexture", "$emissiveblendflowtexture", "$fleshinteriortexture",
    "$fleshbordertexture1d", "$fleshnormaltexture", "$fleshsubsurfacetexture", "$fleshcubetexture",
    "$sheenmap", "$sheenmapmask", "$compress", "$stretch", "$basetexturetransform_tex",
}
VMT_KEYS_VMT = {"include", "$bottommaterial", "$underwateroverlay", "$crackmaterial"}  # $fallbackmaterial is DX7-only
NONTEX_VALUES = ("env_cubemap", "_rt_")

# ---------------------------------------------------------------- content index
def vpk_index(dirs):
    idx, paks = {}, []
    for d in dirs:
        for f in sorted(d.glob("*_dir.vpk")):
            try:
                pak = vpk.open(str(f))
            except Exception as e:  # pragma: no cover
                print(json.dumps({"warn": f"vpk open failed {f.name}: {e}"}), file=sys.stderr)
                continue
            n = len(paks)
            paks.append(pak)
            for p in pak:
                idx.setdefault(norm(p), (n, p))
    return idx, paks


TF_IDX, TF_PAKS = vpk_index([TF2 / "tf"])
HL2_IDX, HL2_PAKS = vpk_index([TF2 / "hl2"])
CSS_IDX = set()
if A.css_vpk:
    CSS_IDX = {norm(p) for p in vpk.open(str(A.css_vpk.expanduser()))}

LOOSE = set()
for root in [TF2 / "tf"]:
    for sub in ("materials", "models", "sound", "particles", "scripts"):
        base = root / sub
        if base.is_dir():
            for dp, _, fns in os.walk(base):
                for fn in fns:
                    LOOSE.add(norm(os.path.relpath(os.path.join(dp, fn), root)))
custom = TF2 / "tf" / "custom"
if custom.is_dir():
    for c in custom.iterdir():
        if c.is_dir():
            for dp, _, fns in os.walk(c):
                for fn in fns:
                    LOOSE.add(norm(os.path.relpath(os.path.join(dp, fn), c)))


def vpk_read(idx, paks, p):
    hit = idx.get(norm(p))
    if not hit:
        return None
    try:
        return paks[hit[0]][hit[1]].read()
    except Exception:
        return None


# Soundscript and particle names from stock content (best effort: a dedicated server may lack archives)
def collect_soundscript_names():
    names, ok = set(), False
    for p in list(TF_IDX) + list(HL2_IDX):
        if p.startswith("scripts/") and (p.startswith("scripts/game_sounds") or p.startswith("scripts/level_sounds")) and p.endswith(".txt"):
            data = vpk_read(TF_IDX, TF_PAKS, p) or vpk_read(HL2_IDX, HL2_PAKS, p)
            if data:
                ok = True
                names |= parse_soundscript_names(data)
    return names, ok


SS_NAME_RE = re.compile(r'^\s*"([^"\s{}]+)"\s*(?://[^\n]*)?\n\s*\{', re.M)


def parse_soundscript_names(data):
    txt = data.decode("latin1", "ignore")
    return {m.group(1).lower() for m in SS_NAME_RE.finditer(txt)}


def collect_soundscape_names():
    names, ok = set(), False
    for p in list(TF_IDX) + list(HL2_IDX):
        if p.startswith("scripts/soundscapes") and p.endswith(".txt"):
            data = vpk_read(TF_IDX, TF_PAKS, p) or vpk_read(HL2_IDX, HL2_PAKS, p)
            if data:
                ok = True
                names |= parse_soundscript_names(data)
    return names, ok


def collect_particle_blobs():
    blobs, ok = [], False
    for p in TF_IDX:
        if p.startswith("particles/") and p.endswith(".pcf"):
            data = vpk_read(TF_IDX, TF_PAKS, p)
            if data:
                ok = True
                blobs.append(data.lower())
    return blobs, ok


SS_NAMES, SS_OK = collect_soundscript_names()
SCAPE_NAMES, SCAPE_OK = collect_soundscape_names()
PCF_BLOBS, PCF_OK = collect_particle_blobs()

VALID_SHADERS = {s.lower() for s in (
    "LightmappedGeneric VertexLitGeneric UnlitGeneric WorldVertexTransition Water Refract Sprite SpriteCard "
    "Sky Cable Modulate DecalModulate Patch UnlitTwoTexture LightmappedTwoTexture WorldTwoTextureBlend "
    "Eyes EyeRefract Teeth MonitorScreen Wireframe WireFrame Shadow ShadowBuild ShatteredGlass Decal "
    "Lightmapped_4WayBlend VertexLitGeneric_DX6 LightmappedGeneric_DX9 VertexLitGeneric_DX9 "
    "UnlitGeneric_DX9 Water_DX9_HDR Refract_DX90 Core Character SplineRope ParticleSphere "
    "Subrect Black Volumetricfog DepthWrite Infected Engine_Post Screenspace_General WorldGGX "
    "LightmappedReflective UnlitGeneric_DX8 Sky_HDR_DX9 Sky_DX9 SDK_LightmappedGeneric Cloud "
    "AfterShock Teeth_DX9 JellyFish TreeLeaf Writez WriteStencil Hsv Hsl BlurFilterX BlurFilterY "
    "Downsample Downsample_nohdr Bloom Bloomadd Colorcorrection Volumeclouds Introscreenspaceeffect "
    "Portal PortalRefract Weapondecal Customweapon Lightmappedgeneric_decal"
).split()}

# ---------------------------------------------------------------- helpers
def where(p, pak):
    p = norm(p)
    if p in pak:
        return "pak"
    if p in TF_IDX:
        return "tf"
    if p in HL2_IDX:
        return "hl2"
    if p in LOOSE:
        return "loose"
    return None


def read_asset(p, pakzip, pakmap):
    p = norm(p)
    if p in pakmap:
        return pakzip.read(pakmap[p])
    return None


def vmt_text(b):
    return re.sub(r"//[^\n]*", "", b.decode("latin1", "ignore"))


KV_RE = re.compile(r'"?(\$?[A-Za-z0-9_]+)"?\s+"([^"]*)"|"?(\$[A-Za-z0-9_]+)"?\s+([^\s"{}]+)')


def parse_vmt(b):
    t = vmt_text(b).strip()
    m = re.match(r'"?([A-Za-z0-9_]+)"?', t)
    shader = m.group(1) if m else ""
    keys = {}
    for mm in KV_RE.finditer(t):
        k = (mm.group(1) or mm.group(3) or "").lower()
        v = mm.group(2) if mm.group(1) else mm.group(4)
        if k and v is not None:
            keys.setdefault(k, v)
    return shader, keys


def tex_path(v):
    v = norm(v)
    if v.endswith(".vtf"):
        v = v[:-4]
    if not v.startswith("materials/"):
        v = "materials/" + v
    return v + ".vtf"


def vmt_path(v):
    v = norm(v)
    if not v.startswith("materials/"):
        v = "materials/" + v
    if not v.endswith(".vmt"):
        v += ".vmt"
    return v


def mat_from_model_key(m):
    p = norm(m)
    if p.endswith(".spr"):
        p = p[:-4]
    if not p.startswith("materials/"):
        p = "materials/" + p
    if not p.endswith(".vmt"):
        p += ".vmt"
    return p


def static_props(bsp):
    """-> (version, [model], [(model_idx, solid)])"""
    raw = bsp.lumps[P.LUMP_GAME_LUMP].data
    if len(raw) < 4:
        return None, [], []
    base = bsp.lumps[P.LUMP_GAME_LUMP].fileofs
    (count,) = struct.unpack_from("<i", raw, 0)
    ents = []
    pos = 4
    for _ in range(count):
        gid, flags, ver, ofs, ln = struct.unpack_from("<iHHii", raw, pos)
        ents.append((gid, flags, ver, ofs, ln))
        pos += 16
    for i, (gid, flags, ver, ofs, ln) in enumerate(ents):
        if gid != P.GAMELUMP_SPRP or ofs <= 0:
            continue
        rel = ofs - base
        if flags & 1:
            nxt = len(raw) + base
            for e in ents[i + 1:]:
                if e[3] > ofs:
                    nxt = e[3]
                    break
            sp, _ = P.maybe_decompress_valve_lzma(raw[rel:nxt - base])
        else:
            sp = raw[rel:rel + ln]
        (nd,) = struct.unpack_from("<i", sp, 0)
        names = [norm(P.cstr(sp[4 + j * 128:4 + (j + 1) * 128])) for j in range(nd)]
        p2 = 4 + nd * 128
        (nl,) = struct.unpack_from("<i", sp, p2)
        p2 += 4 + nl * 2
        (np_,) = struct.unpack_from("<i", sp, p2)
        p2 += 4
        props = []
        if np_ > 0:
            size = (len(sp) - p2) // np_
            for j in range(np_):
                b = p2 + j * size
                ptype = struct.unpack_from("<H", sp, b + 24)[0]
                solid = sp[b + 30]
                skin = struct.unpack_from("<i", sp, b + 32)[0] if size >= 36 else 0
                props.append((ptype, solid, skin))
        return ver, names, props
    return None, [], []


def used_textures(mdl, skins):
    """Texture basenames (no ext, lowercase) the given skin families use; None if the header can't be read."""
    try:
        num_tex, tex_idx = struct.unpack_from("<ii", mdl, 204)
        nref, nfam, sidx = struct.unpack_from("<iii", mdl, 220)
        names = []
        for i in range(num_tex):
            base = tex_idx + i * 64
            (ofs,) = struct.unpack_from("<i", mdl, base)
            names.append(norm(P.cstr(mdl[base + ofs:])).rsplit("/", 1)[-1])
        # columns of the skin table that meshes actually use (studiomdl pads every family to all textures)
        cols = set()
        nbp, bpi = struct.unpack_from("<ii", mdl, 232)
        for bp in range(nbp):
            bpo = bpi + bp * 16
            _, nmodels, _, mi = struct.unpack_from("<iiii", mdl, bpo)
            for mm in range(nmodels):
                mo = bpo + mi + mm * 148
                nmesh, meshi = struct.unpack_from("<ii", mdl, mo + 72)
                for k in range(nmesh):
                    (mat,) = struct.unpack_from("<i", mdl, mo + meshi + k * 116)
                    cols.add(mat)
        out = set()
        for sk in skins:
            fam = sk if 0 <= sk < nfam else 0
            for r in (sorted(cols) if cols else range(nref)):
                if r >= nref:
                    continue
                (ti,) = struct.unpack_from("<h", mdl, sidx + (fam * nref + r) * 2)
                if 0 <= ti < len(names):
                    out.add(names[ti])
        return out
    except Exception:
        return None


LUMP_LIGHTING, LUMP_WORLDLIGHTS, LUMP_CUBEMAPS, LUMP_OVERLAYS, LUMP_LIGHTING_HDR, LUMP_WORLDLIGHTS_HDR = 8, 15, 42, 45, 53, 54

SOUND_KEYS = {"message", "noise1", "noise2", "startclosesound", "closesound", "movesound", "stopsound",
              "startsound", "locked_sound", "unlocked_sound", "sound", "breaksound", "movesoundmaxpitch"}


def sound_refs(ents):
    """-> list of (value, entity_desc, key) for sound references."""
    out = []
    for i, e in enumerate(ents):
        cls = P.get_kv(e, "classname").lower()
        tn = P.get_kv(e, "targetname")
        desc = f"{cls}#{i}" + (f" '{tn}'" if tn else "") + (f" hammerid {P.get_kv(e, 'hammerid')}" if P.get_kv(e, 'hammerid') else "")
        for k, v in e:
            kl = k.lower()
            if not v:
                continue
            if kl == "message" and cls != "ambient_generic":
                continue
            if kl in SOUND_KEYS and not v.strip().isdigit():
                out.append((v.strip(), desc, k))
            if kl.startswith("on") or kl == "command":
                for mm in re.finditer(r"\b(?:play|playgamesound|playvol)\s+\"?([^\s;\",\x1b]+)", v, re.I):
                    out.append((mm.group(1), desc, k))
    return out


def resolve_sound(v, pak):
    raw = v.lstrip(P.SOUND_PREFIX_CHARS).strip()
    if not raw:
        return None, None
    low = raw.lower()
    if low.endswith((".wav", ".mp3", ".ogg")):
        p = norm(raw)
        if not p.startswith("sound/"):
            p = "sound/" + p
        return p, where(p, pak)
    # soundscript entry
    if "." in raw or "_" in raw:
        name = low
        if name in SS_NAMES or name in PAK_SS:
            return "soundscript:" + raw, "soundscript"
        return "soundscript:" + raw, (None if SS_OK else "unresolved")
    return None, None


PAK_SS = set()


def main():
    for spec in A.maps:
        ported, _, orig = spec.partition("=")
        ported = Path(ported).expanduser()
        name = ported.stem
        out = {"map": name, "bsp": str(ported.name)}
        try:
            bsp = P.BSPFile(ported)
        except Exception as e:
            out["fatal"] = f"BSP parse failed: {e}"
            print(json.dumps(out), flush=True)
            continue
        out["bsp_size"] = ported.stat().st_size
        out["bsp_mtime"] = ported.stat().st_mtime
        out["bsp_version"] = bsp.version
        out["map_revision"] = bsp.map_revision
        out["lump_sizes"] = {i: l.filelen for i, l in enumerate(bsp.lumps) if l.filelen}
        try:
            ents = P.parse_entities(bsp.read_lump_uncompressed(P.LUMP_ENTITIES))
        except Exception as e:
            out["fatal"] = f"entity lump parse failed: {e}"
            print(json.dumps(out), flush=True)
            continue
        out["entities"] = ents
        out["lighting"] = {
            "ldr": len(bsp.read_lump_uncompressed(LUMP_LIGHTING)),
            "hdr": len(bsp.read_lump_uncompressed(LUMP_LIGHTING_HDR)),
            "worldlights_ldr": len(bsp.read_lump_uncompressed(LUMP_WORLDLIGHTS)) // 88,
            "worldlights_hdr": len(bsp.read_lump_uncompressed(LUMP_WORLDLIGHTS_HDR)) // 88,
            "cubemaps": len(bsp.read_lump_uncompressed(LUMP_CUBEMAPS)) // 16,
            "overlays": len(bsp.read_lump_uncompressed(LUMP_OVERLAYS)) // 352,
        }
        # pakfile
        pakzip, pakmap = None, {}
        try:
            pakzip = zipfile.ZipFile(io.BytesIO(bsp.read_lump_uncompressed(P.LUMP_PAKFILE)))
            for info in pakzip.infolist():
                if not info.is_dir():
                    pakmap[norm(info.filename)] = info.filename
        except Exception as e:
            out["pak_error"] = str(e)
        out["pak_count"] = len(pakmap)
        out["pak_bytes"] = bsp.lumps[P.LUMP_PAKFILE].filelen
        out["pak_dirs"] = sorted({"/".join(p.split("/")[:3]) for p in pakmap if p.startswith("materials/maps/")})
        out["pak_named"] = sorted(p for p in pakmap if re.match(r"(scripts/soundscapes_|maps/.*_(particles|level_sounds)\.txt|maps/.*\.nav|scripts/.*\.txt|particles/)", p))
        global PAK_SS
        PAK_SS = set()
        pak_scapes = set()
        for p in pakmap:
            if p.endswith(".txt") and p.startswith("scripts/"):
                data = pakzip.read(pakmap[p])
                if "soundscape" in p:
                    pak_scapes |= parse_soundscript_names(data)
                else:
                    PAK_SS |= parse_soundscript_names(data)
        pak_pcf = [pakzip.read(pakmap[p]).lower() for p in pakmap if p.endswith(".pcf")]

        missing = []  # dicts: kind, asset, ref, css(bool), note

        def miss(kind, asset, ref, note=""):
            missing.append({"kind": kind, "asset": asset, "ref": ref, "in_css": norm(asset) in CSS_IDX, "note": note})

        # ---- materials
        brush_mats = sorted(bsp.extract_brush_materials())
        out["texdata_count"] = len(brush_mats)
        out["texdata_ladder"] = sorted(m for m in brush_mats if "ladder" in m)
        out["pak_cfgs"] = {p: pakzip.read(pakmap[p]).decode("latin1", "ignore")[:6000] for p in pakmap if p.endswith(".cfg")}
        queue = [(m, "world surface (texdata)") for m in brush_mats]
        sky = ""
        for i, e in enumerate(ents):
            cls = P.get_kv(e, "classname").lower()
            tn = P.get_kv(e, "targetname")
            desc = f"{cls}#{i}" + (f" '{tn}'" if tn else "")
            m = P.get_kv(e, "model")
            if m and not m.startswith("*") and m.lower().endswith((".vmt", ".spr")):
                queue.append((mat_from_model_key(m), desc))
            for k, v in e:
                kl, vl = k.lower(), v.strip().lower()
                if kl in P.MATERIAL_KEYS and vl and not vl.startswith("!") and not vl.isdigit():
                    queue.append((mat_from_model_key(v), desc + f" [{k}]"))
                elif kl == "skyname" and v:
                    sky = v
                elif (kl.startswith("on") or kl == "command") and "r_screenoverlay" in vl:
                    om = re.search(r"r_screenoverlay\s+([^\s;\",\x1b]+)", v, re.I)
                    if om and om.group(1).lower() not in ("0", "off", '""'):
                        queue.append((vmt_path(om.group(1)), desc + " [r_screenoverlay]"))
        out["skyname"] = sky
        sky_res = {}
        for side in ("up", "dn", "lf", "rt", "ft", "bk"):
            ldr = vmt_path(f"skybox/{sky}{side}")
            hdr = vmt_path(f"skybox/{sky}_hdr{side}")
            sky_res[side] = {"ldr": where(ldr, pakmap), "hdr": where(hdr, pakmap)}
            for v in (ldr, hdr):
                if where(v, pakmap) == "pak":
                    queue.append((v, f"skybox face {side}"))
        out["sky"] = sky_res

        visited = set()
        shader_bad, no_surfprop, vmt_count = [], [], 0
        while queue:
            vmt, ref = queue.pop()
            vmt = norm(vmt)
            if vmt in visited:
                continue
            visited.add(vmt)
            src = where(vmt, pakmap)
            if src is None:
                miss("material", vmt, ref)
                continue
            if src != "pak":
                continue
            vmt_count += 1
            shader, keys = parse_vmt(pakzip.read(pakmap[vmt]))
            if shader.lower() not in VALID_SHADERS:
                shader_bad.append((vmt, shader))
            if shader.lower() in ("lightmappedgeneric", "worldvertextransition") and "$surfaceprop" not in keys and "include" not in keys:
                no_surfprop.append(vmt)
            for k, v in keys.items():
                if not v or any(v.lower().startswith(x) for x in NONTEX_VALUES):
                    continue
                if k in VMT_KEYS_VMT:
                    queue.append((vmt_path(v), f"{vmt} [{k}]"))
                elif k in VMT_KEYS_TEX:
                    if k == "$envmap" and v.lower() in ("env_cubemap",):
                        continue
                    t = tex_path(v)
                    if where(t, pakmap) is None:
                        miss("texture", t, f"{vmt} [{k}]")
        out["vmt_in_pak_checked"] = vmt_count
        out["shader_bad"] = shader_bad
        out["no_surfaceprop"] = no_surfprop
        out["materials_checked"] = len(visited)

        # ---- models
        try:
            ver, sp_names, props = static_props(bsp)
        except (struct.error, IndexError, ValueError, lzma.LZMAError) as e:
            out["sprp_error"] = f"static prop lump unreadable: {e}"
            ver, sp_names, props = None, [], []
        out["sprp_version"] = ver
        out["static_prop_count"] = len(props)
        out["static_prop_models"] = len(sp_names)
        solid_by_model = {}
        # can't map prop->model index without the per-version offset of PropType; PropType is at 24
        skins_by_model = {}
        for ptype, solid, skin in props:
            if ptype < len(sp_names):
                solid_by_model.setdefault(sp_names[ptype], set()).add(solid)
                skins_by_model.setdefault(sp_names[ptype], set()).add(skin)
        models = {}
        for m in sp_names:
            models.setdefault(m, []).append("prop_static")
        for i, e in enumerate(ents):
            cls = P.get_kv(e, "classname").lower()
            for k, v in e:
                if v.lower().strip().endswith(".mdl"):
                    if cls.startswith(("info_", "logic_", "path_", "keyframe_", "game_", "filter_")):
                        continue  # editor-only model keys (e.g. info_teleport_destination)
                    skins_by_model.setdefault(norm(v), set()).add(int(P.get_kv(e, "skin", "0") or 0) if (P.get_kv(e, "skin", "0") or "0").lstrip("-").isdigit() else 0)
                    tn = P.get_kv(e, "targetname")
                    models.setdefault(norm(v), []).append(f"{cls}#{i}" + (f" '{tn}'" if tn else "") + ("" if k.lower() == "model" else f" [{k}]"))
        out["model_count"] = len(models)
        phys_classes = ("prop_physics", "prop_physics_multiplayer", "prop_physics_override", "prop_ragdoll", "func_physbox")
        for mdl, refs in sorted(models.items()):
            ref = ", ".join(sorted(set(refs))[:3]) + (f" (+{len(set(refs)) - 3} more)" if len(set(refs)) > 3 else "")
            src = where(mdl, pakmap)
            if src is None:
                miss("model", mdl, ref)
                continue
            stem = mdl[:-4]
            for ext in (".vvd", ".dx90.vtx"):
                if where(stem + ext, pakmap) is None:
                    miss("model_part", stem + ext, ref)
            needs_phy = any(r.startswith(phys_classes) for r in refs) or 6 in solid_by_model.get(mdl, set())
            if needs_phy and where(stem + ".phy", pakmap) is None:
                miss("model_phy", stem + ".phy", ref, "prop_physics/solid static prop without collision model")
            if src == "pak":
                data = pakzip.read(pakmap[mdl])
                cands = P.parse_mdl_materials(data)
                per = {}
                for c in cands:
                    per.setdefault(c.rsplit("/", 1)[-1], []).append(c)
                used = used_textures(data, skins_by_model.get(mdl, {0}))
                for tex, cs in per.items():
                    if used is not None and tex[:-4] not in used:
                        continue  # texture only used by a skin family nothing in the map selects
                    found = [c for c in cs if where(c, pakmap)]
                    if not found:
                        miss("model_material", cs[0], f"{mdl} ({len(cs)} $cdmaterials dirs tried)")
                    else:
                        for c in found:
                            if c not in visited:
                                visited.add(c)
                                if where(c, pakmap) == "pak":
                                    shader, keys = parse_vmt(pakzip.read(pakmap[norm(c)]))
                                    for k, v in keys.items():
                                        if k in VMT_KEYS_TEX and v and not any(v.lower().startswith(x) for x in NONTEX_VALUES):
                                            t = tex_path(v)
                                            if where(t, pakmap) is None:
                                                miss("texture", t, f"{c} [{k}] (model {mdl})")

        # ---- sounds
        snd_checked = 0
        for v, desc, key in sound_refs(ents):
            p, src = resolve_sound(v, pakmap)
            if p is None:
                continue
            snd_checked += 1
            if src is None:
                miss("sound", p, f"{desc} [{key}]")
            elif src == "unresolved":
                miss("sound_unresolved", p, f"{desc} [{key}]", "soundscript list unavailable")
        # soundscape names
        for i, e in enumerate(ents):
            cls = P.get_kv(e, "classname").lower()
            if cls in ("env_soundscape", "env_soundscape_triggerable", "env_soundscape_proxy"):
                sc = P.get_kv(e, "soundscape").strip().lower()
                if sc and sc not in pak_scapes and sc not in SCAPE_NAMES:
                    miss("soundscape", sc, f"{cls}#{i} '{P.get_kv(e, 'targetname')}'",
                         "" if SCAPE_OK else "stock soundscape list unavailable")
        # waves inside packed soundscapes
        for p in pakmap:
            if p.startswith("scripts/soundscapes") and p.endswith(".txt"):
                txt = pakzip.read(pakmap[p]).decode("latin1", "ignore")
                for mm in re.finditer(r'"wave"\s+"([^"]+)"', txt, re.I):
                    sp_, src = resolve_sound(mm.group(1), pakmap)
                    snd_checked += 1
                    if sp_ and src is None:
                        miss("sound", sp_, f"{p} wave")
        out["sounds_checked"] = snd_checked

        # ---- particles
        part_checked = 0
        for i, e in enumerate(ents):
            cls = P.get_kv(e, "classname").lower()
            if cls == "info_particle_system":
                ef = P.get_kv(e, "effect_name").strip()
                if not ef:
                    continue
                part_checked += 1
                b = ef.lower().encode()
                if any(b in blob for blob in pak_pcf) or any(b in blob for blob in PCF_BLOBS):
                    continue
                miss("particle" if PCF_OK else "particle_unresolved", ef, f"{cls}#{i} '{P.get_kv(e, 'targetname')}'",
                     "" if PCF_OK else "stock .pcf files unreadable on this server")
        out["particles_checked"] = part_checked
        out["missing"] = missing

        # ---- FastDL
        if A.fastdl:
            bz = A.fastdl.expanduser() / "maps" / (ported.name + ".bz2")
            fd = {"exists": bz.is_file()}
            if bz.is_file():
                fd["mtime"] = bz.stat().st_mtime
                fd["older_than_bsp"] = bz.stat().st_mtime < ported.stat().st_mtime
                if not A.no_bz2_hash:
                    h1, n1 = hashlib.md5(), 0
                    with bz2.open(bz, "rb") as f:
                        for chunk in iter(lambda: f.read(1 << 20), b""):
                            h1.update(chunk)
                            n1 += len(chunk)
                    h2 = hashlib.md5()
                    with open(ported, "rb") as f:
                        for chunk in iter(lambda: f.read(1 << 20), b""):
                            h2.update(chunk)
                    fd["matches_bsp"] = (h1.hexdigest() == h2.hexdigest())
                    fd["bz2_unpacked_size"] = n1
            out["fastdl"] = fd

        # ---- CS:S original
        if orig:
            op = Path(orig).expanduser()
            if op.is_file():
                try:
                    ob = P.BSPFile(op)
                    out["orig"] = {"bsp": op.name, "entities": P.parse_entities(ob.read_lump_uncompressed(P.LUMP_ENTITIES)),
                                   "bsp_size": op.stat().st_size}
                except Exception as e:
                    out["orig"] = {"bsp": op.name, "error": str(e)}
            else:
                out["orig"] = {"bsp": op.name, "error": "not found"}
        out["content_index"] = {"tf": len(TF_IDX), "hl2": len(HL2_IDX), "css": len(CSS_IDX), "loose": len(LOOSE),
                                "soundscripts": len(SS_NAMES), "soundscripts_ok": SS_OK,
                                "soundscapes": len(SCAPE_NAMES), "soundscapes_ok": SCAPE_OK,
                                "pcf_ok": PCF_OK, "pcf_files": len(PCF_BLOBS)}
        print(json.dumps(out), flush=True)


main()
