#!/usr/bin/env bash
set -euo pipefail

SPCOMP="${SPCOMP_PATH:-spcomp64}"
SM_INC="${SM_INCLUDE_PATH:-}"
OUT_DIR="addons/sourcemod/plugins"
mkdir -p "$OUT_DIR"

INC_ARGS=(-i"addons/sourcemod/scripting/include")
if [ -n "$SM_INC" ]; then
  INC_ARGS=(-i"$SM_INC" "${INC_ARGS[@]}")
fi

shopt -s nullglob
SOURCES=(addons/sourcemod/scripting/rlze_*.sp)
if [ ${#SOURCES[@]} -eq 0 ]; then
  echo "No SourcePawn plugin sources found." >&2
  exit 1
fi

for sp in "${SOURCES[@]}"; do
  name=$(basename "$sp" .sp)
  echo "-> Building ${name}.smx"
  "$SPCOMP" "$sp" "${INC_ARGS[@]}" -o"${OUT_DIR}/${name}.smx" -E
done

echo "All Redline ZE modules compiled cleanly into ${OUT_DIR}/"
