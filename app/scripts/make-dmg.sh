#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Vissor

# Builds a signed Release of Kappe and packs it into dist/Kappe-<version>.dmg, signed too.
#
#   app/scripts/make-dmg.sh
#
# The version comes from MARKETING_VERSION in app/project.yml. Needs XcodeGen and the "Kappe Development"
# certificate (app/scripts/make-signing-cert.sh; CONTRIBUTING.md "Release builds"). The window is laid out
# with dmgbuild, which writes Finder's layout file itself, so Finder is never driven and nothing shows on
# screen. dmgbuild is installed once into a private Python environment in ~/Library/Caches/kappe-build.
# Nothing is uploaded.

set -euo pipefail

IDENTITY="${KAPPE_SIGN_IDENTITY:-Kappe Development}"
DMGBUILD_VERSION="2.0.0"

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP_DIR="$ROOT/app"
OUT="$ROOT/dist"
CACHE="$HOME/Library/Caches/kappe-build"
DERIVED="$CACHE/dd"
VENV="$CACHE/dmgbuild-$DMGBUILD_VERSION"

command -v xcodegen >/dev/null || { echo "error: XcodeGen is missing. Install it with: brew install xcodegen" >&2; exit 1; }
if ! grep -q "\"$IDENTITY\"" <<< "$(security find-identity -v -p codesigning)"; then
    echo "error: the signing identity \"$IDENTITY\" is not in your keychain. Run app/scripts/make-signing-cert.sh." >&2
    exit 1
fi

# 1. Build Release, signed (project.yml signs the app, kappe-mcp and Sparkle's helpers).
echo "Building Kappe (Release)"
(cd "$APP_DIR" && xcodegen generate -q)
# Fresh products: an incremental build can keep a stale copy of kappe-mcp inside Kappe.app.
rm -rf "$DERIVED/Build/Products/Release"
xcodebuild -project "$APP_DIR/Kappe.xcodeproj" -scheme Kappe -configuration Release \
    -derivedDataPath "$DERIVED" -destination "generic/platform=macOS" -quiet build
APP="$DERIVED/Build/Products/Release/Kappe.app"
codesign --verify --deep --strict "$APP"
SIGNATURE="$(codesign -dvv "$APP" 2>&1)"
if ! grep -q "Authority=$IDENTITY" <<< "$SIGNATURE"; then
    echo "error: Kappe.app is not signed with \"$IDENTITY\"" >&2
    exit 1
fi
VERSION="$(defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString)"
BUILD="$(defaults read "$APP/Contents/Info.plist" CFBundleVersion)"
DMG="$OUT/Kappe-$VERSION.dmg"
echo "Kappe $VERSION ($BUILD), signature valid"

# 2. Background, drawn from the brand (design/dmg/), one TIFF with both resolutions for Retina.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swift "$APP_DIR/scripts/make-dmg-background.swift" "$ROOT" "$ROOT/design/dmg"
tiffutil -cathidpicheck "$ROOT/design/dmg/background.png" "$ROOT/design/dmg/background@2x.png" \
    -out "$WORK/background.tiff" 2>/dev/null

# 3. dmgbuild, in its own environment.
if [ ! -x "$VENV/bin/dmgbuild" ]; then
    echo "Installing dmgbuild $DMGBUILD_VERSION into $VENV"
    python3 -m venv "$VENV"
    "$VENV/bin/pip" install --quiet --disable-pip-version-check "dmgbuild==$DMGBUILD_VERSION"
fi

# Window 660 × 440 pt, icons at the centres make-dmg-background.swift draws around.
cat > "$WORK/settings.py" <<'PY'
import os
app = defines["app"]
format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon_locations = {"Kappe.app": (170, 194), "Applications": (490, 194)}
background = defines["background"]
window_rect = ((200, 120), (660, 440))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
include_icon_view_settings = True
arrange_by = None
grid_offset = (0, 0)
grid_spacing = 100
scroll_position = (0, 0)
label_pos = "bottom"
text_size = 13
icon_size = 112
PY

mkdir -p "$OUT"
rm -f "$DMG"
echo "Building $DMG"
"$VENV/bin/dmgbuild" -s "$WORK/settings.py" -D app="$APP" -D background="$WORK/background.tiff" "Kappe" "$DMG" >/dev/null

# 4. Sign and check the disk image.
codesign --sign "$IDENTITY" --timestamp=none "$DMG"
codesign --verify --strict "$DMG"
hdiutil verify -quiet "$DMG"

# The app inside must still pass the strict check (no Finder attributes added on the way).
MOUNT="$WORK/mount"
mkdir "$MOUNT"
hdiutil attach -nobrowse -readonly -noautoopen -quiet -mountpoint "$MOUNT" "$DMG"
STATUS=0
codesign --verify --deep --strict "$MOUNT/Kappe.app" || STATUS=$?
[ -L "$MOUNT/Applications" ] || STATUS=1
hdiutil detach -quiet "$MOUNT"
[ "$STATUS" -eq 0 ] || { echo "error: the disk image's Kappe.app or Applications link is not right" >&2; exit 1; }

echo
echo "Disk image: $DMG"
echo "Size:       $(stat -f %z "$DMG") bytes ($(du -h "$DMG" | cut -f 1))"
echo "SHA-256:    $(shasum -a 256 "$DMG" | cut -d ' ' -f 1)"
