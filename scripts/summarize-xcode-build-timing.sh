#!/usr/bin/env bash
# summarize-xcode-build-timing.sh - Appends Xcode build timing & memory/swap
# telemetry to $GITHUB_STEP_SUMMARY (and stdout) without ever failing the caller.
#
# Usage:
#   ./scripts/summarize-xcode-build-timing.sh <log_file> <label> <elapsed_seconds> [result]

set -uo pipefail

LOG_FILE="${1:-}"
LABEL="${2:-Xcode Build}"
ELAPSED_SECONDS="${3:-0}"
RESULT="${4:-success}"

if ! [[ "$ELAPSED_SECONDS" =~ ^[0-9]+$ ]]; then
  ELAPSED_SECONDS=0
fi

DURATION_FMT=$(printf '%dm %02ds' $((ELAPSED_SECONDS / 60)) $((ELAPSED_SECONDS % 60)))

# Collect host CPU, RAM, and swap stats (macOS)
NCPU=$(sysctl -n hw.ncpu 2>/dev/null || echo "unknown")
MEM_BYTES=$(sysctl -n hw.memsize 2>/dev/null || echo "0")
if [[ "$MEM_BYTES" =~ ^[0-9]+$ ]] && [ "$MEM_BYTES" -gt 0 ]; then
  MEM_GB=$(awk -v b="$MEM_BYTES" 'BEGIN { printf "%.1f GB", b / 1073741824 }')
else
  MEM_GB="unknown"
fi

SWAP_USAGE=$(sysctl -n vm.swapusage 2>/dev/null | sed 's/^ *//' || echo "unavailable")
PAGEOUTS=$(vm_stat 2>/dev/null | awk -F: '/Pageouts|Swapouts/ { gsub(/[^0-9]/, "", $2); printf "%s=%s ", $1, $2 }' | sed 's/ *$//' || true)
[ -z "$PAGEOUTS" ] && PAGEOUTS="unavailable"

TIMING_SUMMARY=""
if [ -n "$LOG_FILE" ] && [ -f "$LOG_FILE" ]; then
  # Extract the final Build Timing Summary section emitted by -showBuildTimingSummary
  TIMING_SUMMARY=$(awk '
    /^[[:space:]]*Build Timing Summary/ { buf = $0 "\n"; capturing = 1; next }
    capturing {
      if (/^\*\* (ARCHIVE|BUILD|TEST) /) { capturing = 0; next }
      buf = buf $0 "\n"
    }
    END { printf "%s", buf }
  ' "$LOG_FILE" | head -n 60 || true)
fi

{
  echo "### ${LABEL}"
  echo ""
  echo "| Metric | Value |"
  echo "| --- | --- |"
  echo "| Result | \`${RESULT}\` |"
  echo "| Duration | \`${DURATION_FMT}\` (${ELAPSED_SECONDS}s) |"
  echo "| Runner CPU / RAM | ${NCPU} vCPU / ${MEM_GB} |"
  echo "| Swap usage | \`${SWAP_USAGE}\` |"
  echo "| VM stats | \`${PAGEOUTS}\` |"
  echo ""
  if [ -n "$TIMING_SUMMARY" ]; then
    echo "<details>"
    echo "<summary>Xcode Build Timing Summary</summary>"
    echo ""
    echo '```text'
    printf '%s\n' "$TIMING_SUMMARY"
    echo '```'
    echo "</details>"
    echo ""
  else
    echo "_No Xcode Build Timing Summary found in log (build may have exited before completion)._"
    echo ""
  fi
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

exit 0
