---
name: Parallel audit sweep
description: Use when asked to audit every map profile, every plugin, or the whole repo, or to fan read-only checks across many maps or plugins and merge the results. Not for single-file reviews or for making changes.
license: GPL-3.0
---

# Parallel audit sweep

Fan out read-only checks over many small units (map profiles, plugins, tools), collect one structured
result per unit, then merge and verify in a single serial pass. Built for Redline ZE, but the procedure is
harness- and model-neutral: it says *what* to do, not which tool to call.

## When to use / not use

Use for repo-wide audits: "review all the map profiles", "check every plugin", "audit the ported maps".
Do **not** use for a single file, for a change you are making, or as a substitute for the normal gates —
the sweep starts with those gates and stops if they fail.

## Adapt to what you have

| Capability in your harness | How to run this sweep |
|---|---|
| Parallel subagents / workers | One worker per unit, at most **6 at a time**, each with the brief below. Merge per batch. |
| Background shells only, no per-unit model | Run the check commands in parallel, no per-unit reading. Report raw command output. |
| Neither (plain chat, no tools) | Run serially in the same order. Keep the identical output contract so results stay comparable. |
| Separate checkouts / worktrees | **Not needed** — this sweep is read-only. Do not create worktrees or branches for it. |
| No way to enforce read-only | Put the rule in the brief *and* verify afterwards with `git status --short` and a VPS-side check. |

If you are Claude, Gemini, Astra, or anything else: the only capabilities that change the plan are
"can dispatch workers" and "can run commands". Everything else is unchanged.

## Step 0 — the gate (serial, always first)

Run these and read the output. If any fails, stop and report; fanning out over a broken tree multiplies
noise.

```
python3 tools/check_versions.py
python3 tools/validate_profiles.py
python3 -m unittest discover -s tools -p 'test_*.py'
```

Expected today: `Versions consistent.`, `27 profile(s) checked, 0 error(s).`, `78 tests ... OK`.
On Windows use `python`. If `tools/audit_missing.py` or anything importing `vpk` is involved, it needs
`tools/requirements-port.txt` — do not install it silently; say so and skip that check.

## Step 1 — pick the units

| Unit | Path | What a worker checks |
|---|---|---|
| Map profile | `addons/sourcemod/configs/redline_ze/maps/*.cfg` | Only documented keys; `stage_autowin`/`human_only_buttons` in `{-1,0,1}`; CSV keys ≤1023 chars; every `items.*` block has `type`, `pickup_relay`, `templated`; item `buttons` also listed in `ignore_buttons`; entity names look like the map's (not another map's) |
| Plugin | `addons/sourcemod/scripting/rlze_*.sp` | `version = RLZE_VERSION`; `LibraryExists("redline_ze")` around every core native; ConVars owned by the plugin that uses them; userids (not client indices) across timers/frames; handles freed; timer flags consistent; hard-coded tuning that should be a ConVar |
| Tooling | `tools/*.py`, `tools/*.sh` | Test exists for the parser/sanitiser logic; no dependency outside `requirements-port.txt`; no absolute paths; exit code 1 on error |

Split work by file, never by "area", so two workers cannot claim overlapping lines.

## Step 2 — worker brief (fill the blanks, send verbatim)

```
Read-only audit of ONE unit. Do not edit files, do not run git, do not write anything to the VPS.

Unit: <absolute path>
Context: Redline ZE, 64-bit TF2 / SourceMod 1.12 SourcePawn. Compiled with spcomp64 -E (zero warnings).
Repo guide: AGENTS.md (hard rules apply to you).

Check exactly this list: <3-6 checks for the unit type, copied from Step 1>
Do not review anything outside the unit. Do not propose rewrites; propose the smallest fix.

Reply with only this block, no preamble:
UNIT: <path>
STATUS: clean | findings | blocked
FINDINGS:
- [bug|risk|process|docs|style] <file>:<line> — <claim> — evidence: "<quoted line>" — fix: <one sentence>
COMMANDS: <command> (exit <n>), ...
UNVERIFIED: <anything you could not confirm, or "none">
```

Rules that make the sweep worth running:

- **Every finding needs a quoted line plus a line number.** A claim without evidence is dropped at merge.
- **No speculation.** If the tool broke, say `STATUS: blocked` and why.
- A worker that finds nothing must still say `STATUS: clean`; silence is not a result.

## Step 3 — merge and verify (serial, the part that matters)

1. Dedupe by `(file, line, claim)`. Keep the highest severity.
2. **Re-open every cited line yourself.** Drop anything you cannot see with your own eyes. This step
   exists because confident-sounding claims are cheap and usually wrong.
3. For language or semantics claims, check against SourcePawn behaviour or the compiler — **never** C,
   Rust or Python intuition. Two examples that have already burned this repo: SourcePawn `switch` cases
   do **not** fall through, and `break` inside a `switch` is a compile error. If you cannot verify a
   semantic claim, move it to `UNVERIFIED` instead of calling it a bug.
4. Severity: `bug` = wrong behaviour a player sees; `risk` = silent failure or data loss; `process` =
   release/CI/versioning; `docs`; `style`.
5. Report as a table (ID, severity, unit, claim) plus counts, the gate output, and the `UNVERIFIED`
   items — never invent findings to fill the report.

## Hard rules (override everything above)

- Never touch `start.sh`. Never kill the tmux session `tf2`.
- Read-only on the VPS: no writes, no `rm cfg/sourcemod/redline_ze_*.cfg`, no restarts. `ssh` is only
  for reading, and only if the user asked for BSP-level checks.
- Never print, commit or overwrite `configs/redline_ze/feedback.cfg` (secret webhook).
- No `git commit`, `git push` or branch creation from a worker. If a commit is wanted, the caller does it.
- Don't commit `*.bsp`, `*.bz2`, `*.smx`, `*.vmf`.

## Stop conditions

- Gate failed → report the gate, stop.
- A whole batch comes back `clean` → deepen one unit instead of widening the sweep.
- Two workers disagree → resolve it yourself by reading; never average.
- Budget check: one batch of ≤6, merge, then decide whether the next batch earns its cost.
