# Redline ZE — code review (v1.3.9)

Scope: the 7 plugins in `addons/sourcemod/scripting/`, `include/redline_ze.inc`, the map-profile
validator and the porter unit tests, plus the CI workflow. Static review — see
[Verification status](#verification-status) for what was actually run.

Findings are numbered (`R1`…`R7`) so the checklist at the bottom can reference them.

## Summary

| ID | Severity | Area | Issue |
|---|---|---|---|
| R1 | **Bug** | `rlze_items` | `GetUseKeyName()` always returns `"R"` (switch fallthrough) |
| R2 | Process | versioning | 4 of 7 plugins hardcode the version string; nothing checks they match |
| R3 | Docs | include / README / CHANGELOG | stale and duplicated doc comments, mangled banner, unreleased plugin documented as shipped |
| R4 | Robustness | `rlze_mapbridge` | entity state capped at 2048 edicts, failures are silent |
| R5 | Perf | `rlze_core`, `rlze_items` | repeated slot loops, 0.5 s full item scan (measure first) |
| R6 | Consistency | `rlze_combat`, `rlze_items` | hard-coded tuning that bypasses ConVars, duplicated drop logic, inconsistent timer flags |
| R7 | Housekeeping | repo root | `.claudeignore` is the last tool-specific artefact |

---

## R1 — `GetUseKeyName()` always prints "R" (bug)

[`rlze_items.sp:529`](../addons/sourcemod/scripting/rlze_items.sp#L529)

```pawn
case USEKEY_E:      strcopy(buffer, maxlen, "E");
case USEKEY_MOUSE3: strcopy(buffer, maxlen, "Mouse3 (middle click)");
default:            strcopy(buffer, maxlen, "R");
```

Pawn `switch` falls through when a case has no `break`, so all three assignments run in order and the
buffer always ends up as `"R"`.

Impact: the pickup hint says *"Press **R** to use it"* and the item HUD shows `[R] READY` even when
`sm_rlze_item_use_key` is `0` (`E`, the new 1.3.9 default) or `2` (`Mouse3`). That directly contradicts the
headline change of this release.

`-E` does not warn about fallthrough, so CI cannot catch this. Fix: `break;` after each `case`.

## R2 — Version strings are half literal, half macro

Four plugins hardcode `"1.3.9"` (`rlze_core`, `rlze_combat`, `rlze_classes`, `rlze_mapbridge`); the other
three use `RLZE_VERSION`. A bump that misses one file only fails at `RELEASE_TEST.md` step 0 — after
deploy. Two fixes, both cheap:

1. use `RLZE_VERSION` in all 7 `myinfo` blocks (single source of truth);
2. add a CI step that greps the 7 `version =` lines plus `redline_ze.inc` plus the README badge and fails
   on mismatch.

## R3 — Documentation drift

- [`redline_ze.inc:34`](../addons/sourcemod/scripting/include/redline_ze.inc#L34) — two doc blocks are
  stacked on `RLZE_IsEnabled()`; the first one ("currently an active RED Zombie") belongs to a different
  native. Anyone reading the include, or an IDE hint, is told the wrong thing.
- [`rlze_classes.sp:443`](../addons/sourcemod/scripting/rlze_classes.sp#L443) — mangled banner:
  `// 1. Engineer Kit// ======…` spliced onto one line, with the correct banner right below it.
- [`CHANGELOG.md:5`](../CHANGELOG.md#L5) — `rlze_feedback` and the GitHub issue forms are still under
  `## Unreleased`, but the README badge says 1.3.9, the README command table documents `!suggest` / `!bug`,
  and the plugin is deployed. Decide: cut `v1.4.0` (new plugin + new issue forms justify it) or move the
  note into 1.3.9. Until then the versioning rule ("What's New must match") is already broken.
- [`rlze_combat.sp:1265`](../addons/sourcemod/scripting/rlze_combat.sp#L1265) — `int victim,int attacker`
  missing a space; cosmetic, but it is the only spot that breaks the file's own style.

## R4 — Entity state is capped at 2048 edicts, and fails silently

[`rlze_mapbridge.sp:76`](../addons/sourcemod/scripting/rlze_mapbridge.sp#L76) sizes five parallel arrays by
edict index (`g_flLastButtonAnnounce`, `g_bButtonPressedOnce`, `g_iButtonSpriteRef`, `g_iFlashlightOwner`).
Every use site is bounds-guarded — good, no out-of-bounds — but an entity above `MAX_EDICT_LIMIT` is simply
skipped: its button never glows, never announces a hint button and never registers a hit. On a map or a
server whose edict count exceeds 2048 this breaks map logic with no log line to explain it.

Options: size from `GetMaxEntities()`/engine limits, or log once per round when a target entity is above
the cap. While there, the five parallel arrays are a good candidate for one struct array.

## R5 — Hot paths worth measuring (not urgent)

- `rlze_core` re-walks weapon slots 0–7 (`GetPlayerWeaponSlot`, `HasEntProp`) in several per-tick paths.
- `rlze_items` `Timer_Maintain` rescans every item every 0.5 s and syncs HUD text per owner.
- `IsModEnabled()`-style checks are recomputed at each call site instead of cached per map/round.

At 64 slots this is microseconds; the per-owner HUD sync is the likelier cost. Profile before
restructuring.

## R6 — Consistency

- Hard-coded tuning that bypasses the ConVar convention used everywhere else: ladder speeds 210/240/310,
  fall damage 160, human HP bonus `+500` capped at 20000.
- `Listener_DropItem` duplicates `Command_DropItem`.
- `TIMER_FLAG_NO_MAPCHANGE` is used inconsistently between the ladder-scan timer and the button timers.

## R7 — Housekeeping

`.claudeignore` is the last Claude-specific file now that `AGENTS.md` exists. `.gitignore` already covers
everything that matters for commits; keeping `.claudeignore` is fine, but other agents will not read it.

---

## What is notably well done

- `rlze_feedback`: the webhook is never printed or logged, the RipExt request handle is freed correctly
  (the library auto-closes after `Post`), player text is sanitised with pings blocked and Discord markdown
  escaped, and cooldown / per-map cap survive reconnects. Admins skip the limits.
- `rlze_votes`: stores userids rather than client indices, re-validates the target at apply time
  ([`rlze_votes.sp:522`](../addons/sourcemod/scripting/rlze_votes.sp#L522)), and requires both a yes-ratio
  and a minimum-yes count over *human* players — the classic "two friends kick someone" hole is closed.
- The porter has real regression tests for its `point_servercommand` sanitiser, and CI pins the compiler on
  purpose so a release is never built with an unexpected `spcomp64`.
- The optional-library pattern (core disabled ⇒ the other 6 still load) is applied consistently.

## Verification status

| Check | Result |
|---|---|
| `python3 tools/validate_profiles.py` | 22 profiles, 0 errors |
| `python3 -m unittest discover -s tools -p 'test_*.py'` | 30 tests, OK |
| `spcomp64 … -E` | **not run here** (no compiler on the reviewing machine) — CI is the compile gate |
| In-game / server behaviour | **not tested** — that is what the checklist below is for |

---

# Manual checklist

Tick these off before merging this review, and before cutting the next release. Nothing here has been
verified in game yet.

## A. Fixes to make

- [ ] **R1** add `break;` to each `case` in `GetUseKeyName()` ([`rlze_items.sp:529`](../addons/sourcemod/scripting/rlze_items.sp#L529))
- [ ] **R2a** replace the literal `"1.3.9"` with `RLZE_VERSION` in `rlze_core`, `rlze_combat`, `rlze_classes`, `rlze_mapbridge`
- [ ] **R2b** add a CI step that fails when the 7 `version =` lines, `RLZE_VERSION` and the README badge disagree
- [ ] **R3a** fix the stacked doc comments above `RLZE_IsEnabled()` in `redline_ze.inc`
- [ ] **R3b** fix the duplicated / mangled "1. Engineer Kit" banner in `rlze_classes.sp`
- [ ] **R3c** decide the `rlze_feedback` release: cut `v1.4.0` (move the `## Unreleased` items up, bump all
      version strings, README badge + What's New, `RELEASE_TEST.md` run) **or** fold the note into 1.3.9
- [ ] **R3d** add the missing space in the `OnClientTakeDamagePost` signature
- [ ] **R4** (optional) size the edict arrays from the engine limit, or log once when an entity is above the cap
- [ ] **R6** (optional) decide whether the hard-coded tuning constants should become ConVars
- [ ] re-run `validate_profiles.py` and the unit tests; CI green with zero warnings

## B. Manual tests in game

Use `ze_nuke_v2_tf2` for the quick pass and the largest ported map for the edict / button pass.

### B1. Item use-key hint (regression test for R1)

- [ ] `sm_rlze_item_use_key 0` → pick up an item: the chat hint says **`E`**, the HUD shows `[E] READY`,
      and pressing `E` uses the item
- [ ] `sm_rlze_item_use_key 2` → hint says **`Mouse3 (middle click)`**, HUD shows it, middle-click uses the item
- [ ] `sm_rlze_item_use_key 1` → hint and HUD say **`R`**, reload key uses the item
- [ ] the same three hold for `!item` users without a key press
- [ ] after the R1 fix, all three above pass (before the fix, all three say `R`)

### B2. Version consistency (regression test for R2)

- [ ] `sm plugins list` shows all **7** Redline plugins **Running** with the same version
- [ ] that version matches `RLZE_VERSION` and the README badge
- [ ] dry-run the bump procedure on a branch: change only `RLZE_VERSION`, confirm the new CI check fails
      and names the 4 old literal files

### B3. Buttons / entities on a big map (regression test for R4)

- [ ] on the largest ported map, `stats` in the server console: note the edict count
- [ ] every green-glowing button on the map can be hit and responds (watch the last stage / end of map
      especially, where entity indices are highest)
- [ ] boss counters and breakables still update live HP
- [ ] if any button is inert, check whether its index is above 2048 before blaming the profile

### B4. Feedback and votes (unchanged, sanity only)

- [ ] `!suggest test` and `!bug test` post to Discord with map / round / time / team / class, and land in
      `logs/rlze_feedback.log`
- [ ] the webhook URL appears in neither the log file nor the console output
- [ ] `!votekick` on a 3-player server fails the minimum-yes gate instead of passing

### B5. Round flow (unchanged, sanity only)

- [ ] infection → Alpha replacement after a zombie disconnects → win/lose check still fires
- [ ] `errors_*.log` has no new lines after a full round

## C. Deploy / release

- [ ] `rm cfg/sourcemod/redline_ze_*.cfg` on the VPS so new defaults regenerate
- [ ] upload `scripting/` and `configs/redline_ze/`; `feedback.cfg` untouched (not in git)
- [ ] compile all 7 on the VPS with `spcomp64 -E` into `../plugins/`
- [ ] `sm plugins reload` / map change: 7 plugins Running, `cfg/sourcemod/redline_ze_*.cfg` regenerated
- [ ] on the VPS, `git ls-files addons/sourcemod/configs/redline_ze/feedback.cfg` still returns nothing
- [ ] run [`RELEASE_TEST.md`](../RELEASE_TEST.md) end to end before tagging
