#!/bin/bash
# Adds one Tabler outline icon to App/Assets.xcassets/Icons/ as a template vector PDF.
# Usage: scripts/add-icon.sh NAME [filled]   (e.g. scripts/add-icon.sh camera)
# "filled" takes Tabler's filled variant and stores it as NAME-filled.
# Use in code: Icon("camera", size: 16)
# Needs: npm (to fetch @tabler/icons once) and Xcode's swift (for scripts/svg2pdf.swift).
set -euo pipefail

TABLER_VERSION="3.55.0"
STROKE="${KAPPE_ICON_STROKE:-1.75}"   # design/tokens.json icon.stroke; the toast check uses 2.25

NAME="${1:-}"
if [[ -z "$NAME" ]]; then echo "usage: $0 NAME" >&2; exit 2; fi

APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ICONS_DIR="$APP_DIR/App/Assets.xcassets/Icons"
CACHE="${HOME}/Library/Caches/kappe-build/tabler-icons-${TABLER_VERSION}"


if [[ ! -d "$CACHE/package/icons/outline" ]]; then
  command -v npm >/dev/null || { echo "npm not found" >&2; exit 1; }
  echo "Fetching @tabler/icons@${TABLER_VERSION} ..."
  mkdir -p "$CACHE"
  ( cd "$CACHE" && npm pack "@tabler/icons@${TABLER_VERSION}" --silent >/dev/null && tar xzf "tabler-icons-${TABLER_VERSION}.tgz" )
fi

STYLE="${2:-outline}"
SVG="$CACHE/package/icons/${STYLE}/${NAME}.svg"
[[ -f "$SVG" ]] || { echo "No Tabler ${STYLE} icon named '${NAME}'." >&2; exit 1; }
[[ "$STYLE" == "filled" ]] && NAME="${NAME}-filled"
# KAPPE_ICON_SUFFIX names a variant with another stroke, e.g. check-bold.
NAME="${NAME}${KAPPE_ICON_SUFFIX:-}"

mkdir -p "$ICONS_DIR"
if [[ ! -f "$ICONS_DIR/Contents.json" ]]; then
  cat > "$ICONS_DIR/Contents.json" <<'JSON'
{
  "info" : { "author" : "xcode", "version" : 1 },
  "properties" : { "provides-namespace" : true }
}
JSON
fi

SET="$ICONS_DIR/${NAME}.imageset"
mkdir -p "$SET"
TMP="$(mktemp -t kappe-icon).svg"
# Tabler draws with currentColor and stroke 2; templates need black, Kappe uses stroke 1.75.
sed -e 's/currentColor/#000000/g' -e "s/stroke-width=\"2\"/stroke-width=\"${STROKE}\"/g" "$SVG" > "$TMP"
# Tabler's 24 x 24 viewBox becomes a 24 x 24 pt vector PDF.
swift "$APP_DIR/scripts/svg2pdf.swift" "$TMP" "$SET/${NAME}.pdf" 24
rm -f "$TMP"

cat > "$SET/Contents.json" <<JSON
{
  "images" : [ { "filename" : "${NAME}.pdf", "idiom" : "universal" } ],
  "info" : { "author" : "xcode", "version" : 1 },
  "properties" : { "preserves-vector-representation" : true, "template-rendering-intent" : "template" }
}
JSON
echo "Added Icons/${NAME} -> $SET"
