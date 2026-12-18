---
name: Deploy VPS
description: Use when deploying Redline ZE to the live tf2-vps, uploading plugins or map profiles, recompiling on the server, or refreshing FastDL. Encodes the destructive-action boundaries and the post-deploy checks.
license: GPL-3.0
---

# Deploy VPS

Deploys touch a live server, so this skill is mostly about what **not** to do. It assumes the
`release-cut` step (or at least a green `main`) is already done.

## Boundaries (read before any command)

- **Confirm with the owner before deploying, restarting or stopping anything.** Say what you will deploy
  and whether the server will restart, and wait for a yes.
- **Never touch `start.sh`.** Not to edit it, not to run it, not to "restart cleanly".
- **Never kill the tmux session `tf2`.** If the server must reload, use `sm plugins reload`, `sm_map`, or
  the map's natural change — not tmux, not a process kill.
- The only pre-approved destructive action is deleting the stale auto-generated cvar configs
  (`rm cfg/sourcemod/redline_ze_*.cfg`). Anything else on the server: ask the user first.
- Never print, upload over, or commit `configs/redline_ze/feedback.cfg` — it holds the Discord webhook and
  exists only on the server.

## Paths

| What | Where |
|---|---|
| SSH alias | `tf2-vps` |
| Game dir | `/home/ubuntu/tf2server/tf/` |
| Compiler | `/home/ubuntu/tf2server/tf/addons/sourcemod/scripting/spcomp64` |
| Logs | `addons/sourcemod/logs/` |
| Cvar configs | `tf/cfg/sourcemod/redline_ze_*.cfg` |
| FastDL maps | `/var/www/html/tf/maps` |

## Step 1 — pre-flight

- Local `check_versions.py` says `Versions consistent.`; CI green on the commit you are deploying.
- Note the version you are replacing (`sm plugins list` on the server), so a rollback is a known state.
- If any **BSP** changes (port or entity patch), back up the originals to `~/rlze_map_backups/` first.

## Step 2 — back up what is live

Before anything is overwritten, copy the current plugins, sources and configs into a dated folder:

```
B=~/rlze_backup_<what>_$(date +%Y%m%d_%H%M%S); mkdir -p "$B"
cd ~/tf2server/tf/addons/sourcemod
cp -a plugins scripting configs/redline_ze "$B"/
cp -a ~/tf2server/tf/cfg/sourcemod/redline_ze_*.cfg "$B"/ 2>/dev/null || true
```

`<what>` is a short name for the change (e.g. `playtest6`). Note the folder name in your hand-off so a
rollback is one copy away.

## Step 3 — wipe the generated cvar configs

```
rm tf/cfg/sourcemod/redline_ze_*.cfg
```

This is needed and expected: the plugins regenerate them with any new defaults on load. Do not edit them by
hand instead — a stale value outlives the release that changed it.

## Step 4 — upload

Upload `addons/sourcemod/scripting/` (sources + the vendored `include/ripext*`) and
`addons/sourcemod/configs/redline_ze/`.

`feedback.cfg` is not in git, so a plain upload from a checkout cannot overwrite it — but if you use
`rsync --delete` or a manual copy, exclude it explicitly. Verify after the upload that its mtime is
unchanged.

## Step 5 — compile on the server (8 plugins, zero warnings)

```
cd ~/tf2server/tf/addons/sourcemod/scripting
for sp in rlze_*.sp; do ./spcomp64 "$sp" -E -i include -o "../plugins/${sp%.sp}.smx" || exit 1; done
```

Any warning is a failure — stop and fix locally, do not ship a warning-tolerant build. Expect exactly eight
`.smx` files, all rebuilt.

## Step 6 — load and verify

- `sm plugins list` → all 8 Redline plugins **Running**, same version, matching `RLZE_VERSION` and the README
  badge.
- `cfg/sourcemod/redline_ze_*.cfg` were regenerated (new file times).
- `addons/sourcemod/logs/errors_*.log`: no new lines since the restart.
- If `rlze_feedback` changed: `sm_rlze_feedback_test` (root) posts a test card **and** writes
  `logs/rlze_feedback.log`; the webhook URL must appear in neither.
- If any BSP changed: `bash tools/fastdl_sync.sh` and every map must print `OK` or `REBUILT`
  (`--check` only reports).

## Step 7 — hand off

Point the user at `RELEASE_TEST.md` for the manual pass. Deploy is not "done" because the plugins loaded;
it is done when the manual checklist is ticked.

## If it goes wrong

- One plugin failed to load: read `errors_*.log` for the exact line, fix, recompile, `sm plugins reload <name>`.
- A cvar config has an old value: confirm the wipe happened, then reload the plugin.
- Something worse: ask before any rollback that touches the tmux session or `start.sh`.
