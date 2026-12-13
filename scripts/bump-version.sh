#!/bin/bash
# bump-version.sh - Bumps MARKETING_VERSION in project.pbxproj
# Usage: ./scripts/bump-version.sh [patch|minor|major] [stable|beta]
#
# Channel semantics:
#   stable + current stable -> normal bump (per bump type)
#   stable + current beta   -> promotion: strip -beta suffix, unless the bump type
#                              outranks the pre-release base (see below)
#   beta   + current stable -> bump base per type, then -beta.N (N from existing git tags)
#   beta   + current beta   -> keep base (same rule), next -beta.N (N from existing git tags)
#
# Pre-release bumps follow semver/npm semantics: a pre-release base X.Y.Z already
# stands for the next release, so it is kept when it satisfies the bump type and
# bumped otherwise:
#   1.33.0-beta.2 + patch -> 1.33.0   1.33.0-beta.2 + minor -> 1.33.0
#   1.33.0-beta.2 + major -> 2.0.0    2.0.0-beta.1  + major -> 2.0.0
# Build number is derived deterministically from the target semantic version so
# parallel master (stable) and beta branches can never collide or invert Sparkle
# update order:
#   >= 2.4.0 : MAJOR*10_000_000 + MINOR*100_000 + PATCH*1_000 + SLOT
#              (SLOT = 1..998 for -beta.N, 999 for stable)
#   2.3.x    : legacy bridge between already-shipped v2.3.0 (255) and
#              v2.4.0-beta.1 (256):
#              stable 2.3.PATCH        -> 255.PATCH         (e.g. 255.1)
#              beta   2.3.PATCH-beta.N -> 255.(PATCH-1).N   (e.g. 255.0.1)

set -euo pipefail

PBXPROJ="${PBXPROJ:-Snapzy.xcodeproj/project.pbxproj}"
BUMP_TYPE="${1:-patch}"
CHANNEL="${2:-stable}"

case "$BUMP_TYPE" in
  major | minor | patch) ;;
  *)
    echo "::error::Invalid bump type: $BUMP_TYPE (use patch, minor, or major)"
    exit 1
    ;;
esac

case "$CHANNEL" in
  stable | beta) ;;
  *)
    echo "::error::Invalid channel: $CHANNEL (use stable or beta)"
    exit 1
    ;;
esac

# Extract current MARKETING_VERSION (may carry a -beta.N suffix)
CURRENT_VERSION=$(grep -m1 'MARKETING_VERSION' "$PBXPROJ" | sed 's/.*= //' | sed 's/;.*//' | tr -d ' ')

if [ -z "$CURRENT_VERSION" ]; then
  echo "::error::Could not find MARKETING_VERSION in $PBXPROJ"
  exit 1
fi

BASE_VERSION="${CURRENT_VERSION%%-*}"
CURRENT_IS_PRERELEASE=0
[ "$BASE_VERSION" != "$CURRENT_VERSION" ] && CURRENT_IS_PRERELEASE=1

# Parse semver base only, never the full pre-release string
# (handle 2-part versions like "1.0" -> "1.0.0")
IFS='.' read -r MAJOR MINOR PATCH <<< "$BASE_VERSION"
MAJOR="${MAJOR:-0}"
MINOR="${MINOR:-0}"
PATCH="${PATCH:-0}"

bump_base() {
  case "$BUMP_TYPE" in
    major)
      MAJOR=$((MAJOR + 1))
      MINOR=0
      PATCH=0
      ;;
    minor)
      MINOR=$((MINOR + 1))
      PATCH=0
      ;;
    patch)
      PATCH=$((PATCH + 1))
      ;;
  esac
}

# Bump a pre-release base only when it does not already satisfy the bump type
bump_prerelease_base() {
  case "$BUMP_TYPE" in
    major)
      if [ "$MINOR" -ne 0 ] || [ "$PATCH" -ne 0 ]; then bump_base; fi
      ;;
    minor)
      if [ "$PATCH" -ne 0 ]; then bump_base; fi
      ;;
    patch) ;;
  esac
}

# Next beta number for a base version, derived from existing tags (requires full git history)
next_beta_number() {
  local base="$1"
  local last_n
  # Guard against shallow checkouts: an empty tag list would silently reset to
  # beta.1 and collide with an existing tag at publish time
  if [ -z "$(git tag -l 'v*' | head -1)" ]; then
    echo "::error::No v* tags visible — cannot compute beta number safely (shallow checkout? run 'git fetch --tags')" >&2
    exit 1
  fi
  last_n=$(git tag -l "v${base}-beta.*" | sed -E 's/^v.*-beta\.([0-9]+)$/\1/' | sort -n | tail -1)
  echo $((${last_n:-0} + 1))
}

escape_sed_pattern() {
  printf '%s' "$1" | sed 's/[.[\*^$\/]/\\&/g'
}

compute_build_number() {
  local major=$((10#$1))
  local minor=$((10#$2))
  local patch=$((10#$3))
  local channel="$4"
  local beta_num="${5:-0}"

  if [ "$minor" -gt 99 ] || [ "$patch" -gt 99 ]; then
    echo "::error::Version ${major}.${minor}.${patch} exceeds deterministic build-number bounds (minor <= 99, patch <= 99)" >&2
    exit 1
  fi

  if [ "$channel" = "beta" ]; then
    beta_num=$((10#$beta_num))
    if [ "$beta_num" -lt 1 ] || [ "$beta_num" -gt 998 ]; then
      echo "::error::Beta number ${beta_num} exceeds deterministic build-number bounds (1..998)" >&2
      exit 1
    fi
  fi

  if [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 3 ]; } || { [ "$major" -eq 2 ] && [ "$minor" -eq 3 ] && [ "$patch" -eq 0 ]; }; then
    echo "::error::Cannot encode build number for version <= 2.3.0 (legacy builds <= 255)" >&2
    exit 1
  fi

  # Legacy bridge: v2.3.0 shipped as 255 and v2.4.0-beta.1 shipped as 256.
  # Dotted CFBundleVersion keeps 2.3.x strictly between 255 and 256 under
  # Sparkle's SUStandardVersionComparator so 2.4.0-beta.1 users never downgrade.
  if [ "$major" -eq 2 ] && [ "$minor" -eq 3 ]; then
    if [ "$channel" = "stable" ]; then
      echo "255.${patch}"
    else
      echo "255.$((patch - 1)).${beta_num}"
    fi
    return
  fi

  local slot=999
  if [ "$channel" = "beta" ]; then
    slot="$beta_num"
  fi
  echo $((major * 10000000 + minor * 100000 + patch * 1000 + slot))
}

if [ "$CURRENT_IS_PRERELEASE" = "1" ]; then
  bump_prerelease_base
else
  bump_base
fi
NEW_BASE="${MAJOR}.${MINOR}.${PATCH}"
BETA_NUM=""

if [ "$CHANNEL" = "stable" ]; then
  NEW_VERSION="$NEW_BASE"
else
  BETA_NUM="$(next_beta_number "$NEW_BASE")"
  NEW_VERSION="${NEW_BASE}-beta.${BETA_NUM}"
fi

NEW_BUILD="$(compute_build_number "$MAJOR" "$MINOR" "$PATCH" "$CHANNEL" "$BETA_NUM")"

# Replace all occurrences of MARKETING_VERSION in pbxproj (anchor on trailing ';')
CURRENT_VERSION_ESC="$(escape_sed_pattern "$CURRENT_VERSION")"
sed "s/MARKETING_VERSION = ${CURRENT_VERSION_ESC};/MARKETING_VERSION = ${NEW_VERSION};/g" "$PBXPROJ" > "${PBXPROJ}.tmp" && mv "${PBXPROJ}.tmp" "$PBXPROJ"

# Replace CURRENT_PROJECT_VERSION with the deterministic SemVer-derived build number
CURRENT_BUILD=$(grep -m1 'CURRENT_PROJECT_VERSION' "$PBXPROJ" | sed 's/.*= //' | sed 's/;.*//' | tr -d ' ')
if [ -z "$CURRENT_BUILD" ]; then
  echo "::error::Could not find CURRENT_PROJECT_VERSION in $PBXPROJ"
  exit 1
fi
CURRENT_BUILD_ESC="$(escape_sed_pattern "$CURRENT_BUILD")"
sed "s/CURRENT_PROJECT_VERSION = ${CURRENT_BUILD_ESC};/CURRENT_PROJECT_VERSION = ${NEW_BUILD};/g" "$PBXPROJ" > "${PBXPROJ}.tmp" && mv "${PBXPROJ}.tmp" "$PBXPROJ"

# Verify the project file reflects the updated version and build number
UPDATED_VERSION=$(grep -m1 'MARKETING_VERSION' "$PBXPROJ" | sed 's/.*= //' | sed 's/;.*//' | tr -d ' ')
UPDATED_BUILD=$(grep -m1 'CURRENT_PROJECT_VERSION' "$PBXPROJ" | sed 's/.*= //' | sed 's/;.*//' | tr -d ' ')
if [ "$UPDATED_VERSION" != "$NEW_VERSION" ] || [ "$UPDATED_BUILD" != "$NEW_BUILD" ]; then
  echo "::error::Failed to update $PBXPROJ (expected v${NEW_VERSION} / build ${NEW_BUILD}, got v${UPDATED_VERSION} / build ${UPDATED_BUILD})"
  exit 1
fi

echo "version=${NEW_VERSION}"
echo "previous_version=${CURRENT_VERSION}"
echo "build_number=${NEW_BUILD}"
echo "channel=${CHANNEL}"
