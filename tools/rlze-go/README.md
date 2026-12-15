# rlze Go tools

The Go CLI **is** the repository toolchain. The Python scripts under `tools/`
are kept as the reference implementation the parity gate compares against; no
script, wrapper or CI gate runs them as the tool any more.

| Go command | Python reference |
|---|---|
| `check-versions` | `tools/check_versions.py` |
| `validate-profiles` | `tools/validate_profiles.py` |
| `port` | `tools/css2tf2_porter.py` |
| `audit-missing` | `tools/audit_missing.py` |
| `patch-entities` | `tools/bsp_entity_patch.py` |
| `audit-collect` | `tools/audit/bsp_extract.py` fact collection |
| `audit-report` | `tools/audit/report.py` |
| `audit-run` | `tools/audit/run_audit.sh` local/SSH orchestration |

`tools/port_map.sh` builds this binary on first run and calls `rlze port`;
`tools/entity_patches/README.md` uses `rlze patch-entities`. CI runs
`rlze validate-profiles` and `rlze check-versions` in `build.yml`, and
`go test ./...` in both workflows.

Build and test from this directory:

```sh
go build -o rlze .
go vet ./...
go test ./...
```

`go test` runs the unit tests (profile validator, version check, sanitizer
regressions, pak reader) and parity tests against Python when Python is
available. It also compares the Go porter, entity patcher, missing-asset
report, audit collection, and generated audit reports against the Python
implementations using synthetic BSP fixtures and a report corpus.

## Performance

A port is dominated by decoding the map's pak: CS:S stores ~2 000 entries with
LZMA, which the decoder handles one entry at a time. Two changes address that:

- `readPak` decodes entries on `GOMAXPROCS` workers and reassembles them in zip
  order, so the output is unchanged.
- The LZMA decoder is `github.com/unxed/xz/lzma`, an assembly-optimised fork of
  the `ulikunitz/xz` decoder we started with (BSD-3, same copyright holder). On
  `ze_icecap_escape_v6_3_alpha` (2 128 entries, 114 MB pak, 223 MB output) the
  decode stage measured 8.3 s with `ulikunitz/xz` and 4.9 s with `unxed/xz`
  (25 → 43 MB/s on 4 cores), and a same-harness A/B of `readPak` gave 21.7 s vs
  12.8 s. Both produce a byte-identical BSP.

Faster than that was not available: a cgo `liblzma` binding is slower here, not
faster. Python's C decoder measured 15.6 MB/s single-threaded and 40.7 MB/s on
4 threads against 43 MB/s for `unxed/xz`, so the pure-Go path wins and keeps the
"no toolchain, no cgo" property.

Raising the worker count above the core count does not help (the decoder is
CPU-bound). `unxed/xz` v0.1.49 has a `go 1.25.5` directive, which is why
`go.mod` requires it; the remaining `bzip2`/`lzma` decode paths verify the zip
CRC32 so a decoder bug fails the port instead of writing a corrupt asset.

## Commands

```text
rlze check-versions [--repo PATH]
rlze validate-profiles [--repo PATH] [profile.cfg ...]
rlze port <input.bsp> [port options]
rlze audit-missing <bsp> --tf2 <tf2-root> [--css-vpk path]
rlze patch-entities <in.bsp> <patch.json> [-o OUT.bsp | --check]
rlze audit-collect --tf2 <tf2-root> [--css-vpk path] [--fastdl tf-root] <bsp...>
rlze audit-report [--repo PATH] [--status MAP ...]
rlze audit-run [--repo PATH] [--tf2 root] [--collect|--report] [bsp...]
```

`port` accepts `--css-assets`, `--tf2-root`, `--cfg-out`, `--scale`,
`--z-lift`, `--no-fall-dmg`, and repeatable `--allow-servercmd VERB` options.
It writes the BSP and generated profile to the requested output locations; it
does not install them into a server.

The Go `validate-profiles` command implements Python's `--maps-dir`
entity-name check using the Go BSP entity-lump reader.

The native `audit-collect`, `audit-report`, and `audit-run` commands replace
the audit fact collector and report workflow without Python dependencies.
`bsp_extract.py`, `report.py`, and `run_audit.sh` remain available as reference
implementations and for parity comparison.

Exit codes follow the Python command convention: `0` success, `1` validation
or runtime failure, and `2` usage error.
