# Scrolling Capture

Scrolling capture stitches a scrollable region into one long screenshot while a live preview rail shows the committed result. This doc covers the self-contained subsystem in `Snapzy/Services/Capture/ScrollingCapture/` as of HEAD.

For trigger plumbing shared with other capture modes, see [`CAPTURE.md`](CAPTURE.md); for what happens after the stitched image is saved, see [`POST_CAPTURE.md`](POST_CAPTURE.md).

## Overview

- Entry point: `ScreenCaptureViewModel.captureScrolling()` (`Snapzy/Features/Capture/CaptureViewModel.swift`), fired from the menu bar, the global shortcut (default `⇧⌘6`), or `snapzy://capture/scrolling`.
- The entry resolves the save directory (`SandboxFileAccessManager.ensureExportDirectoryForOperation` → `TempCaptureManager.resolveSaveDirectory(for: .screenshot)`), hides own windows when excluded, then starts `AreaSelectionController.startSelection(mode: .scrollingCapture)`.
- The user drags a rect around the scrolling content. The rect can also cover a whole app window: fixed toolbars, headers, footers, floating banners, and static sidebars are detected and kept out of the stitched strips.
- The rect, save directory, `ImageFormat`, and prefetched `SCShareableContent` task are handed to `ScrollingCaptureCoordinator.beginSession(rect:saveDirectory:format:prefetchedContentTask:onSessionEnded:)`.
- The subsystem is intentionally self-contained: session model, region overlay, HUD, preview rail, frame source, commit scheduling, stitcher, and metrics all live under `Services/Capture/ScrollingCapture/`. Treat the folder as one unit.

## Architecture

```mermaid
flowchart TD
    A["captureScrolling()"] --> B["AreaSelectionController.startSelection(mode: .scrollingCapture)"]
    B --> C["User selects scrolling content or a whole window"]
    C --> D["ScrollingCaptureCoordinator.beginSession()"]

    D --> E["Prewarm region capture context (ScreenCaptureManager.prepareAreaCapture)"]
    D --> F["RecordingRegionOverlayWindow per screen (movable/resizable)"]
    D --> G["ScrollingCaptureHUDWindow (Start/Done/Cancel/Auto Scroll)"]
    D --> H["ScrollingCapturePreviewWindow (floating live rail)"]
    D --> I["ScrollingCaptureFrameSource + ScrollingCaptureFrameRing"]
    D --> J["ScrollingCaptureCommitScheduler"]

    I --> I1["Timestamped region frames into bounded ring (12 frames / 64 MB cap)"]
    I1 --> H

    F --> K["Global scrollWheel monitor -> ScrollingCaptureManualScrollEngine"]
    K --> J
    J --> L["refreshPreview() commits overlap-aware frame / bridge or still fallback"]
    L --> M["ScrollingCaptureStitcherStore (processingQueue): append / ignore / height-limit"]
    M --> M1["Immutable preview snapshot (outputRevision) -> ScrollingCapturePreviewPipeline"]
    M1 --> H
    M --> N["ScrollingCaptureSessionModel updates badge, activity, caption, metrics"]

    N --> O{"Done, cancel, or limit?"}
    O -->|Continue| K
    O -->|Done| P["finish() waits for anchor & idle commit lane"]
    P --> Q["ScrollingCaptureFinalFrameVerifier (100 ms stability) + final visible-frame refresh"]
    Q --> R["renderFinalMergedImage() on processingQueue (revision match) -> saveProcessedImage()"]
    R --> S["PostCaptureActionHandler via captureCompletedPublisher"]
```

- `ScrollingCaptureSessionModel` (in `ScrollingCaptureTypes.swift`) is the single observable state object. Phases: `ready` → `capturing` → `finalizing` → `saving`. Runtime states: `ready`, `streaming`, `previewing`, `committing`, `paused`, `finalizing`, `saving`. Non-UI telemetry properties stay un-published and visible setters dirty-check before publishing.
- The region overlay reuses `RecordingRegionOverlayWindow` (one per screen, same class as pre-recording setup) with guidance text bound solely to `$guidanceKind.removeDuplicates()`. Move/resize/reselect is allowed only in `.ready`; starting capture locks interaction.
- `ScrollingCaptureHUDWindow` is a borderless non-activating `NSPanel` at `.popUpMenu` level anchored above the region; `ScrollingCaptureHUDView` renders Start (ready phase), then Cancel / Auto Scroll / Done (capturing phase) with fixed reserved width across Auto Scroll / Stop Auto Scroll states so buttons never shift. HUD layout updates coalesce on display cadence and only re-measure on ready/capturing phase transitions.
- `ScrollingCapturePreviewWindow` is a non-interactive (`ignoresMouseEvents`) panel one level above the region overlay, positioned beside the region (right side preferred, left fallback) and top-anchored once placed. `ScrollingCapturePreviewLayout` is the single size authority for both the window and `ScrollingCapturePreviewView` (244pt panel, 220pt preview width, 160–420pt preview height, fixed header and two-line reserved caption height, no 250ms animations, display-coalesced frame updates). `ScrollingCapturePreviewRenderer` updates its `CALayer` with implicit animations disabled and skips identical `CGImage` updates.
- `Esc` cancels a `ready` session via local + global key monitors; during `capturing` it is ignored, and during `finalizing`/`saving` it is recorded as blocked input.

## Frame Pipeline

- The capture context is prewarmed at session start (and re-prewarmed after region edits) through `ScreenCaptureManager.prepareAreaCapture(rect:excludeDesktopIcons:excludeDesktopWidgets:excludeOwnApplication:prefetchedContentTask:)`, producing a reusable `PreparedAreaCaptureContext` with the session scale factor.
- **Parallel Start & single anchor lock**: pressing Start launches `lockInitialAnchorFrame` (using the prewarmed capture context, taking the earliest valid ring frame if already present or a prewarmed still immediately) concurrently with `SCStream` startup. Auto Scroll and `Done` await `anchorLockTask` so only one request initializes the stitcher. Events arriving after the anchor timestamp are preserved; if physical scrolling occurred before a reliable anchor locked (`sawScrollBeforeAnchorLock`), the session warns and enters `pausedRecovery` instead of reporting a clean top-of-page capture.
- **Live lane**: `ScrollingCaptureFrameSource` starts a region-scoped `SCStream` (30 fps default via `minimumFrameInterval` as the primary rate limiter, `queueDepth: 3`, cursor hidden, `.userInteractive` sample queue). Each callback releases its `CVPixelBuffer`/`IOSurface` immediately inside a nested `autoreleasepool`, tracks `StreamStats` (callbacks, complete frames, dropped/throttled/conversion failures, frame age, surface hold ms), guards callbacks by `(streamID, session)`, and tears down immediately to still fallback if `startCapture()` fails.
- **Shared timeline**: every published frame is appended to `ScrollingCaptureFrameRing` (up to 12 frames and a 64 MB byte cap, always retaining at least the 2 newest frames). Preview rendering and commit selection read the same ring, and `ScrollingCaptureFrameStability` (`nonisolated Sendable`) provides grayscale viewport stability checks.
- **Commit lane**: `ScrollingCaptureCommitScheduler` serializes stitch work and coalesces requests (carrying an optional `ScrollingCaptureCommitPlan`) — only the latest pending request survives (`onRequestCoalesced` feeds metrics). Every callback, timer, `defer`, and async completion is guarded by `sessionGeneration` and request/deadline tokens so stale sessions cannot mutate newer state.
- **Still fallback**: when the ring has no eligible post-input frame (stream not started, failed, starved, or idle flush with only pre-input stream frames), the commit captures a fresh still through the prewarmed context (`capturePreparedArea`) and advances `minimumEligibleStreamTimestamp` so older stream frames are rejected afterward. Commit frame source is logged as `stream` vs `still-fallback`.
- `ScrollingCaptureCommitFrameNormalizer` keeps every frame submitted to the stitcher at one pixel scale: it clamps the output scale to `max(sourceScaleFactor, minimumOutputScaleFactor)` and reuses `FrozenAreaCaptureSession.imageByPromotingScaleIfNeeded`. The session output scale is the capture region's native `backingScaleFactor` (no forced 2× floor), so long screenshots from non-Retina displays save at 1× like other screenshot modes (issue #414). Mixed-DPI sessions still promote frames up to the session's higher native scale when needed.
- Stitching runs off the main actor on a serial `processingQueue` (`com.snapzy.scrolling-capture.processing`, `.userInitiated`) owned exclusively by `ScrollingCaptureStitcherStore`. Full-resolution merged image rendering is always skipped during capture (both streaming and still-fallback).
- **Off-MainActor incremental preview**: when `outputRevision` advances, the stitcher builds an O(1) immutable `ScrollingCapturePreviewSnapshot` (ARC references to immutable committed strip buffers, plus mutable tail and footer) and submits it to `ScrollingCapturePreviewPipeline` (serial `com.snapzy.scrolling-capture.preview-render`, at most one render in flight and one latest pending request). `ScrollingCapturePreviewTileCache` downscales each committed strip once at canonical width (`vImageScale_ARGB8888`) into 512-row tiles capped at 16 MB (with exact 2× vertical compaction when full), maps tail/footer proportionally against total `outputHeight` without sub-1px fake rows, and delivers strictly monotonic revisions to the main actor. Cancelling or restarting invalidates in-flight renders for older generations.

## Scroll Detection

- A passive global `NSEvent` monitor watches `.scrollWheel` while `phase == .capturing` without blocking, replaying, or modifying physical events.
- Events count only when the pointer is inside the region expanded by 32pt hit slop, and only when vertical dominates (`|deltaY| >= |deltaX|`), except zero-delta trackpad/momentum `.ended` signals which are always accepted to trigger settle flushes. Non-precise deltas are multiplied by 18; sub-0.5pt deltas (other than `.ended`) are dropped.
- **Synthetic vs physical priority**: synthetic `CGEvent` scroll ticks posted by Auto Scroll are tagged via `.eventSourceUserData`. Physical user scrolling always takes priority: if Auto Scroll is running, the coordinator immediately stops tick emission, aborts any uncommitted step, and reconciles unobserved posted travel (`absorbUnobservedAutoScrollTravel`) on the same verified anchor without double-counting or resetting the stitcher. Resuming Auto Scroll waits up to 600ms for trackpad `momentumPhase` to finish and locks remaining manual carryover before posting new ticks.
- **Event-driven timeline scheduling (`ScrollingCaptureManualScrollEngine`)**: replaces the 50ms periodic poll by default (`ScrollingCaptureConfiguration.useTimelineFrameSelection = true`). Scheduling wakes only on scroll input (including zero-delta `.ended`), new stream frame delivery, commit completion, or a single-shot `(sessionGeneration, manualDeadlineToken)`-guarded idle/settle deadline (re-armed immediately if expiry occurred while a commit was in flight).
  - Separates **verified** progress (`verifiedSequenceNumber`, `verifiedCapturedAt`) from **tried**, **failed**, and **no-movement** frames. Only events up to the accepted frame's `capturedAt` are consumed on `.appended`, preserving events that arrived during stitching and bounded residual travel when the target app renders late. Unchanged frames (`ignoredNoMovement`) are skipped until a newer frame arrives instead of spinning, and residual travel closes once verified stationary after the idle deadline.
  - Estimates the ≥65% overlap budget from **usable scrolling height** (`usableContentHeight` = viewport height minus detected header, footer, and bottom fade). Prefers the newest frame inside the overlap budget; on fast flicks or after an alignment failure, walks earlier **bridge frames** in chronological order from the ring to catch up. Direction reversal against `lockedDirection` discards opposite queued motion while preserving verified stitch output.
- **Legacy rollback & internal A/B switches** (per-session launch arguments / `UserDefaults`):
  - `-perf.scrollingCaptureLegacyFrameSelection YES` restores the legacy 50ms polling loop and `pendingScrollDistancePoints` path.
  - `-perf.scrollingCaptureStreamFPS 60` overrides the default 30 fps `SCStream` cap for 60 fps A/B checks.
  - `-perf.scrollingCaptureLegacyCallbackThrottle YES` re-enables callback-time throttling on `ScrollingCaptureFrameSource`.
  - `-perf.scrollingCaptureAlwaysUseVision YES` disables the conditional Vision fast path so `VNTranslationalImageRegistration` runs on every frame pair for A/B comparison or rollback.

## Stitching

`ScrollingCaptureStitcher` is a nonisolated vertical stitcher confined to the coordinator's serial processing queue. It keeps the base raster, the last frame's raster, accepted `ContentSlice`s, detected static bands, the merge direction, and a cached merged image.

- **Hot path**: a fast row/block-difference guided match (`bestMatch` in `.guided` mode) scores candidate deltas with strided pixel sampling, using the expected delta window from scroll accumulation and a per-pair, per-region `OverlapMetricsCache` so duplicate deltas across coarse/refine/sweep/recovery are never re-sampled.
- **Conditional Vision fast path**: enabled per session by default (`ScrollingCaptureConfiguration.useConditionalVision`, rollback via `-perf.scrollingCaptureAlwaysUseVision YES`). Before calling `VNTranslationalImageRegistration`, the stitcher reuses the pair's `ScrollingCaptureLumaPlane`, exclusion bands, and `ScrollingCaptureOffsetVerifier.Plan` to check whether the guided candidate satisfies all strict consensus gates: 3 disjoint vertical strips each with ≥4 informative rows and ≥80% row agreement (≥88% overall), seam-zone mean luma error ≤6.5, strong margin over the runner-up (≥6.0), agreement with expected travel, settled edge-fade depth, and zero competing/repeating offsets across `broadRange` (confirmed by both strict ±10 luma matching and RGB+luma `overlapMetrics`). Any doubtful case — first moving pair, settled partial step (`allowsSettledPartialStep`), stale frame (`requiresExpectedTravel`), prior alignment failure, blank travel, near-stationary difference (`< 12`), unsettled bottom fade, missing/wrong expected travel, short steps (`< 20` px such as 16 px on 1×), sparse pages, or repeating layouts — invokes Vision **before** mutating slices, sticky votes, or the anchor frame.
- **Fixed chrome detection** (`ScrollingCaptureStickyEdges.swift`): each row near the top and bottom is judged by the share of its contrasty pixels that stayed put (at least 40%), so partial-width chrome such as a floating banner counts. Rows are voted on across frame pairs that moved at least 8 px, and the header/footer bands only grow until 8 rounds have been cast, then stay frozen. Bands can reach 30% of the frame height each. Chrome comes from votes only and starts at none: a single pair is a poor witness, and on a page with large flat areas one coincidental row deep in a contrast-free region sets the band depth to its own index, reporting bands hundreds of pixels deep that are not there. That shrank the searchable content area until a long Auto Scroll step had no overlap left to match (Gemini, issue seen in the field).
- **Static side columns**: leading/trailing columns are voted on the same way (at least 60% of contrasty pixels stayed put, up to 45% of the width per side), so a window sidebar is excluded from matching and Vision regions. Sides are detected before rows, and rows are judged only between the side bands, because a sidebar stays put in every row and would otherwise make ordinary content look like chrome.
- **Bottom-edge fade** (`ScrollingCaptureEdgeDimmingDetector.swift`): pages fade or dim content near the bottom of the viewport for as long as it sits there. The stitcher measures how deep that treatment reaches on the first 8 moving frame pairs (rows whose content differs once carried `deltaY` rows higher), and keeps an uncommitted tail of the newest frame. Rows are committed only after a later frame has carried them `edgeClearance` rows clear of the edge: the measured depth plus 60 px, at least 80 px, at most a third of the content height. The tail is anchored to its first row, so a footer band that grows mid-capture shortens it instead of shifting it.
- **Offset verification** (`ScrollingCaptureOffsetVerifier.swift`) decides which offset is real; the band scores only propose one. Row `y` of the current frame must equal row `y + offset` of the previous one across the whole overlap, judging only rows that carry contrast and that actually moved — a row unchanged from the same row of the previous frame is fixed chrome, which cannot agree at any offset, and on a window capture such rows outnumber the scrolling content long before the chrome votes settle (at least 50% of them must agree; a row matches when at least 80% of its contrasty samples sit within 24 luma levels, counted per sample rather than averaged, since a mean hides the few columns where a repeating layout differs). When the scan's answer is rejected, the plausible `deltaRange` is swept directly (one pixel per step without `Set`/sort allocations) for offsets the frames do confirm, grouped into runs. One run is taken as the answer; among separated runs (a repeating layout confirms a wrong repeat as readily as the true offset) the one nearest the expected travel is taken, and only within 15% of it. When the previous frame is known to be stale — a manual scroll that could not be locked before Auto Scroll took over — even a single run must fit the expected travel.
- **Blank regions**: an overlap of blank page (`blank`: no row carries anything to see) distinguishes event-estimated motion from visually verified content: blank steps always invoke Vision, never train chrome/side/fade detectors or update `lastMatch` acceleration priors, are marked `safety: .tentative(reason: "blank-overlap-estimated")` (`hasUnverifiedBlankTravel == true`), and are bounded to at most one viewport (`blankCrossingLimit`). Past that limit the commit stops appending whitespace (`ignoredNoMovement`, `likelyReachedBoundary = true`, `safety: .tentative(reason: "blank-overlap-limit")`) while keeping the verified capture savable; if content reappears and matches visually, `consecutiveBlankRows` resets and safety returns to `.confirmed`. An overlap that carries content this check cannot judge (`noEvidence`) falls back to the score gates, which reject unverified jumps >2× expected travel and pixel-tied distant runner-ups (`pixelGap < 0.5`, `pixelScore > 2.5`) and never commit an offset the frames actively contradict.
- **Plausible travel**: a page routinely delivers a fraction of the step it was asked to travel (Gemini gave 48 px of a 160 px step), so a single confirmed run is committed at whatever distance it sits, down to 18 px, and it bypasses `stronglyContradictsKnownStep` — the frames confirming an offset over the whole overlap beats any expectation of how far the page should have moved. Several confirmed runs mean the frames cannot say which is real, since a repeating layout lines up at more than one distance and one may be an intermediate frame caught mid-scroll; one of them must then sit within 15% of the requested step. `allowsSettledPartialStep` still lowers the expected step to what Vision measured on a viewport verified as settled, which is how a short travel is found on the retry.
- **Sweep resolution**: the band of offsets the frames confirm can be a single pixel wide, so the sweep walks every offset in the plausible range rather than sampling it — a strided walk steps over the answer. The check reads a 160x64 grid per offset, dense enough to tell one offset from its neighbour on a page of text; a sparser grid confirmed both and left nothing to choose between them.
- **Verification plan**: which sampled rows carry content, which of those are fixed chrome, and where along each row the contrast sits are properties of the frame pair, not of the offset. `ScrollingCaptureOffsetVerifier.plan` measures them once per frame pair, the guided, Vision and recovery searches all share it, and each offset's verdict is remembered across them (with exact per-row early exit on unsafe luma reads). Rows are sampled over the whole scrolling area rather than over each offset's overlap, so every offset is judged on the same rows.
- **Faded bands say nothing**: a page that fades its content out towards a pinned footer redraws the same rows paler as they move into the band, so the correct offset still leaves them disagreeing. Verification therefore treats the measured fade depth as extra footer: on a Gemini conversation the faded rows outnumbered the clear ones and voted the true 160 px step down to 48%, just under the bar, while no other offset reached 22%. This depends on the fade depth having been measured, which needs a few frames that aligned first; until then a heavily faded page leans on Vision.
- **Vision as conditional cross-check and recovery**: `VNTranslationalImageRegistration` runs whenever the conditional fast-path gate does not confirm the pair, providing cross-validation (`fastGuidedMatchDisagreesWithVision` triggers a `.guidedVision` re-match) and `.recoveryVision` search when guided matching finds nothing. Alignment path (`initial-frame`, `fast-guided`, `guided-vision`, `recovery-vision`, `no-movement`, `duplicate-boundary`, `alignment-failed`, `height-limit`) and `didInvokeVision` are reported per commit.
- **Duplicate-boundary rejection**: near-zero frame difference with no strong Vision movement and no match (or a likely duplicate boundary) yields `ignoredNoMovement` with `likelyReachedBoundary = true`, which powers end-of-content guidance and auto-finish.
- **Safety**: `ScrollingCaptureStitchSafety` marks each update `confirmed`, `tentative(reason)`, or `unsafe(reason)`; final output is built from accepted slices only.
- **Outcomes**: `initialized`, `appended(deltaY)`, `ignoredNoMovement`, `ignoredAlignmentFailed`, `reachedHeightLimit`. Appends clamp to the remaining `maxOutputHeight` budget (`ScrollingCaptureConfiguration.maxOutputHeight = 32768` px).
- **Memory**: a committed strip is copied out of its frame, so the stitcher keeps the base frame, the newest frame and the output rows, not every frame it has seen. Smaller Auto Scroll steps therefore cost time, not memory.
- **Output**: `mergedImage()` concatenates the committed slices, then the uncommitted tail and the footer band from the newest accepted frame, into the final `CGImage` (cached until the next append). The header stays once at the top as part of the first frame, and the footer appears once at the end in the state the capture finished in. `outputHeight` counts all of it, so the preview and the height limit never lag behind. The final tail is the one place a fading page can still show through. `makePreviewSnapshot()` produces the immutable slice snapshot for background preview rendering, and `previewImage(maxPixelWidth:maxPixelHeight:)` delegates to `ScrollingCapturePreviewTileCache`.

## Auto Scroll

- Available after the first frame is locked (`ScrollingCaptureAutoScrollPolicy.canToggle` requires `phase == .capturing` and at least one accepted frame).
- Requires Accessibility permission: `requestAccessibilityPermissionForAutoScrollIfNeeded()` checks `AXIsProcessTrusted()`, prompts once via `AXIsProcessTrustedWithOptions`, and degrades to manual guidance when denied.
- Closed-loop stepping, not a continuous 40ms firehose. `ScrollingCaptureAutoScrollController` walks:

  `idle → emittingBoundedStep → waitingForSettle → requestingCommit → waitingForCommitResult → decidingNextAction`

  A new synthetic step never starts while the previous commit is pending.
- Each step posts a short burst of `CGEvent` scroll-wheel events (`deltaY = -8` pixels, 16ms tick spacing) sized to about 12% of the selected region height (clamped 16–120 pt — two wheel ticks at least, since a single 8 px tick on a 1x display never aligned — never more than 15% of the region on regions tall enough for that, and never more than 35% on small ones, so frames keep most of the viewport in common — alignment has only the overlap to work from, and a long step on a page with large flat areas leaves too little). It then waits 300ms, long enough for the page to finish scrolling and settle, waits for live frames captured after the last synthetic event (preferring two post-event frames, with a still-capture fallback), and only then requests one stitch commit. If a commit appends less than half of the expected step, the next burst is the smaller retry size so leftover movement is captured instead of skipped.
- Synthetic events still accumulate `pendingScrollDistancePoints` for the current step’s expected delta, but they do **not** schedule the manual-scroll commit loop. Manual scrolling keeps the existing event-driven settle/commit path.
- The stitch commit uses the observed wheel distance when the global monitor saw the burst, otherwise the posted step distance, as `expectedSignedDeltaPixels`. That expected delta is **not** clamped to the last accepted match, so a small false stitch cannot pin later steps to the wrong overlap. The stitcher also rejects a match that strongly contradicts the current expected step unless Vision and confidence independently support it.
- Retry steps (no new content yet, a failed alignment, or an undersized append) use a smaller burst and a longer 450ms settle. Ten consecutive settled no-movement/boundary observations auto-finish, and any step that appends resets the count: a page stops short of its end while it loads the next stretch, finishes an animation, or settles a sticky element, and two quiet steps used to be read as the end. Three consecutive alignment failures stop auto scroll so the user can continue manually. Height limit still auto-finishes immediately (`maxOutputHeight` is 32768 px, which a long page does reach — a 1534 px wide Gemini conversation filled it after 177 appends).
- Alignment failures do not pause the session while Auto Scroll is driving, and the `slowDown` guidance stays with manual scrolling, where it means something. The last manual viewport is committed before the first synthetic burst only when manual scrolling left pending distance, and a viewport that will not lock no longer stops Auto Scroll. Its manual travel is added to the first step's expected distance instead, and that step may only commit an offset that fits it (`requiresExpectedTravel`), so a stale frame cannot be spliced to a wrong repeat of the layout. Three failures still stop Auto Scroll. While the ten end-of-page steps run, the HUD already shows the end-reached guidance, so Done can cut the wait short.
- The pointer must stay inside the region (16pt hover padding). When it leaves mid-step, Auto Scroll pauses without committing a stale/partial frame and resumes when it returns.
- Done stops posting events, waits for the active step and commit lane to go idle, then always performs a final settled-frame commit so the last viewport is not dropped after Auto Scroll zeroed pending distance. Cancel invalidates the active step and ignores late commit callbacks.
- `ScrollingCaptureAutoScrollPolicy.stitchAction(for:consecutiveNoMovementCount:)` maps stitch updates to `keepScrolling` / `retryStep` / `stopScrolling` / `finishCapture`.
- Session-summary metrics include `autoScrollTicks`, `autoScrollSettledCommits`, and `autoScrollRejectedStaleFrames`. Stitch debug lines add `autoScrollPhase`, `lastSyntheticEventAgeMs`, and `postEventFrames` while Auto Scroll is driving.

## Preview Truth Badge

`ScrollingCapturePreviewTruthState` tells the user whether the rail shows committed truth:

| State | Badge | Meaning |
| --- | --- | --- |
| `ready` | — | No frame locked yet |
| `committedOnly` | Captured | Rail shows latest stitched result |
| `liveSynced` | Live | Live viewport matches committed output |
| `liveAhead` | Syncing | Live viewport is ahead of uncommitted scroll |
| `pausedRecovery` | Paused | Alignment/stream paused; slow down |
| `finalizing` | Finishing | Sealing the stitched result |
| `saving` | Saving | Writing the final image |

- Lag is computed from live-publish vs last-committed timestamps with a 90ms tolerance (`previewCommitLagMs`); `liveAhead` occurrences feed session metrics.
- The raw live viewport shows only before the first stitched preview locks; once locked, `previewImage` stays strictly stitched and monotonic (`previewRevision`), never toggling back to raw frames. Stream/scroll motion while stitching or preview rendering is catching up drives a lightweight activity indicator (`isLiveActivityActive`) without counting as `isPreviewCaughtUp`, holds `liveAhead` with a 250ms settle hysteresis to prevent post-commit badge flicker, and surfaces recovery guidance during prolonged sync lag (≥900ms) without clearing the preview or shifting controls.

## Finish and Save

1. `finish()` stops auto scroll, waits for `anchorLockTask` and the commit lane to go idle (`commitScheduler.waitForIdle()` plus in-flight refresh), then enters `.finalizing`.
2. `captureSettledFinalEvidence` runs `ScrollingCaptureFinalFrameVerifier` independently of Auto Scroll's `activeStep`, verifying viewport stability across a 100ms quiet window (up to 4 bounded samples comparing a fresh post-input stream frame or fresh stills) so settled short tail steps (e.g. 12/80 px) commit with `allowsSettledPartialStep = true` while mid-motion frames stay rejected.
3. A final `refreshPreview` runs with the verified evidence and residual expected travel to seal the visible viewport, then a retry runs if `committedOutputRevision == 0`.
4. The live stream stops (recording final `StreamStats`), and `ScrollingCaptureStitcherStore.renderFinalMergedImage(generation:expectedRevision:traceContext:)` builds the full-resolution `CGImage` once on `processingQueue`, verifying its `outputRevision` matches `committedOutputRevision`.
5. `ScreenCaptureManager.saveProcessedImage(_:to:format:scaleFactor:)` writes the file at the session's native output scale and emits `captureCompletedPublisher`.
6. `ScreenCaptureViewModel`'s single subscription routes the URL into `PostCaptureActionHandler.handleScreenshotCapture(url:)` — Quick Access, clipboard, auto-open, and history behave identically to a standard screenshot. See [`POST_CAPTURE.md`](POST_CAPTURE.md).
7. Missing/mismatched final renders or save failures never report success with an older image: the session returns to `.capturing`/`.paused` with recovery guidance while keeping the stitcher and current preview ready for another Done attempt.

## Metrics and Debug Logging

- `ScrollingCaptureSessionMetrics` (`ScrollingCaptureMetrics.swift`) accumulates per-session counters: scroll events, live-preview starts/failures/gaps, stream telemetry (`streamCallbacks`, `streamCompleteFrames`, `streamDroppedFrames`, `streamFrameAgeAvgMs`, `streamSurfaceHoldAvgMs`, `streamSurfaceHoldMaxMs`), bridge commits (`bridgeCommits`), commit schedule/coalesce counts, stream vs still-fallback commits, refresh durations by reason, stitch outcomes, alignment paths, Vision invocation & recovery latency (`visionInvoked`, `fastPathSkippedVision`, `recoveryStitchP95Ms`, `recoveryStitchMaxMs`), safety counts, finalizing duration, blocked inputs.
- The summary flushes once per session (reason `saved`/`cancelled`) as a `ScrollingCaptureDebug session-summary` debug line plus an info-level metrics line.
- Debug lines go through `DiagnosticLogger` into `~/Library/Logs/Snapzy/snapzy_YYYY-MM-DD.txt`. Filter them with:

```bash
grep 'ScrollingCaptureDebug' "$HOME/Library/Logs/Snapzy/snapzy_$(date +%F).txt"
```

- When a commit fails to align twice over, both frames can be written to `~/Library/Logs/Snapzy/UnalignedFrames/` and the `stitch-update` line names them in `framesDumped`. The frames are raw screen content, so this is off unless diagnostics are on **and** the hidden switch is set (`defaults write com.trongduong.snapzy diagnostics.scrollingCapture.dumpUnalignedFrames -bool YES`; the Debug build uses `com.trongduong.snapzy.debug`). At most three pairs per session, encoded off the main thread, and deleted on the same retention as the daily logs. A capture that stalls on a live page cannot always be reproduced from a saved copy, and the pair is what makes the failure workable.
- Useful events: `live-stream-started`, `live-stream-fallback`, `live-frame-sample`, `commit-frame-selected`, `stitch-update` (outcome, safety, confidence, delta error, durations), `refresh-failure`, `session-summary`.
- Session guidance, runtime badges, preview captions, and recovery toasts are localized through `L10n.ScrollingCapture*`; keep them in sync with [`LOCALIZATION.md`](LOCALIZATION.md).

### Performance baseline

Run the deterministic accuracy corpus, independent holdout corpus, legacy-vs-conditional-Vision A/B parity comparison, and synthetic-clock replays on macOS with `./scripts/run-scrolling-capture-accuracy-benchmark.sh --strict`. The command checks output pixels against an independent source image, scores the actual slice boundaries, checks rejection of same-height row corruption, compares every step decision between always-Vision and conditional-Vision, and replays delayed/dropped frames and manual-scroll timelines with a synthetic clock. Run `--timing` separately for optimized stitch, recovery, and thumbnail timings as the output grows. The replay uses the production frame ring, manual scroll engine, and stitcher with a small command-line driver.

For live profiling in Debug or Release, add `-perf.scrollingCaptureSignposts YES` to the app's launch arguments. In Instruments filter for subsystem `com.snapzy.perf` and category `ScrollingCapture`. Every lifecycle event and internal stage (`Convert stream frame`, `Stitch frame`, `Rasterize frame`, `Vision registration`, `Search offsets`, `Sweep offsets`, `Copy strip`, `Still fallback`, `Render preview`, `Render full image`, `Layout HUD`, `Layout preview window`, `Update preview layer`, `Finish capture`, `Save image`) carries numeric `session`, `step`, `frame` and `revision` tags. A frame number of zero denotes an operation without an associated stream frame, including still captures. The stream-receipt event carries callback uptime in its payload, and the delivery event carries the frame's capture uptime. Model and layer updates mark work submitted to the UI. Use the display or compositor trace to measure actual presentation. See the [numbered-row fixture and recording protocol](../scripts/fixtures/scrolling-capture/README.md).

## Key Files

| File | Responsibility |
| --- | --- |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureCoordinator.swift` | Session orchestration: windows, scroll monitoring, commit lane, auto scroll, finish/save |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureAutoScrollController.swift` | Closed-loop Auto Scroll state machine: one bounded step, settle, one commit |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureTypes.swift` | `ScrollingCaptureSessionModel`, phases, runtime states, truth states, guidance, auto-scroll policy |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStitcher.swift` | Vertical stitcher: fast guided match, Vision recovery, chrome/side votes, edge-fade tail, safety, merged/preview output |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureOffsetVerifier.swift` | Whole-overlap offset confirmation over rows that carry content |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStickyEdges.swift` | Per-row and per-column voting for fixed header/footer chrome and static side columns |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureEdgeDimmingDetector.swift` | Luma plane for row comparisons and per-page bottom-edge fade depth measurement |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureManualScrollEngine.swift` | Deterministic event-driven manual scroll scheduler, overlap/bridge frame selector, Auto Scroll handoff reconciliation, and decoupled `Done` settled-frame verifier |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureFrameSource.swift` | Region-scoped `SCStream` (`queueDepth: 3`, `minimumFrameInterval` rate limit, early surface release, `StreamStats`) |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureFrameRing.swift` | Bounded frame history (12 frames / 64 MB cap, ≥2 newest retained) and `nonisolated Sendable` `ScrollingCaptureFrameStability` |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureCommitScheduler.swift` | Serial commit lane coalescing to the latest pending request |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureCommitFrameNormalizer.swift` | Uniform pixel scale for frames entering the stitcher |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureHUDWindow.swift` | Floating non-activating control panel (Start/Done/Cancel/Auto Scroll) |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureHUDView.swift` | SwiftUI HUD content and action buttons |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCapturePreviewWindow.swift` | Non-interactive floating preview rail window + display-coalesced frame updates (`ScrollingCaptureDisplayUpdateCoalescer`) |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCapturePreviewView.swift` | SwiftUI rail content: truth badge, activity indicator, preview, reserved caption, single-authority layout constants |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCapturePreviewRenderer.swift` | Layer-backed `NSViewRepresentable` image surface (`.fit` scaling, implicit animations disabled) |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCapturePreviewTileCache.swift` | Incremental bounded-memory tiled thumbnail cache (`vImage` downscale + 2× vertical compaction) and immutable snapshot types |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCapturePreviewPipeline.swift` | Off-MainActor coalesced preview render pipeline (1 in-flight + 1 pending) and `processingQueue`-confined `ScrollingCaptureStitcherStore` |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureMetrics.swift` | Per-session metrics counters and summary context |
| `Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureSignpost.swift` | Opt-in local `OSSignposter` intervals/events (`com.snapzy.perf` / `ScrollingCapture`) tagged by session, step, frame, and revision |

## Related docs

- [`CAPTURE.md`](CAPTURE.md) — capture triggers, area selection, other screenshot modes
- [`POST_CAPTURE.md`](POST_CAPTURE.md) — what happens after the stitched image is saved
- [`QUICK_ACCESS.md`](QUICK_ACCESS.md) — overlay card behavior for the saved capture
- [`SHORTCUTS.md`](SHORTCUTS.md) — global shortcut registration and defaults
- [`PREFERENCES.md`](PREFERENCES.md) — scrolling hints and related capture toggles
- [`LOCALIZATION.md`](LOCALIZATION.md) — ownership of session copy
- [`STRUCTURE.md`](STRUCTURE.md) — subsystem ownership in the runtime map
