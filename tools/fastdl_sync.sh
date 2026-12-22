#!/usr/bin/env bash
# tools/fastdl_sync.sh - keep the FastDL maps/*.bsp.bz2 in step with the live maps/*.bsp
#
# For every map BSP (or the maps named on the command line) it checks that `bzip2 -dc <map>.bsp.bz2`
# has the same md5 as the BSP. A missing or stale .bz2 is rebuilt with bzip2 -9 into a temp file and
# moved into place, so a half-written archive is never served. One line per map: OK, REBUILT or STALE.
#
#   tools/fastdl_sync.sh                         # every ze_/zm_ map in the live maps dir
#   tools/fastdl_sync.sh ze_nuke_v2_tf2 ...      # only these maps
#   tools/fastdl_sync.sh --check                 # report only, never write; exit 1 if any map is stale
#   tools/fastdl_sync.sh --maps-dir DIR --fastdl-dir DIR ...   # e.g. a staging copy
#
# Run it after anything changes a BSP: a port (tools/port_map.sh calls it), an entity patch
# (tools/entity_patches/README.md), a deploy.
set -euo pipefail

# Defaults: the live VPS paths, same as tools/port_map.sh
MAPS_DIR="$HOME/tf2server/tf/maps"
FASTDL_MAPS_DIR="/var/www/html/tf/maps"
CHECK_ONLY=0
NAMES=()

while [ "$#" -gt 0 ]; do
    case "$1" in
        --check)      CHECK_ONLY=1; shift ;;
        --maps-dir)   MAPS_DIR="$2"; shift 2 ;;
        --fastdl-dir) FASTDL_MAPS_DIR="$2"; shift 2 ;;
        -h|--help)    sed -n '2,15p' "$0"; exit 0 ;;
        -*)           echo "[!] unknown option: $1" >&2; exit 2 ;;
        *)            n="$(basename "$1")"; NAMES+=("${n%.bsp}"); shift ;;
    esac
done

if [ ! -d "$MAPS_DIR" ]; then
    echo "[!] maps dir not found: $MAPS_DIR" >&2
    exit 2
fi
if [ ! -d "$FASTDL_MAPS_DIR" ]; then
    echo "[!] FastDL maps dir not found: $FASTDL_MAPS_DIR" >&2
    exit 2
fi

if [ "${#NAMES[@]}" -eq 0 ]; then
    shopt -s nullglob
    for f in "$MAPS_DIR"/ze_*.bsp "$MAPS_DIR"/zm_*.bsp; do
        n="$(basename "$f")"
        NAMES+=("${n%.bsp}")
    done
    shopt -u nullglob
fi

active_tmp=""
cleanup_tmp() {
    if [ -n "$active_tmp" ] && [ -e "$active_tmp" ]; then
        rm -f "$active_tmp"
    fi
}
trap cleanup_tmp EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

n_ok=0; n_rebuilt=0; n_stale=0; n_err=0
for name in "${NAMES[@]}"; do
    bsp="$MAPS_DIR/$name.bsp"
    bz2="$FASTDL_MAPS_DIR/$name.bsp.bz2"
    if [ ! -f "$bsp" ]; then
        echo "ERROR    $name  (no $bsp)"
        n_err=$((n_err + 1))
        continue
    fi
    want="$(md5sum < "$bsp" | cut -d' ' -f1)"
    have="missing"
    if [ -f "$bz2" ]; then
        have="$(bzip2 -dc "$bz2" 2>/dev/null | md5sum | cut -d' ' -f1)" || have="unreadable"
    fi
    if [ "$have" = "$want" ]; then
        echo "OK       $name  bsp=$want bz2=$have"
        n_ok=$((n_ok + 1))
        continue
    fi
    if [ "$CHECK_ONLY" -eq 1 ]; then
        echo "STALE    $name  bsp=$want bz2=$have"
        n_stale=$((n_stale + 1))
        continue
    fi
    tmp="$bz2.tmp.$$"
    active_tmp="$tmp"
    if ! bzip2 -9 -k -c "$bsp" > "$tmp"; then
        echo "ERROR    $name  bzip2 failed"
        rm -f "$tmp"
        active_tmp=""
        n_err=$((n_err + 1))
        continue
    fi
    got="$(bzip2 -dc "$tmp" | md5sum | cut -d' ' -f1)"
    if [ "$got" != "$want" ]; then
        echo "ERROR    $name  rebuilt archive does not unpack to the BSP"
        rm -f "$tmp"
        active_tmp=""
        n_err=$((n_err + 1))
        continue
    fi
    chmod 644 "$tmp"
    mv -f "$tmp" "$bz2"
    active_tmp=""
    echo "REBUILT  $name  bsp=$want bz2=$got (was $have)"
    n_rebuilt=$((n_rebuilt + 1))
done

echo "fastdl_sync: ${#NAMES[@]} map(s): $n_ok OK, $n_rebuilt REBUILT, $n_stale STALE, $n_err ERROR"
[ "$n_err" -eq 0 ] && [ "$n_stale" -eq 0 ]
