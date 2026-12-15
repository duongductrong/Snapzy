#!/bin/bash
# update-appcast.sh - Prepends a new <item> to appcast.xml for Sparkle updates
# Usage: ./scripts/update-appcast.sh <version> <build_number> <dmg_path> [appcast_file] [ed_signature] [release_notes_html] [channel]
#
# Example:
#   ./scripts/update-appcast.sh "1.2.3" "42" "build/Snapzy-v1.2.3.dmg" "appcast.xml" "abc123..." "<h3>Features</h3><ul><li>New feature</li></ul>" "beta"
#
# The release_notes_html argument should contain the inner HTML for the release notes
# (everything inside the <body> tag). A default style block is automatically prepended.
# channel: optional Sparkle channel name (e.g. "beta"). Empty = default (stable) channel.

set -euo pipefail

VERSION="${1:?Usage: update-appcast.sh <version> <build_number> <dmg_path> [appcast_file] [ed_signature] [release_notes_html] [channel]}"
BUILD_NUMBER="${2:?Usage: update-appcast.sh <version> <build_number> <dmg_path> [appcast_file] [ed_signature] [release_notes_html] [channel]}"
DMG_PATH="${3:?Usage: update-appcast.sh <version> <build_number> <dmg_path> [appcast_file] [ed_signature] [release_notes_html] [channel]}"
APPCAST_FILE="${4:-appcast.xml}"
ED_SIGNATURE="${5:-}"
RELEASE_NOTES_HTML="${6:-}"
CHANNEL="${7:-}"

if [ ! -f "$DMG_PATH" ]; then
  echo "::error::DMG file not found: $DMG_PATH"
  exit 1
fi

if [ ! -f "$APPCAST_FILE" ]; then
  echo "::error::Appcast file not found: $APPCAST_FILE"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Detect minimum macOS system version
get_minimum_macos_version() {
  local app_plist="build/Snapzy.app/Contents/Info.plist"
  local proj_file="Snapzy.xcodeproj/project.pbxproj"
  local resolved_version=""
  local source=""

  # 1. Try to read from compiled app bundle Info.plist (macOS only via plutil)
  if [ -f "$app_plist" ] && command -v plutil >/dev/null 2>&1; then
    resolved_version=$(plutil -extract LSMinimumSystemVersion raw -o - "$app_plist" 2>/dev/null || echo "")
    source="build/Snapzy.app/Contents/Info.plist"
  fi

  # 2. Try to read from compiled app bundle Info.plist (macOS only via PlistBuddy)
  if [ -z "$resolved_version" ] && [ -f "$app_plist" ] && [ -f "/usr/libexec/PlistBuddy" ]; then
    resolved_version=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$app_plist" 2>/dev/null || echo "")
    source="build/Snapzy.app/Contents/Info.plist (PlistBuddy)"
  fi

  # 3. Fallback: Parse MACOSX_DEPLOYMENT_TARGET from pbxproj file
  if [ -z "$resolved_version" ] && [ -f "$proj_file" ]; then
    resolved_version=$(grep -m 1 "MACOSX_DEPLOYMENT_TARGET =" "$proj_file" | cut -d'=' -f2 | tr -d ' ;"\t\r' 2>/dev/null || echo "")
    source="Snapzy.xcodeproj/project.pbxproj"
  fi

  # 4. Final Fallback: hardcoded default
  if [ -z "$resolved_version" ]; then
    resolved_version="13.0"
    source="Default Fallback"
  fi

  # Validation: must be semantic format (digits and dots only)
  if [[ ! "$resolved_version" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
    echo "::warning::Detected invalid macOS version string: '$resolved_version' from $source. Using default '13.0'." >&2
    resolved_version="13.0"
    source="Default (Validation Failed)"
  fi

  echo "Detected minimum macOS version: $resolved_version (Source: $source)" >&2
  echo "$resolved_version"
}

MIN_MACOS_VERSION=$(get_minimum_macos_version)

# Get file size in bytes
if [[ "$OSTYPE" == "darwin"* ]]; then
  FILE_SIZE=$(stat -f%z "$DMG_PATH")
else
  FILE_SIZE=$(stat -c%s "$DMG_PATH")
fi

# Generate RFC 2822 date
PUB_DATE=$(date -u '+%a, %d %b %Y %H:%M:%S +0000')

# Download URL
DOWNLOAD_URL="https://github.com/duongductrong/Snapzy/releases/download/v${VERSION}/Snapzy-v${VERSION}.dmg"

# Idempotency check: if an item for this exact (version, build) already exists,
# keep it when all release attributes match and fail fast if anything differs.
set +e
python3 - "$APPCAST_FILE" "$VERSION" "$BUILD_NUMBER" "$CHANNEL" "$MIN_MACOS_VERSION" "$DOWNLOAD_URL" "$FILE_SIZE" "$ED_SIGNATURE" <<'PY'
import sys
import xml.etree.ElementTree as ET

appcast_path, version, build, channel, min_os, url, length, signature = sys.argv[1:9]
NS_URL = "http://www.andymatuschak.org/xml-namespaces/sparkle"
NS = {"sparkle": NS_URL}
ED_SIG_ATTR = f"{{{NS_URL}}}edSignature"

try:
    tree = ET.parse(appcast_path)
except ET.ParseError as exc:
    print(f"::error::Failed to parse {appcast_path}: {exc}", file=sys.stderr)
    sys.exit(1)

matches = []
for item in tree.findall("./channel/item"):
    item_ver = (item.findtext("sparkle:shortVersionString", namespaces=NS) or "").strip()
    item_bld = (item.findtext("sparkle:version", namespaces=NS) or "").strip()
    if item_ver == version and item_bld == build:
        matches.append(item)

if len(matches) > 1:
    print(
        f"::error::Appcast {appcast_path} already contains {len(matches)} duplicate items for v{version} (build {build})",
        file=sys.stderr,
    )
    sys.exit(1)

if len(matches) == 1:
    item = matches[0]
    existing_channel = (item.findtext("sparkle:channel", namespaces=NS) or "").strip()
    existing_min_os = (item.findtext("sparkle:minimumSystemVersion", namespaces=NS) or "").strip()
    enclosure = item.find("enclosure")
    existing_url = (enclosure.get("url") or "").strip() if enclosure is not None else ""
    existing_length = (enclosure.get("length") or "").strip() if enclosure is not None else ""
    existing_sig = (enclosure.get(ED_SIG_ATTR) or "").strip() if enclosure is not None else ""

    diffs = []
    for field, got, want in [
        ("channel", existing_channel, channel),
        ("minimumSystemVersion", existing_min_os, min_os),
        ("enclosure.url", existing_url, url),
        ("enclosure.length", existing_length, length),
        ("enclosure.edSignature", existing_sig, signature),
    ]:
        if got != want:
            diffs.append(f"{field}: existing='{got}' != expected='{want}'")

    if diffs:
        print(
            f"::error::Existing appcast item for v{version} (build {build}) does not match current artifact: "
            + "; ".join(diffs),
            file=sys.stderr,
        )
        sys.exit(1)

    print(f"Appcast already contains identical item for v{version} (build {build}); skipping update (idempotent)")
    sys.exit(10)

sys.exit(0)
PY
IDEMPOTENCY_RC=$?
set -e

if [ "$IDEMPOTENCY_RC" -eq 10 ]; then
  exit 0
elif [ "$IDEMPOTENCY_RC" -ne 0 ]; then
  exit "$IDEMPOTENCY_RC"
fi

if [ -f "${SCRIPT_DIR}/validate-build-number.sh" ]; then
  bash "${SCRIPT_DIR}/validate-build-number.sh" "$VERSION" "$BUILD_NUMBER" "$APPCAST_FILE"
fi

# Default release notes if none provided
if [ -z "$RELEASE_NOTES_HTML" ]; then
  RELEASE_NOTES_HTML="<h3>🔧 Maintenance</h3><ul><li>Bug fixes and improvements</li></ul>"
fi

# Common style block for release notes
STYLE_BLOCK='<style>:root { color-scheme: light dark; } body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Helvetica, Arial, sans-serif; font-size: 13px; line-height: 1.5; padding: 8px 16px; } h3 { font-size: 14px; margin: 12px 0 6px; } ul { padding-left: 20px; margin: 4px 0; } li { margin: 3px 0; }</style>'

# Build the new <item> block into a temp file
ITEM_FILE="${APPCAST_FILE}.item.tmp"
trap 'rm -f "$ITEM_FILE" "${ITEM_FILE}.awk" "${APPCAST_FILE}.tmp"' EXIT
cat > "$ITEM_FILE" << EOF
    <item>
      <title>Version ${VERSION}</title>
      <sparkle:version>${BUILD_NUMBER}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${MIN_MACOS_VERSION}</sparkle:minimumSystemVersion>
      <pubDate>${PUB_DATE}</pubDate>
      <description><![CDATA[
        ${STYLE_BLOCK}
        ${RELEASE_NOTES_HTML}
      ]]></description>
      <enclosure
        url="${DOWNLOAD_URL}"
        sparkle:edSignature="${ED_SIGNATURE}"
        length="${FILE_SIZE}"
        type="application/octet-stream"/>
    </item>
EOF

# Tag the item with a Sparkle channel (stable items stay untagged = default channel)
if [ -n "$CHANNEL" ]; then
  awk -v ch="$CHANNEL" '{print} /<title>/ && !done {print "      <sparkle:channel>" ch "</sparkle:channel>"; done=1}' "$ITEM_FILE" > "${ITEM_FILE}.awk" && mv "${ITEM_FILE}.awk" "$ITEM_FILE"
fi

# Insert new item after the <language> line (before existing items)
# Find the line number of <language> and insert after it
LANG_LINE=$(grep -n '<language>' "$APPCAST_FILE" | head -1 | cut -d: -f1 || echo "")

if [ -z "$LANG_LINE" ]; then
  echo "::error::Could not find <language> tag in $APPCAST_FILE"
  exit 1
fi

{
  head -n "$LANG_LINE" "$APPCAST_FILE"
  cat "$ITEM_FILE"
  tail -n +"$((LANG_LINE + 1))" "$APPCAST_FILE"
} > "${APPCAST_FILE}.tmp"

# Verify generated XML parses cleanly and contains the new release exactly once
python3 - "${APPCAST_FILE}.tmp" "$VERSION" "$BUILD_NUMBER" <<'PY'
import sys
import xml.etree.ElementTree as ET

path, version, build = sys.argv[1:4]
NS = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}

try:
    tree = ET.parse(path)
except ET.ParseError as exc:
    print(f"::error::Generated appcast XML is invalid: {exc}", file=sys.stderr)
    sys.exit(1)

ver_count = 0
bld_count = 0
for item in tree.findall("./channel/item"):
    item_ver = (item.findtext("sparkle:shortVersionString", namespaces=NS) or "").strip()
    item_bld = (item.findtext("sparkle:version", namespaces=NS) or "").strip()
    if item_ver == version:
        ver_count += 1
    if item_bld == build:
        bld_count += 1

if ver_count != 1 or bld_count != 1:
    print(
        f"::error::Post-update verification failed for v{version} (build {build}): "
        f"version_count={ver_count}, build_count={bld_count}",
        file=sys.stderr,
    )
    sys.exit(1)
PY

mv "${APPCAST_FILE}.tmp" "$APPCAST_FILE"
rm -f "$ITEM_FILE"

echo "Updated $APPCAST_FILE with v${VERSION} (build ${BUILD_NUMBER}, size ${FILE_SIZE} bytes)"
