#!/usr/bin/env bash
# run_audit.sh - one-command, read-only Redline ZE map audit.
#
#   tools/audit/run_audit.sh            # collect from the VPS (batches of 5) + write audit/*.md, audit/results.csv
#   tools/audit/run_audit.sh --report   # only rebuild the reports from audit/raw/*.json
#   tools/audit/run_audit.sh --collect  # only collect audit/raw/*.json
#   MAPS="ze_nuke_v2_tf2 ze_mario_tower_v4_tf2" tools/audit/run_audit.sh   # subset
#
# Both halves are the Go toolchain: `rlze audit-collect` runs on the VPS (a
# linux/amd64 build is cross-compiled here and cached under REMOTE_BIN, which is
# the only thing written there - never inside the game dir) and
# `rlze audit-report` runs locally. The game dir itself is only ever read.
#
# Env overrides: SSH_HOST, REMOTE_BIN, TF2_ROOT, MAPS_DIR, CSS_VPK, FASTDL,
# ORIG_DIRS (space separated dirs holding the original CS:S BSPs), GO (go binary).
set -euo pipefail
cd "$(dirname "$0")/../.."

SSH_HOST=${SSH_HOST:-tf2-vps}
REMOTE_BIN=${REMOTE_BIN:-/tmp/rlze-audit}
TF2_ROOT=${TF2_ROOT:-'~/tf2server'}
MAPS_DIR=${MAPS_DIR:-'~/tf2server/tf/maps'}
CSS_VPK=${CSS_VPK:-'~/css_assets/cstrike/cstrike_pak_dir.vpk'}
FASTDL=${FASTDL:-/var/www/html/tf}
ORIG_DIRS=${ORIG_DIRS:-'~/raw_css_maps ~/port_work/zm ~/port_work/best_korea'}
GO=${GO:-go}
RAW=audit/raw

sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# build_local compiles rlze for this machine (report half).
build_local() {
    (cd tools/rlze-go && "$GO" build -o rlze .)
}

# install_remote cross-compiles rlze for the VPS and uploads it only when the
# cached copy differs.
install_remote() {
    local out=tools/rlze-go/rlze-linux-amd64 want got
    (cd tools/rlze-go && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 "$GO" build -trimpath -o rlze-linux-amd64 .)
    want=$(sha256 "$out" | cut -d' ' -f1)
    got=$(ssh -o BatchMode=yes "$SSH_HOST" "sha256sum $REMOTE_BIN 2>/dev/null | cut -d' ' -f1" || true)
    if [[ "$want" != "$got" ]]; then
        echo "-- uploading rlze to $SSH_HOST:$REMOTE_BIN"
        ssh -o BatchMode=yes "$SSH_HOST" "cat > $REMOTE_BIN.tmp" < "$out"
        ssh -o BatchMode=yes "$SSH_HOST" "chmod +x $REMOTE_BIN.tmp && mv -f $REMOTE_BIN.tmp $REMOTE_BIN"
    fi
}

# mapname pulls the leading "map" key out of a collected document.
mapname() { sed -n 's/^{"map": "\([^"]*\)".*/\1/p'; }

if [[ "${1:-}" != "--report" ]]; then
    build_local
    install_remote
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
        echo "-- batch $((i / 5 + 1)): $(for s in "${batch[@]}"; do basename "${s%%=*}" .bsp; done | tr '\n' ' ')"
        ssh -o BatchMode=yes "$SSH_HOST" "$REMOTE_BIN audit-collect --tf2 $TF2_ROOT --css-vpk $CSS_VPK --fastdl $FASTDL ${batch[*]}" \
            | while IFS= read -r line; do
                n=$(printf '%s' "$line" | mapname)
                [[ -n "$n" ]] || { echo "rlze: no map name in document" >&2; exit 1; }
                printf '%s\n' "$line" > "$RAW/$n.json"
            done
        [[ "${1:-}" == "--collect" ]] || tools/rlze-go/rlze audit-report --status $(for s in "${batch[@]}"; do basename "${s%%=*}" .bsp; done)
    done
fi
[[ "${1:-}" == "--collect" ]] || { build_local; tools/rlze-go/rlze audit-report; }
