#!/usr/bin/env bash
# run_audit.sh - one-command, read-only Redline ZE map audit.
#
#   tools/audit/run_audit.sh            # collect from the VPS (batches of 5) + write audit/*.md, audit/results.csv
#   tools/audit/run_audit.sh --report   # only rebuild the reports from audit/raw/*.json
#   tools/audit/run_audit.sh --collect  # only collect audit/raw/*.json
#   MAPS="ze_nuke_v2_tf2 ze_mario_tower_v4_tf2" tools/audit/run_audit.sh   # subset
#
# Nothing is written on the VPS: bsp_extract.py is piped over ssh into the VPS venv python (which has `vpk`)
# and prints JSON. Env overrides: SSH_HOST, REMOTE_PY, REMOTE_TOOLS, TF2_ROOT, MAPS_DIR, CSS_VPK, FASTDL,
# ORIG_DIRS (space separated dirs holding the original CS:S BSPs), PY (local python).
set -euo pipefail
cd "$(dirname "$0")/../.."

SSH_HOST=${SSH_HOST:-tf2-vps}
REMOTE_PY=${REMOTE_PY:-'~/redline-ze/.venv/bin/python'}
REMOTE_TOOLS=${REMOTE_TOOLS:-'~/redline-ze/tools'}
TF2_ROOT=${TF2_ROOT:-'~/tf2server'}
MAPS_DIR=${MAPS_DIR:-'~/tf2server/tf/maps'}
CSS_VPK=${CSS_VPK:-'~/css_assets/cstrike/cstrike_pak_dir.vpk'}
FASTDL=${FASTDL:-/var/www/html/tf}
ORIG_DIRS=${ORIG_DIRS:-'~/raw_css_maps ~/port_work/zm ~/port_work/best_korea'}
PY=${PY:-python}
RAW=audit/raw

if [[ "${1:-}" != "--report" ]]; then
    mkdir -p "$RAW"
    # map list + original CS:S BSP for each (name without _tf2), resolved on the VPS
    mapfile -t SPECS < <(ssh -o BatchMode=yes "$SSH_HOST" "
        cd $MAPS_DIR && for f in ze_*.bsp zm_*.bsp; do
            n=\${f%.bsp}; base=\${n%_tf2}; base=\${base/_tf2_/_}; o=''
            for d in $ORIG_DIRS; do [ -f \"\$d/\$base.bsp\" ] && { o=\"\$d/\$base.bsp\"; break; }; done
            if [ -n \"\$o\" ]; then echo \"$MAPS_DIR/\$f=\$o\"; else echo \"$MAPS_DIR/\$f\"; fi
        done")
    if [[ -n "${MAPS:-}" ]]; then
        keep=()
        for s in "${SPECS[@]}"; do
            n=$(basename "${s%%=*}" .bsp)
            [[ " $MAPS " == *" $n "* ]] && keep+=("$s")
        done
        SPECS=("${keep[@]}")
    fi
    total=${#SPECS[@]}
    echo "Auditing $total map(s) in batches of 5"
    for ((i = 0; i < total; i += 5)); do
        batch=("${SPECS[@]:i:5}")
        batch_names=()
        for s in "${batch[@]}"; do
            batch_names+=("$(basename "${s%%=*}" .bsp)")
        done
        echo "-- batch $((i / 5 + 1)): ${batch_names[*]}"
        remote_args="$(printf ' %q' "${batch[@]}")"
        ssh -o BatchMode=yes "$SSH_HOST" "$REMOTE_PY - --tools $REMOTE_TOOLS --tf2 $TF2_ROOT --css-vpk $CSS_VPK --fastdl $FASTDL$remote_args" \
            < tools/audit/bsp_extract.py | while IFS= read -r line; do
                n=$(printf '%s' "$line" | "$PY" -c 'import json,sys; print(json.loads(sys.stdin.read())["map"])')
                if [[ ! "$n" =~ ^[A-Za-z0-9_.-]+$ || "$n" == "." || "$n" == ".." ]]; then
                    echo "[!] Refusing unsafe map name from remote output: $n" >&2
                    exit 1
                fi
                printf '%s\n' "$line" > "$RAW/$n.json"
            done
        [[ "${1:-}" == "--collect" ]] || "$PY" tools/audit/report.py --status "${batch_names[@]}"
    done
fi
[[ "${1:-}" == "--collect" ]] || "$PY" tools/audit/report.py
