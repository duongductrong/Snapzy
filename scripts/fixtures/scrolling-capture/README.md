# Scrolling capture measurements

## Automated replay

Run from the repository root on macOS with Swift installed.

```bash
./scripts/run-scrolling-capture-accuracy-benchmark.sh --strict
./scripts/run-scrolling-capture-accuracy-benchmark.sh --timing
```

The [replay source](../../swift-tools/scrolling-capture-accuracy/scrolling-capture-accuracy-replay.swift)
uses a monotonic clock in integer milliseconds. Each trace supplies capture times at a nominal
30 fps, callback delays, exact viewport positions, separate wheel estimates and a simulated
worker duration. The driver rejects late arrivals, feeds the production eight-frame ring and
runs the real stitcher. It takes the newest pending frame when the worker becomes free.

`--strict` checks commit order, simulated completion time, displacement and every output byte.
The four traces cover 33/34 ms intervals with jitter, dropped and out-of-order delivery,
acceleration and deceleration, and a burst that evicts an in-flight frame before work finishes.
The burst must flush its last frame with no further input.

These times are scripted. Use `--timing` for CPU and rendering comparisons on the same machine.
The replay driver models one worker locally. ScreenCaptureKit, the app's scheduler, input
delivery, display presentation and saving require a live run.

## Release profiling

1. Open the local fixture. In the Xcode scheme, set Profile to Release and pass
   `-perf.scrollingCaptureSignposts YES` as launch arguments. Quit any other running
   Snapzy instance before profiling so its shortcuts and overlays stay out of the run.

   ```bash
   open scripts/fixtures/scrolling-capture/numbered-rows.html
   ```

2. In Xcode, select the Snapzy scheme and use Product → Profile.
   Start with Time Profiler and add the signpost instrument. Filter for subsystem
   `com.snapzy.perf` and category `ScrollingCapture`. Use separate Animation Hitches
   and Allocations recordings to check presentation and memory. Include the browser
   process in the presentation recording. Allow Screen Recording for Snapzy and
   Accessibility for Auto Scroll when prompted.
3. Open the fixture in Safari or Chrome. Reset zoom with ⌘0. Leave room for the
   720 × 500 CSS px light rectangle and Snapzy's HUD and preview. Append the query
   in the table to the file URL, then check the displayed scale. Keep the browser on
   one display throughout a run.

   | Purpose | Display scale | URL query | Full PNG size | Travel in device pixels |
   |---|---|---|---|---|
   | Standard | 1× | `?rows=420` (default) | 720 × 10,500 | 10,000 |
   | Standard | 2× | `?rows=220` | 1,440 × 11,000 | 10,000 |
   | Long | 1× | `?rows=1240` | 720 × 31,000 | 30,500 |
   | Long | 2× | `?rows=620` | 1,440 × 31,000 | 30,000 |

4. Focus the browser and press **R** to reset before each trial. First scroll from top
   to bottom with capture off. Repeat with the baseline Release build and candidate
   using the same gesture, display refresh rate, scale, PNG settings and browser.
   Press **⇧⌘6**, select the light rectangle exactly, excluding its outline, and
   press **Start**. Wait for the first frame to lock.
5. Test steady wheel input, a fast trackpad flick followed by a pause and a slow
   finish, and Snapzy's **Auto Scroll** separately. Keep the pointer in the rectangle.
   Arrow keys, Page Down and scripted DOM scrolling bypass the wheel path under test.
   For manual runs press **Done** once the last row is visible. For Auto Scroll let
   Snapzy finish. Also try Done mid-step and cancel followed by an immediate restart.
6. After each trial, refocus the browser and press **M** to show movement samples.
   Record at least five trials per configuration, including failures. Compare full
   captures against the dimensions above. Check row 0001 through the requested last
   row in sequence, 25 CSS px per row, inspecting any split or duplicated bars.

The fixture samples changed scroll positions in browser animation callbacks and leaves
the readout unchanged until **M**. The longest gap includes deliberate pauses. Compare
gap percentiles on continuous runs with at least 100 samples. Browser callback times
approximate motion and can miss compositor frames. Use Instruments for actual hitches.
Keep browser and signpost times on their own clocks.
Use `scrollingCaptureSamples()` in the browser console to read the per-frame
timestamps and CSS pixel positions for a position-over-time comparison.

For a repeatable wheel-input probe, append `&paced=1` to the fixture URL. Each
wheel event starts a linear 250 CSS pixel movement over 450 ms. Space wheel
events at least 450 ms apart and use the same interval in the control and capture
trials. The fixture excludes the gaps between gestures from its gap percentiles
and counts gaps above 25 ms separately. This mode controls motion for comparison
with capture on and off. The standard fixture preserves browser scrolling for
tests with a physical trackpad or Snapzy Auto Scroll.

In Instruments, group by session, step, frame and preview revision. Compare `Wheel observed`
or `Synthetic tick` to `Stream frame selected`, `Stitch frame`, `Render preview` and
`Preview model updated`. Check layer presentation separately. Record the last successful
append, `Auto reached end` or `Done`, and `Image saved` separately so end detection and
encoding delays stay visible. Inspect `Still fallback`, `Vision registration`, `Search offsets` and
`Sweep offsets` in slow trials.

