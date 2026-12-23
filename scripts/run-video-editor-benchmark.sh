#!/bin/bash
# Video editor benchmark: opens real editor windows over a long 4K60 project and prints
# main-thread, frame-rate, CPU and memory numbers. Keep the display on and the editor
# windows uncovered: refresh=0 in the output means nothing was drawn.
#
# Usage:
#   ./scripts/run-video-editor-benchmark.sh OUTPUT_FILE [TEST_NAME...]
#   ./scripts/run-video-editor-benchmark.sh build/ve-before.txt test10_playback
#
# Environment:
#   MEDIA_DIR      Where the generated test videos live (default: build/video-editor-benchmark)
#   SAMPLES_DIR    Write a call tree per scenario here (slows the run; do not compare its numbers)
#   PICTURES_DIR   Also write reference pictures here (test70_referencePictures)
#
# Builds Debug with optimization on, in its own derived data, so timings rank like Release.

set -euo pipefail
cd "$(dirname "$0")/.."

OUTPUT="${1:?usage: $0 OUTPUT_FILE [TEST_NAME...]}"
shift
OUTPUT="$(cd "$(dirname "$OUTPUT")" && pwd)/$(basename "$OUTPUT")"
MEDIA_DIR="${MEDIA_DIR:-$PWD/build/video-editor-benchmark}"
mkdir -p "$MEDIA_DIR"

# make_video NAME SIZE CODEC BITRATE LOOPS: 30 s at 60 fps, one keyframe a second like
# Snapzy's own recordings, repeated without re-encoding.
make_video() {
  local name="$1" size="$2" codec="$3" bitrate="$4" loops="$5"
  [ -f "$MEDIA_DIR/$name" ] && return
  command -v ffmpeg >/dev/null || { echo "ffmpeg is needed to generate $name" >&2; exit 1; }
  ffmpeg -y -hide_banner -loglevel error \
    -f lavfi -i "testsrc2=size=$size:rate=60:duration=30" \
    -f lavfi -i "sine=frequency=330:beep_factor=4:duration=30" \
    -c:v "$codec" -b:v "$bitrate" -g 60 -pix_fmt yuv420p -c:a aac -b:a 128k "$MEDIA_DIR/segment-$name"
  ffmpeg -y -hide_banner -loglevel error -stream_loop "$loops" -i "$MEDIA_DIR/segment-$name" -c copy "$MEDIA_DIR/$name"
}
make_video long4k60.mov 3840x2160 hevc_videotoolbox 14M 39
make_video long1080p60min.mov 1920x1080 h264_videotoolbox 6M 119

ONLY=()
if [ $# -eq 0 ]; then
  ONLY+=("-only-testing:SnapzyTests/VideoEditorPerformanceTests")
fi
for name in "$@"; do
  ONLY+=("-only-testing:SnapzyTests/VideoEditorPerformanceTests/$name")
done

export TEST_RUNNER_SNAPZY_VE_PERF=1
export TEST_RUNNER_SNAPZY_VE_PERF_OUT="$OUTPUT"
export TEST_RUNNER_SNAPZY_VE_PERF_4K="$MEDIA_DIR/long4k60.mov"
export TEST_RUNNER_SNAPZY_VE_PERF_LONG="$MEDIA_DIR/long1080p60min.mov"
export TEST_RUNNER_SNAPZY_VE_PERF_REFERENCE="$MEDIA_DIR/segment-long1080p60min.mov"
export TEST_RUNNER_SNAPZY_VE_PERF_HOLD="${HOLD:-0}"
if [ -n "${PICTURES_DIR:-}" ]; then
  export TEST_RUNNER_SNAPZY_VE_PERF_PICTURES="$PICTURES_DIR"
fi

if [ -n "${SAMPLES_DIR:-}" ]; then
  mkdir -p "$SAMPLES_DIR"
  export TEST_RUNNER_SNAPZY_VE_PERF_SAMPLES="$SAMPLES_DIR"
fi

DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-build/DerivedData-benchmark}" \
RESULT_BUNDLE_PATH="build/ve-benchmark.xcresult" \
LOG_PATH="build/ve-benchmark.log" \
  caffeinate -d -i ./scripts/run-tests.sh -parallel-testing-enabled NO "${ONLY[@]}" \
  SWIFT_OPTIMIZATION_LEVEL=-O
