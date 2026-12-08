#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Vissor

# Writes dist/appcast.xml for every Kappe-<version>.dmg in dist/, with Sparkle's EdDSA signatures.
#
#   app/scripts/make-appcast.sh
#
# Run app/scripts/make-dmg.sh first. Uses Sparkle's generate_appcast from the Sparkle package that the
# Xcode build resolved (or SPARKLE_BIN). The private key is read from the login keychain (Sparkle account
# "kappe"); it is never written to a file. macOS may ask once whether generate_appcast may use the key.
# Release notes: each DMG without a dist/Kappe-<version>.md gets one made from its CHANGELOG.md entry,
# and generate_appcast embeds it in the appcast.
# Nothing is uploaded: dist/appcast.xml and the DMG go to kappe.pro by hand.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/dist"
SPARKLE_BIN="${SPARKLE_BIN:-$HOME/Library/Caches/kappe-build/dd/SourcePackages/artifacts/sparkle/Sparkle/bin}"
ACCOUNT="kappe"
DOWNLOAD_PREFIX="https://kappe.pro/download/"

if [ ! -x "$SPARKLE_BIN/generate_appcast" ]; then
    echo "error: Sparkle's generate_appcast is not at $SPARKLE_BIN. Build once with app/scripts/make-dmg.sh, or set SPARKLE_BIN." >&2
    exit 1
fi
if ! ls "$OUT"/Kappe-*.dmg >/dev/null 2>&1; then
    echo "error: no Kappe-<version>.dmg in $OUT. Run app/scripts/make-dmg.sh first." >&2
    exit 1
fi

# Release notes from CHANGELOG.md ("## [1.0.0] - ..." up to the next entry, headings one level down).
for dmg in "$OUT"/Kappe-*.dmg; do
    version="$(basename "$dmg" .dmg)"; version="${version#Kappe-}"
    notes="$OUT/Kappe-$version.md"
    [ -f "$notes" ] && continue
    awk -v v="$version" '
        index($0, "## [" v "]") == 1 { on = 1; next }
        on && /^## \[/ { exit }
        on && /^\[/ { next }
        on { sub(/^### /, "## "); print }
    ' "$ROOT/CHANGELOG.md" > "$notes"
    [ -s "$notes" ] || { echo "error: CHANGELOG.md has no entry for $version" >&2; rm -f "$notes"; exit 1; }
done

# The public key the app trusts, from project.yml, must match the key in the keychain.
EXPECTED="$(sed -n 's/^ *SUPublicEDKey: *//p' "$ROOT/app/project.yml")"
ACTUAL="$("$SPARKLE_BIN/generate_keys" --account "$ACCOUNT" -p)"
if [ "$EXPECTED" != "$ACTUAL" ]; then
    echo "error: the keychain's Sparkle key ($ACTUAL) is not the one in project.yml ($EXPECTED)." >&2
    exit 1
fi

"$SPARKLE_BIN/generate_appcast" --account "$ACCOUNT" \
    --download-url-prefix "$DOWNLOAD_PREFIX" \
    --embed-release-notes \
    --link "https://kappe.pro" \
    --maximum-deltas 0 \
    -o "$OUT/appcast.xml" \
    "$OUT"

echo
echo "Appcast: $OUT/appcast.xml ($(stat -f %z "$OUT/appcast.xml") bytes)"
grep -o 'sparkle:edSignature="[^"]*"' "$OUT/appcast.xml" | sed 's/^/  /'
