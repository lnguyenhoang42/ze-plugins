#!/usr/bin/env python3
"""audit_missing.py - list materials/models a ported TF2 .bsp references that no content source provides.

Usage: audit_missing.py <ported.bsp> --tf2 <tf2server root> [--css-vpk cstrike_pak_dir.vpk]
Sources checked: the BSP's own pakfile, TF2 + HL2 VPKs/loose files. Anything not found is a missing asset
(shows as a purple/black checker or ERROR model in game). If it exists in the CS:S VPK it should have been packed.
"""
import argparse, io, sys, zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import css2tf2_porter as P

SKY_SIDES = ("up", "dn", "lf", "rt", "ft", "bk")


def norm(p):
    return P.norm_asset_path(p)


def sky_face_pairs(ents):
    """(ldr, hdr) material pair for each skybox face. The engine needs one of each pair, not both."""
    pairs = []
    for e in ents:
        if P.get_kv(e, "classname").lower() in ("env_sky", "worldspawn"):
            sky = P.get_kv(e, "skyname")
            if sky:
                for side in SKY_SIDES:
                    pairs.append((norm(f"materials/skybox/{sky}{side}.vmt"), norm(f"materials/skybox/{sky}_hdr{side}.vmt")))
    return pairs


def missing_materials(mats, have, sky_pairs):
    """Materials no source provides. A skybox face counts as missing only if neither its LDR nor HDR
    material exists (reported under the LDR name)."""
    sky_paths = {p for pair in sky_pairs for p in pair}
    out = []
    for m in sorted(mats):
        m = norm(m)
        if not m.endswith(".vmt"):
            m += ".vmt"
        if m not in sky_paths and not have(m):
            out.append(m)
    for ldr, hdr in sorted(set(sky_pairs)):
        if not have(ldr) and not have(hdr):
            out.append(ldr)
    return out


def main():
    try:
        import vpk
    except ImportError:
        vpk = None
    ap = argparse.ArgumentParser()
    ap.add_argument("bsp", type=Path)
    ap.add_argument("--tf2", type=Path, required=True, help="tf2server root (contains tf/ and hl2/)")
    ap.add_argument("--css-vpk", type=Path)
    a = ap.parse_args()

    bsp = P.BSPFile(a.bsp)
    ents = P.parse_entities(bsp.read_lump_uncompressed(P.LUMP_ENTITIES))
    pak = {}
    try:
        with zipfile.ZipFile(io.BytesIO(bsp.read_lump_uncompressed(P.LUMP_PAKFILE))) as z:
            pak = {norm(n): True for n in z.namelist()}
    except Exception as e:
        print("pak read failed:", e)

    idx = set()
    if vpk is not None:
        for d in (a.tf2 / "tf", a.tf2 / "hl2"):
            for f in sorted(d.glob("*_dir.vpk")):
                idx |= {norm(p) for p in vpk.open(str(f))}
    css = set()
    if a.css_vpk and vpk is not None:
        css = {norm(p) for p in vpk.open(str(a.css_vpk))}

    def have(p):
        p = norm(p)
        return p in pak or p in idx or (a.tf2 / "tf" / p).is_file()

    ent_models, ent_mats, _ = P.collect_entity_assets(ents)
    mats = set(bsp.extract_brush_materials()) | ent_mats
    models = set(bsp.extract_sprp_models()) | ent_models

    miss = {"materials": [], "models": []}
    for m in missing_materials(mats, have, sky_face_pairs(ents)):
        miss["materials"].append((m, m in css))
    for m in sorted(models):
        if not have(m):
            miss["models"].append((m, norm(m) in css))
    # Second pass: textures referenced *inside* packed materials, and materials referenced by packed models.
    pak_zip = None
    try:
        pak_zip = zipfile.ZipFile(io.BytesIO(bsp.read_lump_uncompressed(P.LUMP_PAKFILE)))
    except Exception:
        pass
    miss["textures"] = []
    miss["model materials"] = []
    if pak_zip is not None:
        names = {norm(n): n for n in pak_zip.namelist()}
        for n_norm, n in sorted(names.items()):
            if n_norm.endswith(".vmt"):
                for dep in sorted(P.parse_vmt_dependencies(pak_zip.read(n))):
                    if not have(dep):
                        miss["textures"].append((f"{n_norm} -> {dep}", norm(dep) in css))
            elif n_norm.endswith(".mdl"):
                data = pak_zip.read(n)
                cands = P.parse_mdl_materials(data)
                per_tex = {}
                for c in cands:
                    per_tex.setdefault(c.rsplit("/", 1)[-1], []).append(c)
                for tex, cs in per_tex.items():
                    if not any(have(c) for c in cs):
                        miss["model materials"].append((f"{n_norm}: {tex} (tried {len(cs)} dirs)", any(norm(c) in css for c in cs)))
    for k, v in miss.items():
        print(f"== missing {k}: {len(v)}")
        for p, in_css in v:
            print(f"  {p}{'   [in CS:S VPK but NOT packed]' if in_css else ''}")


if __name__ == "__main__":
    main()
