#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Deploys kappe.pro (this folder) to the Cloudflare Pages project "kappe".
#
#   ./site/deploy.sh
#
# The version is MARKETING_VERSION in app/project.yml. The DMG the download buttons point to,
# site/download/Kappe-<version>.dmg, is not in git (*.dmg): when it is missing it is fetched from the
# v<version> GitHub release of vissor-de/kappe. Needs gh (signed in) and npx (wrangler).
set -euo pipefail

SITE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$SITE")"
VERSION="$(sed -nE 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([0-9][0-9A-Za-z.]*)"?[[:space:]]*$/\1/p' "$ROOT/app/project.yml" | head -1)"
[[ -n "$VERSION" ]] || { echo "No MARKETING_VERSION in app/project.yml" >&2; exit 1; }
DMG="Kappe-${VERSION}.dmg"

if [[ ! -f "$SITE/download/$DMG" ]]; then
  echo "Fetching $DMG from the v$VERSION release ..."
  gh release download "v$VERSION" --repo vissor-de/kappe --pattern "$DMG" --dir "$SITE/download"
fi

# The pages must link the DMG of this version (a new release needs the links updated first).
if ! grep -rqF --include='*.html' "/download/$DMG" "$SITE"; then
  echo "No page links /download/$DMG: update the download links to version $VERSION first." >&2
  exit 1
fi
STALE="$(find "$SITE/download" -name 'Kappe-*.dmg' ! -name "$DMG" -print)"
[[ -z "$STALE" ]] || echo "Note: older DMGs in site/download are deployed too: $STALE"

# Deploy a copy without this script and other files that are not part of the site.
STAGE="$(mktemp -d -t kappe-site)"
trap 'rm -rf "$STAGE"' EXIT
rsync -a --exclude 'deploy.sh' --exclude '.DS_Store' "$SITE/" "$STAGE/site/"
cd "$STAGE"
npx wrangler pages deploy site --project-name kappe --branch main
