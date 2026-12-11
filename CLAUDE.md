# Redline ZE — Claude Code guide

Zombie Escape for **64-bit TF2** on **SourceMod 1.12**. Current release: **v1.3.9**.

## Layout
- `addons/sourcemod/scripting/rlze_{core,combat,classes,mapbridge,items,votes,feedback}.sp` — the 7 plugins
- `addons/sourcemod/scripting/include/ripext*` — vendored REST in Pawn includes (rlze_feedback's Discord webhook)
- `addons/sourcemod/scripting/include/redline_ze.inc` — shared include (`RLZE_VERSION`)
- `addons/sourcemod/configs/redline_ze/maps/*.cfg` — per-map profiles
- `tools/` — CS:S→TF2 map porter (Python / shell)
- `build.sh` — local/CI build; `.github/workflows/build.yml` — CI

## Versioning
All 7 `.sp` files (`myinfo.version`, literal or `RLZE_VERSION`) and `RLZE_VERSION` in `redline_ze.inc` must carry the
same version string; README badge and "What's New" must match. Bump them together.

## Build
Always the 64-bit compiler with warnings-as-errors:

```
spcomp64 <file>.sp -i addons/sourcemod/scripting/include -o <out>.smx -E
```
`./build.sh` does this for all `rlze_*.sp` (honours `SPCOMP_PATH`, `SM_INCLUDE_PATH`).
Zero warnings is the bar.

## Remote server
- SSH alias: `ssh tf2-vps`
- Game dir: `/home/ubuntu/tf2server/tf/`
- Compiler on server: `/home/ubuntu/tf2server/tf/addons/sourcemod/scripting/spcomp64`
  (compile with `./spcomp64 ... -E -o ../plugins/<name>.smx`)
- Logs: `/home/ubuntu/tf2server/tf/addons/sourcemod/logs/`
- Plugin cvar configs (auto-generated): `tf/cfg/sourcemod/redline_ze_*.cfg`
  — delete these on a release so new defaults regenerate.

### Hard rules
- **NEVER touch `start.sh`.**
- **NEVER kill the tmux session `tf2`.**
- Don't commit `*.bsp`, `*.bz2`, `*.smx`, `*.vmf` (covered by both `.gitignore` and `.claudeignore`).
- Confirm before anything destructive on the VPS beyond the stale `redline_ze_*.cfg` wipe.
- `configs/redline_ze/feedback.cfg` holds the Discord webhook (a secret). It exists only on the VPS and is gitignored:
  never commit it, print it, or overwrite it on deploy (uploading `configs/redline_ze/` from git does not touch it).

## Deploy checklist
1. Audit versions locally (grep `version` in the 7 plugins + inc).
2. `rm cfg/sourcemod/redline_ze_*.cfg` on the VPS.
3. Upload `scripting/` and `configs/redline_ze/`.
4. Compile all 7 on the VPS with `spcomp64 -E` into `../plugins/`.
5. Check `addons/sourcemod/logs/` for errors.
