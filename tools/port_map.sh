#!/usr/bin/env bash
# tools/port_map.sh - CS:S Map Downloader + TF2 Porter + FastDL (+ optional Mapcycle Registrar)
set -euo pipefail

# ==============================================================================
# PATHS: defaults match the live Ubuntu VPS; override any of them from the environment,
# e.g.  TF2_DIR=/srv/tf2/tf FASTDL_MAPS_DIR=/srv/fastdl/maps bash tools/port_map.sh ze_foo
# ==============================================================================
CSS_VPK="${CSS_VPK:-$HOME/css_assets/cstrike/cstrike_pak_dir.vpk}"
RAW_MAPS_DIR="${RAW_MAPS_DIR:-$HOME/raw_css_maps}"
TF2_DIR="${TF2_DIR:-$HOME/tf2server/tf}"
FASTDL_MAPS_DIR="${FASTDL_MAPS_DIR:-/var/www/html/tf/maps}"
# ==============================================================================

if [ "$#" -lt 1 ]; then
    echo "Usage:"
    echo "  bash tools/port_map.sh <ze_mapname>            # Auto-downloads, ports & FastDLs (no mapcycle change)"
    echo "  bash tools/port_map.sh <path/to/ze_map.bsp>    # Ports an existing local .bsp"
    echo ""
    echo "Optional flags after map name:"
    echo "  --scale 0.72       Player hull/model scale (default: 0.72, 0 to disable)"
    echo "  --no-fall-dmg      Disable fall damage map-wide"
    echo "  --mapcycle         Also add the map to mapcycle.txt / nominations (off by default: the rotation is curated)"
    echo "  --force-mapcycle   Like --mapcycle, even if Tier 2 Materia items were detected"
    echo "  (other flags go to css2tf2_porter.py, e.g. --allow-servercmd VERB: review the map's commands first)"
    echo ""
    echo "Paths come from CSS_VPK, RAW_MAPS_DIR, TF2_DIR and FASTDL_MAPS_DIR (defaults: the VPS layout)."
    exit 1
fi

ARG_MAP="$1"
shift

MODE_MAPCYCLE="skip"  # opt-in: --mapcycle / --force-mapcycle
PORTER_ARGS=()

while [ "$#" -gt 0 ]; do
    case "$1" in
        --mapcycle)
            MODE_MAPCYCLE="auto"
            shift
            ;;
        --no-mapcycle)  # the default now; still accepted so old command lines keep working
            MODE_MAPCYCLE="skip"
            shift
            ;;
        --force-mapcycle)
            MODE_MAPCYCLE="force"
            shift
            ;;
        *)
            PORTER_ARGS+=("$1")
            shift
            ;;
    esac
done

mkdir -p "$RAW_MAPS_DIR"

# Accept either a local file path OR a bare CS:S map name (auto-downloads .bsp.bz2)
if [ -f "$ARG_MAP" ]; then
    INPUT_BSP="$ARG_MAP"
else
    CLEAN_NAME="$(basename "$ARG_MAP")"
    CLEAN_NAME="${CLEAN_NAME%.bz2}"
    CLEAN_NAME="${CLEAN_NAME%.bsp}"
    if [[ ! "$CLEAN_NAME" =~ ^[A-Za-z0-9_.-]+$ || "$CLEAN_NAME" == "." || "$CLEAN_NAME" == ".." ]]; then
        echo "[!] Invalid map name: '$CLEAN_NAME' (expected letters, digits, '.', '_' or '-')" >&2
        exit 2
    fi
    INPUT_BSP="$RAW_MAPS_DIR/${CLEAN_NAME}.bsp"

    if [ ! -f "$INPUT_BSP" ]; then
        BZ2_TMP="$RAW_MAPS_DIR/${CLEAN_NAME}.bsp.bz2"
        echo "[*] Downloading ${CLEAN_NAME}.bsp.bz2 from CS:S FastDL mirrors..."
        if ! curl -fL "https://main.fastdl.me/maps/${CLEAN_NAME}.bsp.bz2" -o "$BZ2_TMP" && \
           ! curl -fL "https://fastdl.unloze.com/css_ze/maps/${CLEAN_NAME}.bsp.bz2" -o "$BZ2_TMP"; then
            rm -f "$BZ2_TMP"
            echo "[!] Could not find '${CLEAN_NAME}.bsp.bz2' on public mirrors. Check exact CS:S map name!"
            exit 1
        fi
        echo "[*] Downloaded SHA-256 (record it for this map): $(sha256sum "$BZ2_TMP" | cut -d' ' -f1)"
        echo "[*] Extracting ${CLEAN_NAME}.bsp..."
        bunzip2 -f "$BZ2_TMP"
    fi
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE}")/.." && pwd)"
VENV_DIR="$REPO_ROOT/.venv"
RAW_NAME="$(basename "$INPUT_BSP" .bsp)"
OUT_NAME="${RAW_NAME}_tf2"

# 1. Auto-setup Python venv + vpk library on first run
if [ ! -x "$VENV_DIR/bin/python" ]; then
    echo "[*] Creating Python virtual environment in $VENV_DIR..."
    python3 -m venv "$VENV_DIR"
    "$VENV_DIR/bin/pip" install --require-hashes -r "$REPO_ROOT/tools/requirements-port.txt"
fi

# 2. Verify CS:S VPK & TF2 server paths exist
if [ ! -f "$CSS_VPK" ]; then
    echo "[!] CS:S VPK not found at: $CSS_VPK"
    exit 1
fi

if [ ! -d "$TF2_DIR/maps" ]; then
    echo "[!] TF2 maps folder not found at: $TF2_DIR/maps"
    exit 1
fi

if [ -d "$REPO_ROOT/configs/redline_ze/maps" ]; then
    REPO_CFG_DIR="$REPO_ROOT/configs/redline_ze/maps"
else
    REPO_CFG_DIR="$REPO_ROOT/addons/sourcemod/configs/redline_ze/maps"
fi

SERVER_CFG_DIR="$TF2_DIR/addons/sourcemod/configs/redline_ze/maps"
OUT_BSP="$TF2_DIR/maps/${OUT_NAME}.bsp"
OUT_CFG="$REPO_CFG_DIR/${OUT_NAME}.cfg"

mkdir -p "$REPO_CFG_DIR" "$SERVER_CFG_DIR"

# 3. Run binary porter + generate MapProfile .cfg
"$VENV_DIR/bin/python" "$REPO_ROOT/tools/css2tf2_porter.py" "$INPUT_BSP" \
    -o "$OUT_BSP" \
    --css-assets "$CSS_VPK" \
    --tf2-root "$(dirname "$TF2_DIR")" \
    --cfg-out "$REPO_CFG_DIR" \
    "${PORTER_ARGS[@]}"

# 4. Copy generated .cfg to live TF2 server
cp -f "$OUT_CFG" "$SERVER_CFG_DIR/${OUT_NAME}.cfg"
echo "[+] Installed live MapProfile -> $SERVER_CFG_DIR/${OUT_NAME}.cfg"

# 5. Compress .bsp.bz2 for Nginx FastDL
if [ -d "$FASTDL_MAPS_DIR" ]; then
    echo "[*] Syncing ${OUT_NAME}.bsp.bz2 for Nginx FastDL..."
    bash "$REPO_ROOT/tools/fastdl_sync.sh" --maps-dir "$TF2_DIR/maps" --fastdl-dir "$FASTDL_MAPS_DIR" "$OUT_NAME"
    echo "[+] FastDL ready -> $FASTDL_MAPS_DIR/${OUT_NAME}.bsp.bz2"
else
    echo "[!] Skipped FastDL .bz2 (FASTDL_MAPS_DIR '$FASTDL_MAPS_DIR' not found)"
fi

# 6. Auto-register in mapcycle.txt & nominations maplists (idempotent, CRLF-safe)
register_in_list() {
    local list_file="$1"
    mkdir -p "$(dirname "$list_file")"
    touch "$list_file"
    sed -i 's/\r$//' "$list_file"
    if grep -qxF "$OUT_NAME" "$list_file"; then
        echo "    [=] Already in $(basename "$list_file"): $OUT_NAME"
    else
        # Ensure file ends with a newline before appending
        if [ -s "$list_file" ] && [ "$(tail -c 1 "$list_file" | wc -l)" -eq 0 ]; then
            echo "" >> "$list_file"
        fi
        echo "$OUT_NAME" >> "$list_file"
        echo "    [+] Added to $list_file: $OUT_NAME"
    fi
}

IS_TIER2=0
if grep -q "Classification: Tier 2" "$OUT_CFG" 2>/dev/null; then
    IS_TIER2=1
fi

if [ "$MODE_MAPCYCLE" = "skip" ]; then
    echo "[*] Not added to mapcycle/nominations (pass --mapcycle to add it once the map is playtested)."
elif [ "$IS_TIER2" -eq 1 ] && [ "$MODE_MAPCYCLE" != "force" ]; then
    echo "[!] Tier 2 (Materia) map detected — skipped public mapcycle/nominations."
    echo "    (Test privately with 'sm_map $OUT_NAME', or pass --force-mapcycle to add anyway.)"
else
    echo "[*] Registering ${OUT_NAME} in TF2 & SourceMod map lists..."
    register_in_list "$TF2_DIR/cfg/mapcycle.txt"
    register_in_list "$TF2_DIR/cfg/maplist.txt"

    # Sync legacy root files or custom adminmenu list only if your server uses them
    if [ -f "$TF2_DIR/mapcycle.txt" ]; then
        register_in_list "$TF2_DIR/mapcycle.txt"
    fi
    if [ -f "$TF2_DIR/addons/sourcemod/configs/adminmenu_maplist.ini" ]; then
        register_in_list "$TF2_DIR/addons/sourcemod/configs/adminmenu_maplist.ini"
    fi
fi

echo ""
echo "[DONE] Load in TF2 server console with: sm_map ${OUT_NAME}"
