# Development

Set up Snapzy for local development and run it from source.

## Prerequisites

- macOS 13.0+
- Xcode 15.0+
- Command Line Tools: `xcode-select --install`

## Clone the repository

```bash
git clone https://github.com/duongductrong/Snapzy.git
cd Snapzy
```

## Open in Xcode

```bash
open Snapzy.xcodeproj
```

Build and run with `Cmd+R`.

## Build from the terminal

```bash
xcodebuild -project Snapzy.xcodeproj \
  -scheme Snapzy \
  -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" \
  build
```

Output: `~/Library/Developer/Xcode/DerivedData/Snapzy-*/Build/Products/Debug/Snapzy.app`

## Run the local debug app

```bash
./scripts/build_and_run.sh
```

The script builds the Debug app at
`.build/xcode-derived-data/Build/Products/Debug/Snapzy Debug.app`. This local
build uses app name `Snapzy Debug` and bundle ID `com.trongduong.snapzy.debug`
so macOS Privacy permissions stay separate from the published `Snapzy` app.
The helper targets the host architecture explicitly to avoid Xcode's multiple-
destination warning; set `DESTINATION` to override it when needed.

Reset local Debug permissions with:

```bash
tccutil reset ScreenCapture com.trongduong.snapzy.debug
tccutil reset Microphone com.trongduong.snapzy.debug
tccutil reset Accessibility com.trongduong.snapzy.debug
```

If System Settings still shows the old `Snapzy` label for the debug bundle,
quit System Settings, run the reset commands above, launch `Snapzy Debug` again,
then grant permissions from the fresh prompt/list entry.

## Run tests

Unit tests live in `SnapzyTests/`, a peer folder of `Snapzy/`. Keep XCTest files
there so they belong to the `SnapzyTests` target instead of the app target.

```bash
xcodebuild test \
  -project Snapzy.xcodeproj \
  -scheme Snapzy \
  -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)"
```

The shared `Snapzy` scheme uses `Snapzy.xctestplan`, which includes the
`SnapzyTests` target for command-line runs and Xcode editor gutter test runs.

Tests that require real macOS privacy permissions or hardware devices are kept
out of the default flow. To run the real microphone smoke test locally, grant
Microphone access first, then run:

```bash
SNAPZY_RUN_MICROPHONE_INTEGRATION=1 xcodebuild test -project Snapzy.xcodeproj -scheme Snapzy -configuration Debug -only-testing:SnapzyTests/MicrophoneAudioCapturerTests/testMicrophoneAudioCapturerStartStopRealMicrophoneIntegration
```

## Verify screenshot color management

Capture output chooses Display P3 when the display profile's primaries and white
point match P3 colorimetrically, including native profiles without a color-space name.
Other display profiles request sRGB from ScreenCaptureKit. At save/copy time,
non-P3 custom 8-bit RGB capture images are converted to sRGB with their source ICC
profile while preserving opacity. Native P3, device RGB, grayscale, and higher-precision
images pass through without a full-frame redraw.

Generic annotation encoding preserves the input ICC profile, gray/RGB model, and bit
depth. RGB annotation rendering inherits the source profile and precision rather than
forcing opened AdobeRGB, ProPhoto, or 16-bit images into 8-bit sRGB. Inline capture
crops are normalized before entering the editing state, so clipboard output and
persisted session originals retain the same color space when reopened.

Run `ScreenshotColorSpaceTests` for nameless P3 classification, non-P3 negative cases,
profile/precision preservation, opacity, DPI, and capture/annotation regression coverage.
For a hardware check, record the monitor model, selected ICC profile, and macOS version.
On a custom-profile display, capture the same content using Snapzy and macOS, convert
the macOS screenshot to sRGB with a color-managed tool, and compare both in Figma.
Report results separately for fullscreen (SCK), area, window (SCK), annotated save,
and clipboard paste. Finish an inline annotation, reopen its saved editing session,
and save/copy again to check that the conversion persists. Also identify which mode
produced the original washed-out file.
Check a native P3 display separately to confirm that its gamut is preserved.

## Render SwiftUI components to a PNG

`PermissionRowSnapshotRenderTests` renders the real `PermissionRow` states through
`ImageRenderer` and writes `/tmp/snapzy-permission-rows.png`. It is useful for checking
layout of an onboarding component without launching the app (handy when a debug instance is
already running and a second one would contend for global shortcuts).

Note `xcodebuild` does not forward shell environment variables to the test process — the
`TEST_RUNNER_` prefix is required:

```bash
TEST_RUNNER_SNAPZY_RENDER_PERMISSION_ROWS=1 xcodebuild test -project Snapzy.xcodeproj -scheme Snapzy -configuration Debug -only-testing:SnapzyTests/PermissionRowSnapshotRenderTests
```

It is skipped without that variable, and it asserts nothing — it is a visual-inspection
tool, not a regression test. Colors are not faithful: `ImageRenderer` does not resolve the
dynamic `NSColor`s in `VSDesignSystem.Colors` to their dark-appearance values, so treat the
output as a geometry and layout check only.

## Related docs

- For archive, export, and DMG packaging commands, see [BUILD.md](BUILD.md).
- For release and appcast workflow, see [RELEASES.md](RELEASES.md).
