#!/usr/bin/env bash
# Resolve Swift packages for CI, retrying transient download failures.
#
# Usage: resolve-swift-packages-with-retry.sh [derived-data-path]
#
# Sparkle ships as a binary artifact on GitHub Releases; a single timed-out
# download otherwise fails the whole xcodebuild invocation. Resolving up front
# keeps retries limited to the network step, so compile errors still fail fast.
set -euo pipefail

DERIVED_DATA_PATH="${1:-build/DerivedData}"
MAX_ATTEMPTS=4
RETRY_DELAY_SECONDS="${RETRY_DELAY_SECONDS:-15}"

for attempt in $(seq 1 "$MAX_ATTEMPTS"); do
  if xcodebuild \
    -resolvePackageDependencies \
    -project Snapzy.xcodeproj \
    -scheme Snapzy \
    -derivedDataPath "$DERIVED_DATA_PATH"; then
    exit 0
  fi

  if [ "$attempt" -eq "$MAX_ATTEMPTS" ]; then
    echo "::error::Swift package resolution failed after $MAX_ATTEMPTS attempts"
    exit 1
  fi

  delay=$((attempt * RETRY_DELAY_SECONDS))
  echo "::warning::Swift package resolution attempt $attempt failed, retrying in ${delay}s..."
  # A partial artifact makes the next attempt fail with "already exists in file system".
  rm -rf "$HOME/Library/Caches/org.swift.swiftpm/artifacts" \
    "$DERIVED_DATA_PATH/SourcePackages/artifacts"
  sleep "$delay"
done
