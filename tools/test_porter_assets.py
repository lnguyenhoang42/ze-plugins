"""Tests for the porter's asset crawler: the VMT parser and the pak entries renamed to the ported map name.

Run:  python3 -I tools/test_porter_assets.py
"""
import importlib.util
import io
import sys
import unittest
import zipfile
from pathlib import Path

_spec = importlib.util.spec_from_file_location("css2tf2_porter", Path(__file__).with_name("css2tf2_porter.py"))
porter = importlib.util.module_from_spec(_spec)
sys.modules["css2tf2_porter"] = porter
_spec.loader.exec_module(porter)

deps = porter.parse_vmt_dependencies


class VmtDependencyTests(unittest.TestCase):
    def test_unquoted_value_before_basetexture(self):
        # Audit repro: the old pair regex swallowed the next key after the unquoted 1
        vmt = b'"LightmappedGeneric"{"$translucent" 1 "$basetexture" "decals/siteB"}'
        self.assertEqual(deps(vmt), {"materials/decals/siteb.vtf"})

    def test_multiline_decal_style(self):
        vmt = b'"LightmappedGeneric"\r\n{\r\n\t"$translucent" 1\r\n\t"$decal" 1\r\n\t"$basetexture" "decals/siteB"\r\n}\r\n'
        self.assertEqual(deps(vmt), {"materials/decals/siteb.vtf"})

    def test_unquoted_keys_and_values(self):
        vmt = b"VertexLitGeneric\n{\n$basetexture models/props/crate\n$bumpmap models/props/crate_normal\n$translucent 1\n}\n"
        self.assertEqual(deps(vmt), {"materials/models/props/crate.vtf", "materials/models/props/crate_normal.vtf"})

    def test_quoted_key_unquoted_value_and_reverse(self):
        vmt = b'"UnlitGeneric" { "$basetexture" sprites/glow  $detail "detail/noise" }'
        self.assertEqual(deps(vmt), {"materials/sprites/glow.vtf", "materials/detail/noise.vtf"})

    def test_comments_are_ignored(self):
        vmt = (b'"LightmappedGeneric"\n{\n// "$basetexture" "commented/out"\n'
               b'"$basetexture" "real/tex" // trailing comment "$bumpmap" "not/this"\n}\n')
        self.assertEqual(deps(vmt), {"materials/real/tex.vtf"})

    def test_nested_patch_and_proxy_blocks(self):
        vmt = (b'"patch"\n{\n"include" "materials/BUILDINGS/GEN23.vmt"\n"replace"\n{\n'
               b'"$envmap" "maps/ze_x/c1_2_3"\n}\n}\n')
        self.assertEqual(deps(vmt), {"materials/buildings/gen23.vmt", "materials/maps/ze_x/c1_2_3.vtf"})
        vmt = (b'"VertexLitGeneric"\n{\n"$basetexture" "a/b"\n"Proxies"\n{\n"AnimatedTexture"\n{\n'
               b'"animatedtexturevar" "$basetexture"\n}\n}\n"$selfillummask" "a/b_mask"\n}\n')
        self.assertEqual(deps(vmt), {"materials/a/b.vtf", "materials/a/b_mask.vtf"})

    def test_platform_conditionals_do_not_shift_pairs(self):
        vmt = b'"LightmappedGeneric" { "$envmap" "env_cubemap" [!$X360] "$basetexture" "c/d" }'
        self.assertEqual(deps(vmt), {"materials/c/d.vtf"})

    def test_new_texture_keys(self):
        vmt = (b'"Water"\n{\n"$envmap" "environment maps/pipe"\n"$selfillummask" "x/mask"\n'
               b'"$dudvmap" "water/dudv"\n}\n')
        self.assertEqual(deps(vmt), {"materials/environment maps/pipe.vtf", "materials/x/mask.vtf",
                                     "materials/water/dudv.vtf"})

    def test_material_keys_point_to_vmts(self):
        vmt = (b'"Water"\n{\n"$bottommaterial" "nature/water_bottom"\n'
               b'"$underwateroverlay" "effects/water_warp"\n"$crackmaterial" "glass/glasswindowbreak070b.vmt"\n}\n')
        self.assertEqual(deps(vmt), {"materials/nature/water_bottom.vmt", "materials/effects/water_warp.vmt",
                                     "materials/glass/glasswindowbreak070b.vmt"})

    def test_engine_textures_are_skipped(self):
        vmt = b'"Refract" { "$envmap" "env_cubemap" "$basetexture" "_rt_WaterRefraction" "$dudvmap" "dev/water_dudv" }'
        self.assertEqual(deps(vmt), {"materials/dev/water_dudv.vtf"})

    def test_unknown_keys_and_garbage_are_tolerated(self):
        self.assertEqual(deps(b""), set())
        self.assertEqual(deps(b'"LightmappedGeneric" { "$surfaceprop" "metal" "$basetexture" '), set())
        # Unterminated quote: best effort, the word is still read
        self.assertEqual(deps(b'"x" { "$basetexture" "un/terminated }'), {"materials/un/terminated.vtf"})


def make_pak(files: dict) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_STORED) as zf:
        for name, data in files.items():
            zf.writestr(name, data)
    return buf.getvalue()


class MapNameKeyedPakTests(unittest.TestCase):
    def run_rename(self, files, src="ze_x_v1", dst="ze_x_v1_tf2"):
        existing = {porter.norm_asset_path(k): v for k, v in files.items()}
        report = porter.PortReport()
        porter.rename_map_keyed_files(existing, src, dst, report)
        return existing, report

    def test_particles_and_soundscapes_renamed(self):
        got, report = self.run_rename({
            "maps/ze_x_v1_particles.txt": b"p",
            "scripts/soundscapes_ze_x_v1.txt": b"s",
            "scripts/soundscapes_manifest.txt": b"m",
        })
        self.assertEqual(set(got), {"maps/ze_x_v1_tf2_particles.txt", "scripts/soundscapes_ze_x_v1_tf2.txt",
                                    "scripts/soundscapes_manifest.txt"})
        self.assertEqual(got["maps/ze_x_v1_tf2_particles.txt"], b"p")
        self.assertEqual(report.renamed_map_files, 2)

    def test_cubemaps_copied_and_patch_materials_kept(self):
        got, report = self.run_rename({
            "materials/maps/ze_x_v1/c1_2_3.vtf": b"c",
            "materials/maps/ze_x_v1/c1_2_3.hdr.vtf": b"h",
            "materials/maps/ze_x_v1/cubemapdefault.vtf": b"d",
            "materials/maps/ze_x_v1/brick/wall_1_2_3.vmt": b"v",
        })
        # The originals stay: the BSP's texdata and the patch VMTs' $envmap still name the old folder
        for old in ("c1_2_3.vtf", "c1_2_3.hdr.vtf", "cubemapdefault.vtf", "brick/wall_1_2_3.vmt"):
            self.assertIn(f"materials/maps/ze_x_v1/{old}", got)
        for new in ("c1_2_3.vtf", "c1_2_3.hdr.vtf", "cubemapdefault.vtf"):
            self.assertIn(f"materials/maps/ze_x_v1_tf2/{new}", got)
        self.assertNotIn("materials/maps/ze_x_v1_tf2/brick/wall_1_2_3.vmt", got)
        self.assertEqual(got["materials/maps/ze_x_v1_tf2/c1_2_3.vtf"], b"c")
        self.assertEqual(report.renamed_map_files, 3)

    def test_same_name_is_a_no_op(self):
        files = {"maps/ze_x_particles.txt": b"p"}
        got, report = self.run_rename(files, "ze_x", "ze_x")
        self.assertEqual(set(got), {"maps/ze_x_particles.txt"})
        self.assertEqual(report.renamed_map_files, 0)

    def test_unrelated_names_untouched(self):
        # Neither the file name nor a materials/maps/ folder: a leftover the map never loaded in CS:S either
        got, report = self.run_rename({"maps/ze_x_v0fix_particles.txt": b"p",
                                       "scripts/soundscapes_manifest.txt": b"m"})
        self.assertEqual(set(got), {"maps/ze_x_v0fix_particles.txt", "scripts/soundscapes_manifest.txt"})
        self.assertEqual(report.renamed_map_files, 0)

    def test_existing_target_is_not_overwritten(self):
        got, report = self.run_rename({"maps/ze_x_v1_particles.txt": b"old",
                                       "maps/ze_x_v1_tf2_particles.txt": b"new"})
        self.assertEqual(got["maps/ze_x_v1_tf2_particles.txt"], b"new")
        self.assertEqual(got["maps/ze_x_v1_particles.txt"], b"old")
        self.assertEqual(report.renamed_map_files, 0)

    def test_compile_name_differs_from_file_name(self):
        # ze_nuke_v2.bsp was compiled as ze_nuke_v1_2_2: its cubemaps live under that name
        got, report = self.run_rename({
            "materials/maps/ze_nuke_v1_2_2/c1_2_3.vtf": b"c",
            "materials/maps/ze_nuke_v1_2_2/brick/wall_1_2_3.vmt": b"v",
            "maps/ze_nuke_v1_2_2_particles.txt": b"p",
        }, "ze_nuke_v2", "ze_nuke_v2_tf2")
        self.assertEqual(got["materials/maps/ze_nuke_v2_tf2/c1_2_3.vtf"], b"c")
        self.assertIn("materials/maps/ze_nuke_v1_2_2/c1_2_3.vtf", got)
        self.assertEqual(got["maps/ze_nuke_v2_tf2_particles.txt"], b"p")
        self.assertEqual(report.renamed_map_files, 2)


class BspHeaderTests(unittest.TestCase):
    def _bsp(self, lump0, size_extra=0):
        import struct
        import tempfile
        head = struct.pack("<4si", b"VBSP", 20)
        lumps = struct.pack("<iii4s", *lump0) + b"\0" * 16 * 63
        raw = head + lumps + struct.pack("<i", 1) + b"\0" * size_extra
        d = tempfile.mkdtemp()
        f = Path(d) / "t.bsp"
        f.write_bytes(raw)
        return f

    def test_valid_lump(self):
        bsp = porter.BSPFile(self._bsp((1036, 4, 0, b"\0\0\0\0"), size_extra=4))
        self.assertEqual(len(bsp.lumps[0].data), 4)

    def test_lump_past_end_is_a_clean_error(self):
        with self.assertRaisesRegex(ValueError, "past the end"):
            porter.BSPFile(self._bsp((1036, 400, 0, b"\0\0\0\0"), size_extra=4))

    def test_truncated_header(self):
        import tempfile
        f = Path(tempfile.mkdtemp()) / "t.bsp"
        f.write_bytes(b"VBSP\x14\0\0\0")
        with self.assertRaisesRegex(ValueError, "shorter than the header"):
            porter.BSPFile(f)

    def test_mdl_negative_texture_index(self):
        import struct
        mdl = bytearray(b"IDST" + b"\0" * 300)
        struct.pack_into("<iiii", mdl, 204, 1, -50, 0, 0)
        self.assertEqual(porter.parse_mdl_materials(bytes(mdl)), [])


class AssetRootContainmentTests(unittest.TestCase):
    """A loose asset folder: a BSP's asset path must not read files outside it."""

    def test_parent_dir_and_symlink_escape_are_refused(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            base = Path(d)
            root = base / "assets"
            (root / "materials").mkdir(parents=True)
            (root / "materials" / "ok.vmt").write_bytes(b"ok")
            (base / "secret.txt").write_bytes(b"secret")
            (root / "materials" / "link.vmt").symlink_to(base / "secret.txt")
            src = porter.AssetSource(root)
            self.assertEqual(src.read("materials/ok.vmt"), b"ok")
            self.assertIsNone(src.read("../secret.txt"))
            self.assertIsNone(src.read("materials/../../secret.txt"))
            self.assertIsNone(src.read("materials/link.vmt"))


class PakSizeLimitTests(unittest.TestCase):
    def _zip_bytes(self, entries: dict[str, bytes]) -> bytes:
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for name, data in entries.items():
                zf.writestr(name, data)
        return buf.getvalue()

    def test_entry_within_limits_reads_cleanly(self):
        raw = self._zip_bytes({"a.txt": b"hello"})
        with zipfile.ZipFile(io.BytesIO(raw), "r") as zf:
            info = zf.getinfo("a.txt")
            self.assertEqual(porter._read_pak_entry_bounded(zf, info, entry_limit=10, remaining=10), b"hello")

    def test_entry_exceeding_entry_limit_raises(self):
        raw = self._zip_bytes({"big.bin": b"x" * 1024})
        with zipfile.ZipFile(io.BytesIO(raw), "r") as zf:
            info = zf.getinfo("big.bin")
            with self.assertRaisesRegex(ValueError, "maximum uncompressed size"):
                porter._read_pak_entry_bounded(zf, info, entry_limit=100, remaining=1000)

    def test_entry_exceeding_total_remaining_raises(self):
        raw = self._zip_bytes({"second.bin": b"x" * 60})
        with zipfile.ZipFile(io.BytesIO(raw), "r") as zf:
            info = zf.getinfo("second.bin")
            with self.assertRaisesRegex(ValueError, "total uncompressed size"):
                porter._read_pak_entry_bounded(zf, info, entry_limit=100, remaining=50)


if __name__ == "__main__":
    unittest.main()
