#!/bin/bash
# validate-build-number.sh - Validates a release version & build number against appcast.xml
# Usage: ./scripts/validate-build-number.sh <version> <build_number> [appcast_file]
#
# Enforces that:
#   1. version is valid SemVer (X.Y.Z or X.Y.Z-beta.N)
#   2. build_number is valid Apple CFBundleVersion (1-3 dot-separated non-negative integers)
#   3. Neither version nor build_number collides with any published appcast item
#   4. Sparkle build-number ordering strictly matches SemVer ordering across BOTH
#      stable and beta channels (no silent downgrades, no skipped updates)

set -euo pipefail

VERSION_RAW="${1:?Usage: validate-build-number.sh <version> <build_number> [appcast_file]}"
BUILD_NUMBER="${2:?Usage: validate-build-number.sh <version> <build_number> [appcast_file]}"
APPCAST_FILE="${3:-appcast.xml}"

VERSION="${VERSION_RAW#v}"

if [ ! -f "$APPCAST_FILE" ]; then
  echo "::error::Appcast file not found: $APPCAST_FILE" >&2
  exit 1
fi

python3 - "$VERSION" "$BUILD_NUMBER" "$APPCAST_FILE" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET

version, build, appcast_path = sys.argv[1], sys.argv[2], sys.argv[3]

SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)(?:-beta\.(\d+))?$")
BUILD_RE = re.compile(r"^\d+(?:\.\d+){0,2}$")
NS = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}


def parse_semver(raw: str):
    m = SEMVER_RE.fullmatch(raw.strip())
    if not m:
        return None
    major, minor, patch = int(m.group(1)), int(m.group(2)), int(m.group(3))
    beta = m.group(4)
    if beta is not None:
        beta_num = int(beta)
        if beta_num < 1:
            return None
        return (major, minor, patch, 0, beta_num)
    return (major, minor, patch, 1, 0)


def parse_sparkle_build(raw: str):
    cleaned = raw.strip()
    if not BUILD_RE.fullmatch(cleaned):
        return None
    parts = [int(p) for p in cleaned.split(".")]
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts)


cand_semver = parse_semver(version)
if cand_semver is None:
    print(f"::error::Invalid release version '{version}' (expected X.Y.Z or X.Y.Z-beta.N)", file=sys.stderr)
    sys.exit(1)

cand_build = parse_sparkle_build(build)
if cand_build is None:
    print(
        f"::error::Invalid build number '{build}' (expected 1 to 3 dot-separated non-negative integers)",
        file=sys.stderr,
    )
    sys.exit(1)

try:
    tree = ET.parse(appcast_path)
except ET.ParseError as exc:
    print(f"::error::Failed to parse {appcast_path}: {exc}", file=sys.stderr)
    sys.exit(1)

errors = []
items_checked = 0

for item in tree.findall("./channel/item"):
    item_ver = (item.findtext("sparkle:shortVersionString", namespaces=NS) or "").strip()
    item_bld = (item.findtext("sparkle:version", namespaces=NS) or "").strip()
    item_ch = (item.findtext("sparkle:channel", namespaces=NS) or "stable").strip()
    if not item_ver or not item_bld:
        continue

    items_checked += 1
    existing_build = parse_sparkle_build(item_bld)
    existing_semver = parse_semver(item_ver)

    if item_ver == version:
        errors.append(
            f"Version v{version} already exists in {appcast_path} (build {item_bld}, channel {item_ch})"
        )

    if existing_build is not None and existing_build == cand_build:
        errors.append(
            f"Build number '{build}' collides with published v{item_ver} (build {item_bld}, channel {item_ch})"
        )

    if existing_semver is not None and existing_build is not None:
        if cand_semver > existing_semver and not (cand_build > existing_build):
            errors.append(
                f"Ordering violation: v{version} (build {build}) is newer than v{item_ver} "
                f"(build {item_bld}, channel {item_ch}) but its build number is not higher"
            )
        elif cand_semver < existing_semver and not (cand_build < existing_build):
            errors.append(
                f"Ordering violation: v{version} (build {build}) is older than v{item_ver} "
                f"(build {item_bld}, channel {item_ch}) — build {build} >= {item_bld} would downgrade {item_ch} users"
            )

if errors:
    for err in errors:
        print(f"::error::{err}", file=sys.stderr)
    sys.exit(1)

print(f"Validated v{version} (build {build}) against {items_checked} appcast item(s) in {appcast_path}")
PY
