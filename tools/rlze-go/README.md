# rlze Go tools

The Go CLI replaces the repository's direct tooling while keeping the Python
scripts as reference implementations:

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

Build and test from this directory:

```sh
go build -o rlze .
go vet ./...
go test ./...
```

`go test` runs unit tests and parity tests against Python when Python is
available. It also compares the Go porter, entity patcher, and missing-asset
report against the Python implementations using a synthetic BSP fixture.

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
