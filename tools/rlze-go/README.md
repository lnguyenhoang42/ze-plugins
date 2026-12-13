# rlze — Go port of the repo tooling (proof of concept)

A Go implementation of the two CI checks, plus the parity harness that decides
whether the rest of the port is worth doing.

```
go build -o rlze .          # from this directory
./rlze check-versions       # port of tools/check_versions.py
./rlze validate-profiles    # port of tools/validate_profiles.py
go test ./...               # unit tests + the parity gate
```

Both commands take `--repo PATH` (default: the current directory) and use the
same exit codes as the Python: `0` clean, `1` problems found, `2` usage error.

## Why these two first

They are the cheap half. Neither has a third-party dependency, so porting them
frees nothing by itself — their job is to prove that a Go rewrite can reproduce
the Python **exactly**, on real input and on input designed to hit every error
path. If the output matches here, the risky part (the BSP/VPK tools that need
`vpk` in a venv) becomes a port rather than a gamble.

The real prize is `tools/audit/`: `run_audit.sh` currently pipes `bsp_extract.py`
over SSH and runs it with a remote `~/redline-ze/.venv/bin/python`. One static
binary removes that venv, the pip hash pins, and a class of
"works here, not on the VPS" failures.

## Layout

| File | What it is |
|---|---|
| `main.go` | CLI: `check-versions`, `validate-profiles`, `--repo` parsing |
| `versions.go` | `check_versions.py` port: `RLZE_VERSION`, myinfo blocks, README badge, CHANGELOG heading |
| `kv.go` | Valve KeyValues tokeniser and parser, a transcription of `TOKEN_RE` / `parse_kv` |
| `profiles.go` | `validate_profiles.py` port: key sets, ranges, CSV/int/float rules, item rules |
| `versions_test.go` | The `test_check_versions.py` cases |
| `profiles_test.go` | The `test_validate_profiles.py` cases, plus the guarded `--maps-dir` entity check |
| `parity_test.go` | The gate: run Go and Python on the same input, require identical stdout and exit code |

## The parity gate

`go test ./...` builds the CLI, then runs both implementations and compares
output byte for byte:

| Case | Input |
|---|---|
| `TestParityValidateProfilesRealRepo` | the 27 committed profiles |
| `TestParityValidateProfilesFixtures` | 20 generated profiles (below) |
| `TestParityCheckVersionsRealRepo` | the real repository |
| `TestParityCheckVersionsFixtures` | consistent, hard-coded plugin version, badge mismatch, missing CHANGELOG section, missing myinfo, no plugins |

The fixture corpus reaches every message the validator can print: upper-case file
name, missing header, unterminated string, key without a value, unclosed block,
wrong root section, CSV over 1023 chars, CSV written as a block, every scalar
key with a bad value, duplicate keys, invalid and redundant button classnames,
global-only/unknown/out-of-range/non-numeric/block-valued convars, both block
keys written as strings, the whole item matrix (duplicate item, missing
required key, bad type/templated/cooldown, buttons missing from
`ignore_buttons`, ability with no button, over-long buttons, over-long name,
65 items), blocks where scalars belong (which exercises Python's `repr()`), and
templated items, which skip the entity-reference collection.

Line endings are normalised before the comparison: Python's text-mode stdout
writes CRLF on Windows and Go writes LF. Everything else must match exactly,
including line numbers inside error messages.

The gate needs a `python3`/`python` on `PATH`; without one it skips, so a
Go-only checkout still runs its unit tests.

## What the port found

**The Python's line numbers point one line early.** `parse_kv` records a token's
line as `text.count("\n", 0, m.start()) + 1`, and `m.start()` is where the
match *begins* — before the leading whitespace — which is the end of the
previous token. So a key that starts on a fresh line is reported on the previous
line:

```
ze_blockvalues_tf2.cfg:3: ERROR 'hurt_scale' must be a number above 0, got [('a', 'b', 4)]
```

`hurt_scale` is on line 4 of that fixture. The port reproduces this exactly,
because a port that silently "improves" its output cannot be diffed. The fix is
one line in each implementation (`m.start()` after leading whitespace), and
should land in both at once, once parity is trusted.

**Blocks that reach a scalar message render as Python's `repr()` of the parser
tuples** — `[('a', 'b', 4)]`, line numbers included. That is why
`pyValueRepr` exists rather than a plain quote-the-string helper.

**One crash path, not reproduced.** `pickup_relay { … }` and `cooldown { … }`
raise `AttributeError` / `TypeError` in the Python. The port reports them as
ordinary validation failures instead of crashing.

## Deliberate differences

| Area | Python | Go |
|---|---|---|
| Repo root default | the script's parent's parent | `--repo`, defaulting to the working directory |
| I/O errors | traceback | `ERROR: …` on stderr, exit 1 |
| `--maps-dir` | full BSP entity check | refused with exit 2 (see below) |
| Malformed `pickup_relay` block | crash | validation error |
| Plugin walk order | directory order | sorted |

## Not ported

`--maps-dir` needs the BSP entity lump, which is LZMA-compressed in TF2 and CS:S
maps, so it needs a Valve-LZMA reader. That belongs with the phase-3 audit
extractor, which needs the same code for `audit_missing.py`. Rather than ship a
half-tested BSP reader, `validate-profiles --maps-dir` exits 2 and says to use
the Python; the entity-name loop it feeds (`checkProfile(…, bspNames)`) is
already ported and unit-tested.

Also out of scope: the porter (`css2tf2_porter.py`, 1140 lines, the only place
with real format risk) and the audit report.

## Wiring it into CI (not done here)

A proof of concept should not add a toolchain to the build for everyone, so CI
is untouched. If this direction is accepted, the gate is one job:

```yaml
  go-tools:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-go@v5
        with:
          go-version: "1.23"
      - run: cd tools/rlze-go && go vet ./... && go test ./...
```

`go test` runs the parity gate against the Python that is already in the tree,
so the two cannot drift while both exist.

## Phases

| Phase | Scope | Status |
|---|---|---|
| 1 | `check_versions.py` → Go | this branch |
| 2 | `validate_profiles.py` → Go, CI mode | this branch |
| 3 | `bsp_extract.py` + `audit_missing.py` → Go (BSP/LZMA/VPK, static binary for `run_audit.sh`) | not started |
| 4 | `css2tf2_porter.py` → Go, only if phases 1–3 prove the approach | not planned |

Phase 3 is where the operational win is; phases 1–2 exist to make it a
mechanical port.
