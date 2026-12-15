#!/usr/bin/env bash
# Repeatable All-in-One drag benchmark (issue #900).
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage:
  ./scripts/run-all-in-one-drag-perf-probe.sh [--no-build] [--seconds N] [--event-hz N]
    [--mode allInOne|recording] [--configuration Debug|Release] [--hide-toolbar]
    [--out DIR] [--label NAME]

Builds the Debug app, then relaunches it with SNAPZY_ALLINONE_PERF=1. The DEBUG-only
AllInOneDragPerfHarness frames a 735 x 420 pt area on the main display and drives an
idle phase, a move drag and a resize drag through the real overlay delegate path at a
fixed synthetic event rate (default 120 Hz, like a trackpad). It does not move the mouse.

While each drag phase runs, this script records:
  - `top` CPU for Snapzy and WindowServer (1 s samples)
  - `sample` of Snapzy's main thread, summarised as the share spent in NSHostingView.layout
The in-app report adds HUD SwiftUI body evaluations, state publishes, live applies,
process and main-thread CPU, and display-link frame pacing.

Results land in DIR (default: build/perf/all-in-one-drag/<label>). Timings depend on the
machine and the Debug build; compare runs on one machine, same flags.
Stops any running "Snapzy Debug" build first. A release Snapzy.app is left alone.
USAGE
}

fail() {
  printf 'Error: %s\n' "$1" >&2
  exit 2
}

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$ROOT_DIR/.build/xcode-derived-data}"
CONFIGURATION="Debug"
MODE="allInOne"
HIDE_TOOLBAR=0
BUILD=1
SECONDS_PER_PHASE=8
EVENT_HZ=120
LABEL="$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo run)"
# Uncommitted changes must not share a results folder with a clean run of the same commit.
[[ -n "$(git -C "$ROOT_DIR" status --porcelain 2>/dev/null)" ]] && LABEL="$LABEL-dirty"
OUT_DIR=""
BUILD_TIMEOUT="${BUILD_TIMEOUT:-900}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-build) BUILD=0; shift ;;
    --seconds) [[ $# -ge 2 ]] || fail "--seconds needs a value"; SECONDS_PER_PHASE="$2"; shift 2 ;;
    --event-hz) [[ $# -ge 2 ]] || fail "--event-hz needs a value"; EVENT_HZ="$2"; shift 2 ;;
    --mode) [[ $# -ge 2 ]] || fail "--mode needs a value"; MODE="$2"; shift 2 ;;
    --configuration) [[ $# -ge 2 ]] || fail "--configuration needs a value"; CONFIGURATION="$2"; shift 2 ;;
    --hide-toolbar) HIDE_TOOLBAR=1; shift ;;
    --out) [[ $# -ge 2 ]] || fail "--out needs a value"; OUT_DIR="$2"; shift 2 ;;
    --label) [[ $# -ge 2 ]] || fail "--label needs a value"; LABEL="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) fail "Unknown option: $1" ;;
  esac
done

if [[ "$CONFIGURATION" == "Release" ]]; then
  APP_BUNDLE="$DERIVED_DATA_PATH/Build/Products/Release/Snapzy.app"
else
  APP_BUNDLE="$DERIVED_DATA_PATH/Build/Products/Debug/Snapzy Debug.app"
fi
APP_BINARY="$APP_BUNDLE/Contents/MacOS/Snapzy"

OUT_DIR="${OUT_DIR:-$ROOT_DIR/build/perf/all-in-one-drag/$LABEL}"
mkdir -p "$OUT_DIR"
REPORT="$OUT_DIR/report.json"
PHASE_FILE="$REPORT.phase"
rm -f "$REPORT" "$REPORT.txt" "$PHASE_FILE"

# Xcode's build service sometimes wedges on its toolchain probe: `clang -v -E -dM` blocks
# writing to a pipe SWBBuildService never drains, and the build hangs with no output.
# Killing just that probe lets the service carry on, so do that whenever one outlives 10 s.
build_app() {
  local log="$OUT_DIR/build.log" waited=0
  echo "Building $CONFIGURATION app..."
  local extra_flags=()
  if [[ "$CONFIGURATION" == "Release" ]]; then
    extra_flags=(OTHER_SWIFT_FLAGS='$(inherited) -DSNAPZY_DRAG_PERF_BENCH' ENABLE_HARDENED_RUNTIME=NO)
  fi
  xcodebuild -project "$ROOT_DIR/Snapzy.xcodeproj" -scheme Snapzy -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED_DATA_PATH" -destination "platform=macOS,arch=$(uname -m)" \
    "${extra_flags[@]+"${extra_flags[@]}"}" \
    build >"$log" 2>&1 &
  local build_pid=$!
  while kill -0 "$build_pid" 2>/dev/null; do
    local probe
    for probe in $(pgrep -f "clang -v -E -dM" || true); do
      # macOS `ps` has no etimes: convert [[dd-]hh:]mm:ss to seconds.
      local age
      age="$(ps -o etime= -p "$probe" 2>/dev/null | awk '{
        n = split($1, p, /[-:]/); s = 0; m[1] = 1; m[2] = 60; m[3] = 3600; m[4] = 86400
        for (i = n; i >= 1; i--) s += p[i] * m[n - i + 1]
        print s }' || true)"
      if [[ -n "$age" && "$age" -gt 10 ]]; then
        echo "Unsticking a wedged toolchain probe (pid $probe)."
        kill "$probe" 2>/dev/null || true
      fi
    done
    if (( waited >= BUILD_TIMEOUT )); then
      kill "$build_pid" 2>/dev/null || true
      fail "build exceeded ${BUILD_TIMEOUT}s (see $log)"
    fi
    sleep 2
    waited=$((waited + 2))
  done
  wait "$build_pid" || fail "build failed (see $log)"
}

if [[ "$BUILD" -eq 1 ]]; then
  build_app
  if [[ "$CONFIGURATION" == "Release" ]]; then
    codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
  fi
fi
[[ -x "$APP_BINARY" ]] || fail "$CONFIGURATION app not found: $APP_BINARY"

# Only stop a prior benchmark app inside our derivedDataPath, never /Applications/Snapzy.app.
pkill -f "$APP_BINARY" >/dev/null 2>&1 || true
sleep 1

SNAPZY_ALLINONE_PERF=1 \
SNAPZY_ALLINONE_PERF_MODE="$MODE" \
SNAPZY_PERF_HIDE_TOOLBAR="$HIDE_TOOLBAR" \
SNAPZY_ALLINONE_PERF_OUT="$REPORT" \
SNAPZY_ALLINONE_PERF_SECONDS="$SECONDS_PER_PHASE" \
SNAPZY_ALLINONE_PERF_EVENT_HZ="$EVENT_HZ" \
  "$APP_BINARY" >"$OUT_DIR/app-stdout.log" 2>&1 &
APP_PID=$!
# Never leave the harness app running if this script stops early.
trap 'kill "$APP_PID" 2>/dev/null || true' EXIT
echo "Harness running (pid $APP_PID, $CONFIGURATION, mode=$MODE, ${SECONDS_PER_PHASE}s per phase, ${EVENT_HZ} Hz events)..."

PHASE_ORDER=(idle-start idle-end move-start move-end resize-start resize-end done)

phase_index() {
  local i
  for i in "${!PHASE_ORDER[@]}"; do
    [[ "${PHASE_ORDER[$i]}" == "$1" ]] && { echo "$i"; return; }
  done
  echo -1
}

# Wait until the harness reaches `want`. Recording a phase (`sample` symbolication included)
# can overrun the next one, so a marker already past `want` fails loudly instead of hanging.
wait_for_phase() {
  local want="$1" want_index
  want_index="$(phase_index "$want")"
  for _ in $(seq 1 600); do
    local current
    current="$(cat "$PHASE_FILE" 2>/dev/null || true)"
    [[ "$current" == "$want" ]] && return 0
    if [[ -n "$current" && "$(phase_index "$current")" -gt "$want_index" ]]; then
      fail "missed phase '$want' (harness already at '$current'); recording overran it"
    fi
    kill -0 "$APP_PID" 2>/dev/null || fail "app exited before phase '$want'"
    sleep 0.1
  done
  fail "timed out waiting for phase '$want'"
}

WS_PID="$(pgrep -x WindowServer | head -n 1)"
SAMPLE_SECONDS=$((SECONDS_PER_PHASE > 4 ? SECONDS_PER_PHASE - 3 : 1))

record_phase() {
  local phase="$1"
  wait_for_phase "$phase-start"
  sleep 0.4
  # Keep sampling strictly inside the phase window so `sample` never spills into the next phase.
  local samples=$((SAMPLE_SECONDS + 1))
  [[ "$phase" == "idle" ]] && samples=3
  top -l "$samples" -s 1 -stats pid,command,cpu -pid "$APP_PID" -pid "$WS_PID" \
    >"$OUT_DIR/top-$phase.txt" 2>/dev/null &
  local top_pid=$!
  if [[ "$phase" != "idle" ]]; then
    sample "$APP_PID" "$SAMPLE_SECONDS" 1 -mayDie -file "$OUT_DIR/sample-$phase.txt" >/dev/null 2>&1 || true
  fi
  wait "$top_pid" || true
}

record_phase idle
record_phase move
record_phase resize
wait_for_phase done
for _ in $(seq 1 100); do kill -0 "$APP_PID" 2>/dev/null || break; sleep 0.1; done
[[ -f "$REPORT.txt" ]] || fail "harness did not write $REPORT.txt (see $OUT_DIR/app-stdout.log)"

# `top -l N` prints N snapshots; the first CPU column is a since-launch average, so skip it.
top_avg() {
  local file="$1" pid="$2"
  awk -v pid="$pid" '$1 == pid { n++; if (n > 1) { sum += $NF; cnt++ } } END { if (cnt) printf "%.1f", sum / cnt; else printf "n/a" }' "$file"
}

# Inclusive main-thread samples for `frame`, summed over every call-tree branch without
# double counting nested matches.
main_thread_share() {
  local file="$1" frame="$2"
  [[ -f "$file" ]] || { printf "n/a"; return; }
  awk -v frame="$frame" '
    function depth(line) { match(line, /[0-9]/); return RSTART }
    function count(line) { match(line, /[0-9]+/); return substr(line, RSTART, RLENGTH) + 0 }
    /^Call graph:/ { ingraph = 1; next }
    ingraph && /Thread_/ { inmain = ($0 ~ /Main Thread|com\.apple\.main-thread/); if (inmain) total = count($0); open = 0; next }
    ingraph && /^$/ { ingraph = 0; inmain = 0 }
    inmain {
      d = depth($0)
      if (open && d > open) next
      open = 0
      if (index($0, frame)) { hit += count($0); open = d }
    }
    END { if (total) printf "%.1f%% (%d/%d)", hit * 100 / total, hit, total; else printf "n/a" }
  ' "$file"
}

{
  echo "# Drag probe: $LABEL ($MODE)"
  echo "machine: $(sysctl -n hw.model) $(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
  echo "build: $CONFIGURATION, mode=$MODE, ${SECONDS_PER_PHASE}s per phase, ${EVENT_HZ} Hz synthetic drag events"
  echo
  cat "$REPORT.txt"
  echo
  echo "phase    top Snapzy%  top WindowServer%  main-thread NSHostingView.layout  main-thread idle (mach_msg)"
  for phase in idle move resize; do
    printf "%-7s  %11s  %17s  %32s  %s\n" "$phase" \
      "$(top_avg "$OUT_DIR/top-$phase.txt" "$APP_PID")" \
      "$(top_avg "$OUT_DIR/top-$phase.txt" "$WS_PID")" \
      "$(main_thread_share "$OUT_DIR/sample-$phase.txt" "NSHostingView.layout")" \
      "$(main_thread_share "$OUT_DIR/sample-$phase.txt" "__CFRunLoopServiceMachPort")"
  done
} | tee "$OUT_DIR/summary.txt"
