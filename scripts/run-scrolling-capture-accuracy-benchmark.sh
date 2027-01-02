#!/bin/bash
# Compile and run the deterministic Scroll Capture accuracy benchmark.
#
# Usage:
#   ./scripts/run-scrolling-capture-accuracy-benchmark.sh
#   ./scripts/run-scrolling-capture-accuracy-benchmark.sh --strict
#   ./scripts/run-scrolling-capture-accuracy-benchmark.sh --timing
#   ./scripts/run-scrolling-capture-accuracy-benchmark.sh --strict --timing

set -euo pipefail

if [ "$(uname -s)" != "Darwin" ]; then
  echo "::error::This benchmark requires macOS." >&2
  exit 1
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "::error::swiftc not found. Install Xcode Command Line Tools first." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TMP_ROOT="${TMPDIR:-/tmp}"
WORK_DIR="$(mktemp -d "${TMP_ROOT%/}/snapzy-scroll-capture.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
BINARY_PATH="$WORK_DIR/benchmark"
MODULE_CACHE_PATH="${TMP_ROOT%/}/snapzy-scroll-benchmark-module-cache"
STDERR_PATH="$WORK_DIR/benchmark.stderr"

cd "$REPO_ROOT"

swiftc -O -parse-as-library -D SCROLL_CAPTURE_BENCHMARK \
  -module-cache-path "$MODULE_CACHE_PATH" \
  -o "$BINARY_PATH" \
  scripts/swift-tools/scrolling-capture-accuracy/*.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureAxis.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureAutoScrollSettleEvaluator.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureContinuousAutoScrollEngine.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureEdgeDimmingDetector.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureFrameRing.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureManualScrollEngine.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureOffsetVerifier.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCapturePreviewTileCache.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureSignpost.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStickyEdges.swift \
  Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStitcher.swift

: > "$STDERR_PATH"
set +e
"$BINARY_PATH" "$@" 2> "$STDERR_PATH"
STATUS=$?
set -e

grep -v '^sysctlbyname for kern.hv_vmm_present failed with status -1$' "$STDERR_PATH" >&2 || true
exit "$STATUS"
