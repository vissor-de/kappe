#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Deploys kappe.pro (this folder) to the Cloudflare Pages project "kappe".
#
#   ./site/deploy.sh
#
# The version is MARKETING_VERSION in app/project.yml. The DMG the download buttons point to,
# site/download/Kappe-<version>.dmg, is not in git (*.dmg): when it is missing it is fetched from the
# v<version> GitHub release of vissor-de/kappe. Before deploying, appcast.xml is checked against that DMG.
# Needs gh (signed in), npx (wrangler) and python3 with cryptography.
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
# The update feed (SUFeedURL https://kappe.pro/appcast.xml) must offer this version: its URL, length and
# minimum macOS, and an EdDSA signature that verifies against the DMG with the public key the app trusts
# (SUPublicEDKey in app/project.yml). Needs python3 with the cryptography package; no private key involved.
python3 - "$SITE/appcast.xml" "$SITE/download/$DMG" "$ROOT/app/project.yml" "$VERSION" <<'PY' || { echo "appcast.xml check failed: deploy stopped." >&2; exit 1; }
import base64, os, re, sys, xml.etree.ElementTree as ET
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
feed, dmg, project, version = sys.argv[1:]
S = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
yml = open(project).read()
key = re.search(r"^\s*SUPublicEDKey:\s*(\S+)", yml, re.M).group(1)
min_os = re.search(r"^\s*MACOSX_DEPLOYMENT_TARGET:\s*\"?([0-9.]+)", yml, re.M).group(1)
items = [i for i in ET.parse(feed).getroot().iter("item") if i.findtext(S + "shortVersionString") == version]
if not items:
    sys.exit(f"appcast.xml has no item for {version}")
item = items[0]
enclosure = item.find("enclosure")
url = f"https://kappe.pro/download/Kappe-{version}.dmg"
problems = []
if enclosure.get("url") != url:
    problems.append(f"url is {enclosure.get('url')}, expected {url}")
if int(enclosure.get("length", -1)) != os.path.getsize(dmg):
    problems.append(f"length is {enclosure.get('length')}, the DMG has {os.path.getsize(dmg)} bytes")
if item.findtext(S + "minimumSystemVersion") != min_os:
    problems.append(f"minimumSystemVersion is {item.findtext(S + 'minimumSystemVersion')}, the app needs {min_os}")
try:
    Ed25519PublicKey.from_public_bytes(base64.b64decode(key)).verify(
        base64.b64decode(enclosure.get(S + "edSignature", "")), open(dmg, "rb").read())
except Exception:
    problems.append("the EdDSA signature does not verify against the DMG with SUPublicEDKey")
if problems:
    sys.exit("appcast.xml: " + "; ".join(problems))
print(f"appcast.xml: {version} OK (url, length, minimum macOS {min_os}, signature)")
PY

STALE="$(find "$SITE/download" -name 'Kappe-*.dmg' ! -name "$DMG" -print)"
[[ -z "$STALE" ]] || echo "Note: older DMGs in site/download are deployed too: $STALE"

# Deploy a copy without this script, the functions and other files that are not static pages.
STAGE="$(mktemp -d -t kappe-site)"
trap 'rm -rf "$STAGE"' EXIT
rsync -a --exclude 'deploy.sh' --exclude 'functions' --exclude '.DS_Store' "$SITE/" "$STAGE/site/"
# Pages Functions (the www to apex redirect) are read from ./functions next to the deployed folder, not from inside it.
rsync -a --exclude '.DS_Store' "$SITE/functions/" "$STAGE/functions/"
cd "$STAGE"
npx wrangler pages deploy site --project-name kappe --branch main
