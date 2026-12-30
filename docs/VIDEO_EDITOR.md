# Video Editor

This doc covers the video editor in `Snapzy/Features/VideoEditor/`: windowing, the clip sequence (split / delete / reorder / trim / insert), zoom segments, Follow Mouse (Smart Camera), speed (timelapse) segments, background/padding, audio mixing, export, GIF resizing, and undo/redo. How recordings and their mouse/audio metadata are produced lives in [`RECORDING.md`](RECORDING.md).

## Timeline Coordinate System

The timeline is an **ordered sequence of clips** laid shoulder to shoulder. Each clip owns
a fixed structural slot, while its active in/out range determines what plays. The editor
uses three related time bases:

- **Structural timeline time** — `Σ clip.slotDuration`. The ruler, scrubber, viewport,
  clip strip, playhead, and effect tracks use this stable axis. Trimmed-out edge footage
  remains visible in its slot and is inactive/dimmed; neighboring clips do not ripple when
  a trim handle moves.
- **Playable sequence time** — `Σ clip.duration`. Active clip material is packed here for
  preview playback, speed lookup, and composition export; inactive trim slots are skipped.
  Black-screen gaps (`leadingGap`) the user opened stay in both.
- **Output time** — playable sequence time with speed segments applied.

`TimelineSequenceMap` converts playable sequence time to/from output time
(`toOutput` / `toSequence` / `rate(atSequence:)`).
`TimelineSequence` (`Models/VideoEditorTimelineClip.swift`) lays clips out and maps sequence
time ↔ source time. `layout(_:)` is the structural layout and `playableLayout(_:)` is the
compact playback/export layout.

Zoom and speed are authored directly in **structural timeline time**, independently from
the source time of any clip. Their blocks therefore stay at the position the user chose
when clips are cut, swapped, inserted, or reordered. Only playback/export performs a
structural → playable projection (`TimelineSequence.project(timelineRange:from:to:)`) to
remove inactive trim slots. An effect spanning a trim gap applies to every active piece on
both sides; an effect entirely inside inactive footage has no rendered material.

With one untouched primary clip (`!state.hasSequenceEdits`), all three axes equal source time,
so behavior matches the pre-sequence editor exactly.

## Entry and Windowing

```mermaid
flowchart TD
    A["Quick Access video/GIF card, History restore, URL open, or empty editor"] --> B["VideoEditorManager"]
    B --> C{"Source"}
    C -->|QuickAccessItem| D["VideoEditorWindowController(item:) — pauses Quick Access countdown"]
    C -->|URL| E["VideoEditorWindowController(url:, originalURL:)"]
    C -->|Empty drop state| F["VideoEditorWindowController() + VideoEditorEmptyStateView"]

    D --> G["VideoEditorState loads saved edit recipe + private source when present"]
    E --> G
    F -->|Video dropped| E
    G --> H{"RecordingMetadata available?"}
    H -->|Yes| I["VideoEditorAutoFocusEngine.buildPath — Follow Mouse"]
    H -->|No| J["Manual zoom workflow only"]
    I --> K["Trim / zoom / speed / background / audio / export settings"]
    J --> K
    K --> L{"Save ⌘S"}
    L -->|Video| M["VideoEditorExporter"]
    L -->|GIF| N["GIFResizer"]
    M --> O["offerPostExportUpload (cloud, gated)"]
```

- `VideoEditorManager` (singleton) tracks windows per Quick Access item id, per URL, and one empty editor; opening an existing item/URL reuses its window.
- Activation policy: switches the app to `.regular` (Dock + ⌘Tab) while an editor is open, reverts to accessory when the last editor/Annotate window closes.
- `VideoEditorWindowController` (`Managers/VideoEditorWindowController.swift`) creates a 1200×800 `VideoEditorWindow` centered on the main screen. Opening from a Quick Access item pauses that item's countdown (`QuickAccessManager.pauseCountdownForEditingItem`) and resumes on close.
- `windowShouldClose` routes through an unsaved-changes alert (Save / Don't Save / Cancel) driven by `state.hasUnsavedChanges`, mirrored to `window.isDocumentEdited`.

## State and Playback

- `VideoEditorState` (`VideoEditorState.swift`) is the central model: asset, trim range, zoom/speed segments, background, export settings, undo stacks. `VideoEditorPlaybackState` holds playhead/playing/scrubbing.
- Playback position comes from an `AVPlayer` time observer, limited to roughly 30 UI updates per wall second even during fast playback (the wall-clock gate is `0.8/30` s, below the period, so jittery callbacks are not dropped at 1×). Scrubbing uses a chase seek: the playhead follows every event, at most one frame-exact player seek is in flight, the latest target is issued when it lands, and `endScrubbing` flushes it. An item-end observer handles the source asset's end. Space is routed by `VideoEditorWindow` through the same Play/Pause action as the transport button, while text fields retain normal Space input.
- When a Snapzy recording has an editor audio source sidecar, the state's asset URL is swapped to the multitrack sidecar (`editorAssetURL(for:metadata:)`) while save/replace keeps targeting the user-facing compatible file.

## Reopen and Continue Editing

- Every successful in-place Video Editor Save persists a versioned edit recipe in `Application Support/Snapzy/VideoEditorSessions/`. The recipe includes the ordered cut/trim timeline, zoom blocks, speed blocks, background, audio/export settings, recording metadata, and (when present) Studio cursor/camera settings and captions. Those last three are optional fields (`decodeIfPresent`), so manifests from before them still open and the schema version stays 1.
- The first commit also preserves a private source snapshot captured before rendering. When the file is reopened from Quick Access, History, or a direct URL, `VideoEditorState` loads that snapshot as its editing asset while keeping the current rendered file as the replacement target. A later Save therefore applies the recipe to the original source again instead of applying edits to an already-rendered export.
- The sidecar is keyed by the current media path and validated against its size, modification time, and extension. A missing, invalid, or incompatible sidecar falls back to opening the flattened media as a legacy session.
- Temporary capture (`after capture → save = false`) commits the rendered file at its temp URL and keeps the recipe with the Quick Access card. Quick Access Save later promotes both the media and its editor session package to the export destination. Saved capture (`save = true`) keeps the package keyed at the existing destination.
- Session packages are removed with explicit capture deletion and are swept with history retention when their media path is no longer active; clearing all history clears the packages as well.

## Trim

- Visual timeline `Components/VideoEditorVideoTimelineView.swift` with the clip strip (`VideoEditorClipStripView`); GIF sources keep the old continuous filmstrip (`VideoEditorVideoTimelineFrameStrip`) since they have no clip sequence.
- Frame extraction uses an adaptive `FrameExtractionProfile` — 12 / 16 / 25 frames depending on track/duration, default 25 with zero tolerance.
- Thumbnails are sampled at each timeline cell's center (`(i + 0.5) / count × duration`), so cell `i` of the frame strip represents the time window `[i/count, (i+1)/count)` of the duration and stays aligned with the ruler and playhead at every zoom level. A failed decode falls back to the neighboring slot's frame so the slot count and time mapping stay exact.
- Trim is per clip and **non-destructive**: each clip keeps `sourceDuration` for its whole backing asset, plus a fixed `slotStart`/`slotEnd`. Dragging an edge changes only the active in/out range inside that slot; the dimmed unused footage stays visible and dragging outward restores it. Minimum clip length `TimelineClip.minDuration` (0.1 s).
- `state.trimStart` / `trimEnd` are derived from the first/last primary clip. GIF keeps its own stored window and still records `EditorAction.trimStart/trimEnd`.

## The Clip Sequence

`TimelineClip` (`Models/VideoEditorTimelineClip.swift`) is one segment of the timeline: a
window onto some source asset.

```swift
enum Source { case primary; case file(url: URL) }
let sourceDuration: TimeInterval   // whole asset — the bound for re-extension
var sourceStart / sourceEnd        // in / out points
let slotStart / slotEnd            // fixed structural timeline slot
```

`state.clips` is the single source of truth, seeded on load with one primary clip spanning
the recording. It replaced the previous `CutSegment` removed-ranges + appended `MergedClip`
model. A trim now leaves the clip's structural slot in place and marks only the out-of-range
edge footage inactive, so the handles and neighboring clips stay aligned.

| Action | Trigger | Effect |
| --- | --- | --- |
| Split | `S`, timeline scissors, or clip context menu | clip under the playhead becomes two clips at that frame; both halves must clear `minDuration` |
| Delete | `⌫`, timeline trash, or context menu | clip removed, everything after it ripples left; never leaves the timeline empty |
| Reorder | drag a clip body past its neighbour's midpoint | clips swap order |
| Move | drag a clip body into empty timeline space | leaves a black-screen gap that preview and export both render; its in-sync recording audio moves along. Close Gap removes it |
| Trim | drag a selected clip's yellow edge handle | non-destructive in/out change inside its fixed slot; unused edge footage stays visible and inactive |
| Insert | timeline `+` | `.file` clip inserted at `state.insertionIndexAtPlayhead` — on a clip boundary if the playhead sits on one, otherwise after the clip on screen |

All of them are undoable: `EditorAction.addClip` / `removeClip` / `updateClip` / `moveClip` /
`splitClip`. A trim drag collapses into one entry via `beginClipTrim` / `endClipTrim`.

### UI

`Components/VideoEditorClipStripView.swift` draws one rounded block per clip with a 3 pt gap,
its own thumbnails, a yellow border plus chevron trim handles when selected, and a tint +
filename badge for inserted clips.

- Pointer-down **selects** the clip, so activation is deterministic even for clicks the
  system never reports as a drag. Travel up to 5 px is a plain **click**: it parks the
  playhead where you clicked. Past that it becomes a **move / reorder** drag (`VideoEditorClipDragResolver`):
  moving in open space positions the clip freely with magnetic snapping (opening or closing
  black-screen gaps), while dragging into an adjacent clip glides smoothly over it and
  switches into **reorder** mode once the clip's leading edge (dragging left) or trailing
  edge (dragging right) crosses a neighbour's midpoint. Releasing before crossing the
  midpoint settles cleanly without mutating trimmed slots. When zoomed in (`contentWidth > viewportWidth`),
  dragging a clip body or trim handle into the leading/trailing 36 pt viewport edge zone
  auto-scrolls the timeline smoothly (quadratic ramp 180–1200 pt/s, pausing playhead
  auto-follow while active and stopping at source/timeline bounds or inward reversal), and
  an off-screen reorder drop indicator pins to the visible viewport edge.
- A drag on the empty part of the lane **scrubs the playhead**, as does the ruler above.
- A selected clip's chevron trim handles stay inside the clip at normal widths (≥ 36 pt,
  with 4 pt inward reach at ≥ 48 pt and zero outward bleed) and require 2 px of travel so
  jittery clicks never nudge the in/out point. On narrow clips (< 36 pt — including a clip
  trimmed down to `minDuration` even at max 20× zoom), the selected handles shift outward into
  available strip space (clamped to `[0, timelineWidth]`) so the user can always drag a handle
  to extend the clip back out while keeping a grabbable body span in the center for drag/swap.
- Clips, gap overlays, and transition seam buttons all cull to `viewport.renderRange`
  (keeping the selected clip, active drag, hovered gap, and open transition popover mounted).
- Primary-clip thumbnails are sampled from the existing `frameThumbnails` array (no
  re-extraction): the full source strip is laid out at the active scale then shifted left by
  `sourceStart`, so each frame stays under the moment it belongs to. Inserted clips get their
  own strips from `VideoEditorClipThumbnailCache`, keyed by URL so duplicates share one.

### Preview playback

The player holds one item per *source asset*, keyed on `TimelineClip.Source` — consecutive
clips cut from the same asset share an item, so an ordinary split costs a seek, not a reload.
The structural playhead snaps across inactive trim slots (`normalizedTimelineTime`). It only
rests where the export renders black (`allowsGapPlayhead`): in a gap the user opened, or over
imported audio running past the last frame. Snapped
times are quantized to the 600 timescale *inward* (`activeTimelineTime`): trim points are
arbitrary doubles, and rounding an off-grid in/out point to the nearest tick can land on
trimmed-out footage, where the internal seek finds no clip and silently leaves the transport
parked (the "stuck at trimmed start after the end" bug). `handlePlaybackTick` folds the
active item's source time back onto the structural axis, and `advanceToClip(after:)` hands
off at each clip's active out-point and rewinds at the end. The rewind parks the transport
and moves the playhead to 0 in one step (`pauseAtPendingPosition` + `seek(to: .zero)`) — the
parked end position is never published, so the playhead cannot flash at the end before
rewinding. `play()` distrusts a transport parked at the end of playable material: if the
item's position sits at/past the last active out-point while the playhead claims an
earlier time (a rewind seek that never landed), Play re-anchors the transport to the
playhead's claimed position before starting, so replay cannot loop end → rewind → parked.

## Timeline Zoom / Pan

- The timeline maps the full duration onto `contentWidth = viewportWidth × zoomLevel`; every child (ruler, frame strip, trim handles, zoom/speed tracks, playhead, scrub gesture) keeps its `time/duration × width` math and simply receives the scaled width.
- `VideoEditorTimelineViewport` (`Models/VideoEditorTimelineViewport.swift`) owns the zoom window: `zoomLevel` (1 = fit, cap 20× and at least 1 s visible), `scrollOffset`, and playhead-anchored zoom math. It lives on `state.timelineViewport` and is UI-only (not undoable, not persisted).
- Zoom in/out: pinch on the timeline (anchored at the playhead), ⌘+scroll wheel over the timeline (anchored at the cursor), the −/%/+ cluster in the playback controls bar's right section (`TimelineZoomControls`, tap the % to fit), or ⌘= / ⌘- / ⌘0 (fit).
- Pan: plain scroll inside the timeline — two-finger/trackpad scrolling pans 1:1 (content follows the fingers) and a mouse wheel's vertical notches scroll the timeline forward/back (wheel down reveals later content), with momentum tail events included. Coarse (non-precise) wheel deltas are amplified (`VideoEditorTimelineViewport.pan`).
- Scroll handling lives in `TimelineScrollCatcher` (`Components/VideoEditorTimelineScrollCatcher.swift`): a non-hit-testable background view running a local `NSEvent` monitor scoped to the timeline bounds. `TimelineScrollHost` moves the tracks as one AppKit view driven by `viewport.scrollOffset` (no `ScrollView`), so zoom anchoring and playhead follow write the offset directly.
- While playing, the viewport page-scrolls to keep the playhead visible (skipped while scrubbing or edge auto-scrolling a clip drag/trim — the user is in control).

## Zoom Segments

- `ZoomSegment` (`Models/VideoEditorZoomSegment.swift`): `duration` 0.5–30 s (default 2), `zoomLevel` 1–4x (default 2), `zoomCenter` normalized 0...1, `ZoomType.auto/.manual`, `followSpeed`, `focusMargin`. `ZoomSegment.centered(at:)` places a new segment centered on the playhead; the **Z** key adds one (`VideoEditorMainView` keyboard shortcut).
- Transitions: ease-in-out cubic (`ZoomCalculator.easeInOutCubic`), `transitionDuration` default 0.4 s clamped to 0.15–0.75 and to 45 % of the segment per edge; the editor-wide `state.zoomTransitionDuration` is user-adjustable in the left sidebar's Zoom panel.
- `Services/VideoEditorZoomCalculator.swift` computes per-frame zoom progress/crop rects; shared by preview and the export compositor.
- UI: zoom timeline track (`VideoEditorZoomTimelineTrack` + `VideoEditorZoomBlockView`), center picker (`VideoEditorZoomCenterPicker`, with presets top-left/top-right/bottom-left/bottom-right/center), live preview overlay (`VideoEditorZoomPreviewOverlay`), settings popover (`VideoEditorZoomSettingsPopover`).
- Track interaction: a tap on a zoom block activates it for editing (selects it and opens the left sidebar's Zoom panel), a double-tap re-opens the configuration, and a drag moves/resizes it. Hit-testing prefers a block's **true-time span** over its grab area, so a short block never steals activation from a neighbour.
- Blocks are drawn at their **true duration** (`TimelineSegmentBlockGeometry`, `Components/VideoEditorTimelineSegmentBlockGeometry.swift`). A very short block gets a 4 px floor centred on its span so it stays visible; grab tolerance is a separate invisible hit area (≥ 18 px, 4 px outside each edge), so making a block grabbable never makes it look longer. The resize zone is 8 px inside each edge, capped at a third of the hit area so tiny blocks keep a movable middle. The block shows its duration when wide enough, and live while dragging.
- Drag math is shared with the speed track (`VideoEditorTimelineSegmentDragResolver`, `Services/VideoEditorTimelineSegmentDragResolver.swift`): the grab offset is kept for move and both edges (no jump on grab); a start-edge drag never moves the end and an end-edge drag never moves the start (min duration 0.5 s); a move keeps the duration. Snapping runs before the resolver, and the snap guide only shows when the snap survived clamping.
- Blocks never scale or tween while dragging: only chrome colour/opacity animates, and block geometry runs under `.transaction { $0.animation = nil }` so it tracks the pointer 1:1.
- The block is never resolved through a clip's source range. Reordering `[A][B]` to `[B][A]` leaves a zoom at the same structural timeline position; moving it across a seam is a continuous pointer-driven operation with no re-hosting or source-time jump. This also allows a manual zoom to cover an inserted clip.
- Preview and export project the direct timeline range onto active material only when needed. A trim gap can remove rendered frames from the range without mutating or moving the authored block.
- Tap-to-add is offered over any active video clip, including inserted clips. The placeholder is hidden over an inactive trim edge, while context-menu/drag editing can still place a range that bridges a trim gap.

## Follow Mouse (Smart Camera)

- `Services/VideoEditorAutoFocusEngine.swift` `buildPath` consumes `RecordingMetadata` (see [`RECORDING.md`](RECORDING.md)) and reconstructs a smooth camera path: dead-zone around the current center with adaptive shrink under motion, exponential smoothing, cursor-speed clamp, last-visible-position fallback when the cursor leaves the capture, resample to ≤60 Hz, all clamped to the frame.
- `AutoFocusSettings` (`Models/VideoEditorAutoFocusSettings.swift`): `followSpeed` range 0.2–1.0 (default 0.55), `focusMargin` range 0.2–0.9 (default 0.45), `defaultZoomLevel` 2.0.
- New zoom segments default to `.auto` when mouse metadata exists and the playhead is over primary material; otherwise they use `.manual`. An auto segment that crosses inserted media holds its last known center because inserted media has no recorded cursor path. Primary auto-focus samples are remapped to the current structural clip order without interpolating through unrelated source frames.

## Speed (Timelapse) Segments

- `SpeedSegment` (`Models/VideoEditorSpeedSegment.swift`): `rate` 0.25–8x (presets 0.25/0.5/1/2/4/8), min duration 0.5 s; segments cannot overlap (state-level validation).
- `TimelineSequenceMap` (`Services/VideoEditorTimelineTimeMap.swift`) is the single playable-sequence↔output time-mapping authority reused by export, preview, and the file-size estimate. Speed segments are authored in structural timeline time and projected onto active material only for playback/export, so cuts, trims, inserts, and reorder do not move the block.
- The speed track mirrors the zoom track's interaction model: one direct timeline block per segment drawn at its true duration, pointer-driven drags that remain continuous across clip seams, and tap-to-add available on every active video clip (see [Zoom Segments](#zoom-segments)).
- Speed blocks may not overlap enabled neighbours. At drag begin the track captures the free gaps between enabled neighbours (`VideoEditorTimelineSegmentDragResolver.freeGaps`): an edge stops at the neighbour; a move keeps its duration and rests against the neighbour, hopping into the next gap only once that placement is nearer the pointer. The resolver always returns a valid range, so the preview never falls back to a stale value mid-drag, and the committed range always passes `clampedSpeedRange`.
- Export applies `scaleTimeRange` to composition video + audio tracks in reverse segment order, remaps zoom times and auto-focus keyframes into the scaled timeline, and preserves audio pitch via `audioTimePitchAlgorithm = .spectral`.
- With a speed track, preview builds the same speed-scaled clip sequence used by export and plays that composition at 1×. The playhead maps composition output time back to the structural timeline. This keeps the video after a 4×/8× block continuous instead of depending on an `AVPlayer.rate` callback at the edge.
- A user seek or clip handoff parks the player until the destination position lands; Play/Pause intent is preserved independently of delayed UI callbacks. Clip or speed edits rebuild the preview composition before playback resumes.
- Video only — the GIF save path does not bake timeline edits, so the speed track is hidden for GIF sources.

## Left Rail and Sidebars

- A slim icon rail (`Components/VideoEditorLeftRail.swift`, `VideoEditorLeftRail`) sits on the leading edge of the workspace and owns the left sidebar: **Background** (`paintpalette`) opens `VideoEditorVideoBackgroundSidebarView` (240 pt), **Zoom** (`plus.magnifyingglass`) opens `ZoomSettingsContent` (320 pt), **Cursor** (`cursorarrow.rays`) opens `VideoEditorCursorSettingsPanel` (240 pt), **Camera** (`person.crop.square`) opens `VideoEditorCameraSettingsPanel` (240 pt) — the zoom configuration that used to live in the right sidebar. Inactive icons render in secondary gray; the active icon takes the accent color over a soft accent surface. Tapping the visible panel's icon collapses the sidebar; tapping another entry swaps the panel (`state.selectLeftSidebarPanel`).
- Selecting a zoom block (`state.openZoomConfiguration`) switches the rail to the Zoom panel and expands the sidebar. The toolbar's sidebar toggle (⌘B) collapses/expands whichever panel is active; the former right-sidebar toggle and its ⌘⇧B shortcut were removed with the right sidebar. GIF mode shows neither (GIF editing is dimension-only).

## Timed video effects

Open **Effects** in the left rail, choose **Pixelate** or **Blur**, then drag a rectangle on the paused video. The inspector sets start time, duration and strength. Drag a block in the effects track to move it, or drag either edge to resize it. Overlapping masks are supported. Select a mask in the list to edit a block hidden behind another one. Delete removes the selected mask.

Masks use normalized source coordinates and structural timeline seconds. They follow the image through zoom and canvas transforms. Trimming, cuts, playback rate changes, undo and saved projects retain this mapping. Preview and export share a Core Image renderer. Export requires the video compositor whenever a mask is present.

### Follow a moving object

Masks stay fixed by default. To follow a moving label or object, pause on a clear frame, draw a tight rectangle around it and set the interval. Choose **Track object**. Snapzy uses Apple Vision on this Mac to follow the selection forwards and backwards from the playhead. Cancelling leaves the original mask in place. One undo removes a completed pass. The project stores timed rectangles so reopening it does not require another analysis.

When tracking loses the object, the effect covers the full frame for the unverified part of the interval. This also applies to new footage exposed by extending the mask. Choose **Show first gap** to review the first affected frame. Shorten the interval and draw a new mask where the object reappears. **Remove tracking** keeps a fixed mask at the current tracked position, or at the original selection if the current frame has no match.

Review the entire exported interval before sharing. A tracker can follow the wrong object without detecting a loss. Blur and pixelation can leave some information legible. A saved project still contains the original media.

### Freeze frame

Position the playhead over active footage, choose **Effects → Freeze frame**, set the length in seconds and click **Insert at playhead**. Select the resulting still to change its duration, split it or delete it. If a cut would leave less than 0.1 seconds of active footage at either edge, Snapzy places the still on the adjacent seam.

The project stores the exact presentation timestamp of the selected frame with a reference to the original clip. Preview and export stretch a single sample in memory. The still keeps its chosen playback duration inside a speed segment. Audio pauses across the new interval. Later clips, effects and bookmarks shift together. One undo restores the previous timeline.

## Cursor Layer (Studio recordings)

- Available when the recording's metadata has `cursorCapture` and `isCursorBaked == false` (`VideoEditorState.hasEditableCursor`, Studio recording — see [`RECORDING.md`](RECORDING.md)). The editor then edits the cursor-less source (`studioSourceFileName` or the audio source). Other recordings show a notice in the Cursor panel and no controls.
- `VideoEditorCursorSettings`: show, size (0.5–3×, hotspot stays fixed), smoothing (0 = raw samples; forward-backward exponential filter, τ ≤ 120 ms, no lag), hide when idle (delay 0.5–5 s, 0.2 s fade), always use arrow, click effect (none / ripple / ring while held) + color, click sound (default off) + volume. Every change is one undo step (`EditorAction.updateCursor`; slider drags commit once on release). Session persistence is phase 6.
- One pure resolver, two renderers: `VideoEditorCursorResolver.resolve(sourceTime:)` (recording time) feeds the export layer `VideoEditorCursorLayer` (Core Image, `.source` space, so zoom scales it) and the preview `VideoEditorCursorOverlayView` (SwiftUI `Canvas` in the source-space overlay host, redrawn on playback ticks). Export maps output → playable sequence → primary source time with `VideoEditorSourceTimeMapping` (speed, cuts, reorder; nothing over inserted files); preview maps the structural playhead through the active placement. Sprites load once per metadata (`VideoEditorCursorSpriteStore`, arrow fallback). The Studio recording flatten pass uses the same layer with `.recorded` settings and an identity mapping.
- Click sound (`VideoEditorClickSound`): a synthesized click (no bundled audio). Export writes a mono PCM lane with clicks at their output times (merged when < 60 ms apart, e.g. at 4×) and adds it as an extra audio track; muted exports skip it. Preview: `VideoEditorClickSoundPlayer` (AVAudioEngine) schedules clicks within a 150 ms look-ahead at host time on each playback tick; seeks and pauses drop what was scheduled.

## Camera Layer (Studio recordings)

- Available when the recording has a camera sidecar (`RecordingMetadata.cameraSource`, file present: `VideoEditorState.hasEditableCamera`); otherwise the Camera panel shows a notice. Settings start from the overlay placement used while recording (`VideoEditorCameraSettings.recorded`).
- `VideoEditorCameraSettings`: show, shape (rectangle / square / circle), size (8–60 % of the video width), center (one of nine anchors), mirror, reset to the recording layout. Position and size are relative to the video rect, while the layer is drawn in canvas space (after zoom and background, never zoomed). Undo via `EditorAction.updateCamera` (slider drags commit once).
- Export: `VideoEditorExporter.addCameraTrack` lays the sidecar out clip by clip like the screen track (same source windows, empty over inserted files and past the sidecar end) and speed-scales it the same way; the compositor reads it as the `.camera` auxiliary track and `VideoEditorCameraLayer` draws it into the video rect the compositor passes (`VideoEditorStudioLayerContext.videoRect`, padding included), skipping recorded gaps. `VideoEditorCameraRenderer` (aspect fill, mirror, rounded-rect mask) is shared with the Studio recording flatten pass.
- Preview (D2, simplified): `VideoEditorCameraPreviewController` owns a second, muted `AVPlayer` on the sidecar, whose time axis is recording source time. On each playback tick the playhead is mapped to source time (same mapping as the cursor): while playing it runs at the current speed segment's rate and re-seeks when drift exceeds 120 ms; while paused/scrubbing it seeks exactly, coalescing seeks. Rendered by an `AVPlayerLayer` (corner mask and mirroring in Core Animation) in the canvas-space overlay host; hidden over inserted clips, trimmed footage and gaps.
- Drag the camera in the preview to move it (the canvas-space host takes the pointer only on the camera); it snaps to the nine panel anchors within 32 pt (`RecordingCameraOverlayPlacement.snapThreshold`, square distance) and stays inside the video (`VideoEditorCameraSettings.draggedCenter`). One undo step per drag.
- Hide the camera for stretches: `VideoEditorCameraSettings.hiddenRanges` in SOURCE time (follow cuts, reorder and speed; saved and undone with the camera settings). Camera timeline track (`VideoEditorCameraTimelineTrack`, shown with an editable camera): double-click to hide 2 s there, drag a block or its edges, right-click → Show Camera Here; panel button Hide Camera at Playhead. Preview and export fade over 0.2 s at each edge (`visibility(atSource:)`, `VideoEditorCameraRenderer` opacity). Agent: `set_camera(hide_start, hide_end, hide_during_zooms, show_hidden, clear_hidden, reset)`; hidden stretches show in `get_timeline` as `h1…`.
- Recording toolbar camera popover notes, while Studio Recording applies, that the camera stays editable (`RecordingToolbarState.isStudioRecordingActive`).

## Captions

- Work for any video with audio (not only Studio recordings); not for GIF. Left rail panel `captions.bubble` (`VideoEditorCaptionsPanel` + `VideoEditorCaptionSegmentList`) and a Captions timeline track (`VideoEditorCaptionTimelineTrack`) that appears once captions exist.
- Model: `VideoEditorCaptions` = `[CaptionSegment]` in SOURCE time of the primary recording + `VideoEditorCaptionSettings` (show on video, language, font (`customFontId`, see [Fonts](#fonts-captions-and-text-overlays)), weight 400–900, bold, italic, text size as a fraction of the video height, text color, background pill opacity — below 20 % the text gets an outline instead —, top/bottom + margin, 42 chars × 2 lines, hide faster than 2×). Cuts, reorder and speed never need a regenerate. Every edit is one undo step (`EditorAction.updateCaptions`; slider drags and timeline drags commit once; Generate/Regenerate is one checkpoint).
- Generate: `VideoEditorState.generateCaptions()` → `VideoEditorTranscriptService` (SpeechAnalyzer on macOS 26 → chunked SFSpeech on-device; microphone track preferred) → `VideoEditorCaptionSegmenter`. Runs in the progress overlay as `.generateCaptions` / `.downloadSpeechModel` with a Cancel button. Language: panel choice → app language (with the Mac's region when they match) → Mac locale. Errors and "x parts could not be recognized" show in the panel (`captionNotice`). Remote (opt-in) transcription is not offered in the UI yet.
- Layout: `VideoEditorCaptionLayout` (CoreText, sizes relative to the video rect) + `VideoEditorCaptionRenderer` (bitmap) are shared by preview and export, so line breaks and the box match. `VideoEditorCaptionImageCache` renders each caption once.
- Preview: `VideoEditorCaptionOverlayView` in the canvas-space host above the camera, playhead → source time via `cursorSourceTime(atSequence:)`, rate via `previewSourceRate`.
- Export: `VideoEditorCaptionLayer` (canvas space, last in the recipe) is added by `makeStudioRecipe` whenever captions are shown; output → source through `VideoEditorSourceTimeMapping`.
- SRT / WebVTT: panel buttons; `VideoEditorCaptionResolver.outputCues` maps source → output time over the playable placements and `TimelineSequenceMap` (cut footage dropped, a caption split by a cut becomes two cues, back-to-back pieces merge, speed shrinks cues), written by `VideoEditorSubtitleWriter`. Independent of "Show on Video".
- Language picked in the panel is remembered for the next video (`videoEditor.captions.language`, TOML `recording.video_editor_caption_language`; empty = automatic).
- Saved with the session (see below) and editable by the agent (`generate_captions`, `edit_caption`, `get_captions`, `add_caption`, `remove_captions`, `replace_in_captions`, `translate_captions`).

## Fonts (captions and text overlays)

Captions and Text Studio overlays share one font field, `VideoEditorFontPickerField` (button, library popover, missing-font notice, local import, license sheet, download confirmation). Both store a font id in `VideoEditorCaptionSettings.customFontId`; preview and export resolve it through `VideoEditorFontResolver`.

- **Sources, in library order:** the macOS system font (`system`, default), installed macOS families (`installed:<Family>`), the opt-in OFL catalog (`montserrat`, `inter`, …), and user-imported `.ttf` / `.otf` / `.ttc` files (`custom-<slug>`).
- **Snapzy bundles no font files.** The catalog (`VideoEditorOFLFontCatalog.swift`) lists 8 SIL Open Font License 1.1 families with a SHA-256 for every file and its `OFL.txt`, all from one pinned `google/fonts` commit. `VideoEditorFontSecurityTests.testAppBundleShipsNoFontFilesAndNoAppFontsPath` fails if a font file or `ATSApplicationFontsPath` ends up in the app.
- **Download only after the user confirms.** `Download (OFL)` (library row, missing-font notice, or integrity warning) opens a confirmation naming the license, the source and commit, and that the font is stored only on this Mac and not redistributed by Snapzy. Opening the editor, loading a project, or running an AI prompt makes no network request; agent tools resolve fonts locally only (`VideoEditorAgentStudioTools.resolveFontId`) and never download.
- **Download pipeline** (`VideoEditorOFLFontInstaller`, off the main actor):
  1. Refuse anything outside HTTPS on `raw.githubusercontent.com` (default port) under the pinned `google/fonts` commit prefix, and refuse all HTTP redirects (`VideoEditorBoundedFontDataDelegate`). Ephemeral session: no cookies, cache, or credential storage.
  2. Cap each file at 5 MB, on `Content-Length` and mid-stream.
  3. Match the pinned SHA-256.
  4. Check the bytes with `VideoEditorFontFileValidator`: TrueType / OpenType / collection magic, extension consistent with it, CoreText dry-run parse with 1–64 faces. `OFL.txt` must be the SIL OFL 1.1.
  5. Stage, swap into `VideoEditorFonts/<family-id>/` with backup and rollback, then register with CoreText. After a successful download the font is applied only if the caption or overlay still uses the font it had when the user confirmed.
- **Local import** reads each file once (32 MB cap), runs the same font validation in memory, and writes those exact bytes, so nothing unparsable reaches the storage folder.
- **Launch:** only fonts Snapzy installed are loaded. `ensureBootstrapped` registers manifest-listed imports (`imported_fonts.json`, restricted to valid `custom-<slug>` ids whose stored files pass font validation) and catalog families whose stored files still match their pinned SHA-256 (`registerVerifiedCatalogFonts`). A family that fails is unregistered, not loaded, and its folder is removed, like a package manager discarding a corrupt cache entry; the font library shows "failed an integrity check and was removed" with **Download Again** (through the confirmation) and Dismiss. Any other folder in the storage root is ignored.
- **Missing font** (a project or session names a font this Mac does not have): the field shows a notice with **Use System Font** and, for catalog fonts, **Download (OFL)**. Projects store only the font id, never font files.
- **Checking the catalog:** `scripts/verify-ofl-font-catalog.sh` verifies that the pinned commit is on `google/fonts:main`, then fetches every catalog file into a temp directory and checks its SHA-256, the 5 MB cap, `METADATA.pb` `license: "OFL"`, and the `OFL.txt` text. Run it after changing the commit or adding a family.
- **Style sync:** change weight, bold, and italic through `setFontWeight` / `setBold` / `setItalic` (or `setWeightTier` / `toggleBold` / `toggleItalic`). They keep the legacy `fontFamily` enum in step, so turning italic off also clears an intrinsically italic preset family; `resolvedItalic` reads both.

## Background and Padding

- `BackgroundStyle` (shared `Snapzy/Features/Annotate/Models/AnnotateBackgroundStyle.swift`): `none`, `gradient`, `wallpaper(URL)`, `blurred(URL)`, `solidColor`. Combined with padding, shadow, corner radius, alignment, and aspect controls in the left sidebar's Background panel (`VideoEditorVideoBackgroundSidebarView`); background changes are undoable.

## Audio in the Editor

- Multitrack recordings load the sidecar asset (see State above). Track roles come from stored metadata keyed by `AVAssetTrack.trackID`, falling back to `ScreenRecordingManager` writer order for older metadata.
- `VideoEditorAudioTrackRole` (`Models/VideoEditorExportSettings.swift`): `mixed`, `systemAudio`, `microphone`, `additional(Int)`. Per-role volume sliders in the export settings panel; `VideoEditorAudioMixFactory.makeAudioMix` builds the role-aware `AVAudioMix` shared by preview and export, so volume changes are audible before saving.
- Recordings made before the sidecar existed contain one mixed track and expose a single volume control; separated sources cannot be recovered from them.
- Trimming the video is not an audio edit: an uncut recording stays on its embedded audio (`usesIndependentAudioPlayback` is false), so a trim-only export still takes `exportStandard`.
- The recording's audio follows its clips: reorder, move, insert and duplicate move the matching linked pieces of the audio lanes (`Sys` / `Mic` or single primary track) in the same undo step (`VideoEditorAudioTimelineRemapper`). Recording audio the user detached (`isAudioDetached`) or moved out of sync by hand stays put on its existing lane, and any moved linked clips settle onto free lanes around it. Imported audio is placed by hand and stays where it is on those edits; deleting a clip or cutting a range still ripples every lane.
- Muting or deleting the recording's audio clip affects only that clip. Export settings → Mute (`audioMode == .mute`) silences everything, in preview and export.
- A recording with separate sources opens as one lane per source (`Sys`, `Mic`): `AudioTimelineClip.sourceTrack` is the index into `audioTrackRoles`, `nil` means all tracks together (single-track recordings). The lane badge mutes the source and sets its volume; that volume is the one in the export settings (`setRecordingVolume`). Fades on these clips belong to the clip, not to the export settings. Sessions saved with one combined clip are split on open (`separateCombinedRecordingAudio`). Imported audio avoids these lanes unless dropped there, and is numbered `A1`, `A2`, … from its own first lane.
- Once the timeline is cut or an audio clip is edited, preview plays the lanes through `VideoEditorAddedAudioPlayer` instead of `AVPlayer`. `AVAudioPlayer` reads only a movie's first audio track, so `VideoEditorRecordingAudioTracks` copies each track into a temporary file (deleted when the window closes), and each plays at its export volume. Those players also skip the silence before a track that starts late, so it is kept as `Track.startOffset`.
- Exports are re-normalized to one stereo AAC track after multitrack export (`RecordingAudioCompatibilityExporter`), so saved files stay broadly compatible.

## Export

`Services/VideoEditorExporter.swift` routes `exportTrimmed(state:to:progress:)`:

| Condition | Path |
| --- | --- |
| Zooms, background, speed segments, a multi-clip sequence, or an active Studio layer present | `exportWithZooms` — `AVMutableComposition` + custom `ZoomCompositor` (`AVVideoCompositing`, CI/Metal per-frame render) |
| `exportSettings.audioMode == .mute` (no effects) | `exportVideoOnly` |
| Otherwise | `exportStandard` |

- Composition build is one pass over `state.clips`: each clip contributes its active source window from its own asset at the running playable-sequence cursor. Trimmed-out slot edges are not exported; speed spans then scale the compact composition in place. A clip with no video track still inserts an empty range so later clips keep their playable slots.
- Audio walks the same sequence per source audio track (mic / system / …). Inserted-clip audio rides lane 0; the other lanes get `insertEmptyTimeRange` for that span so every lane stays aligned.
- Zoom segments are remapped structural timeline → playable sequence → output. Auto-focus paths separately remap source samples into the hosting primary placements; inserted clip spans hold the last camera center instead of interpolating unrelated source samples, then `scaledPath` applies speed. A zoom whose range has no active material is dropped entirely.
- Custom dimensions: `ExportDimensionPreset` + `VideoEditorExportLayout` (`Models/VideoEditorExportSettings.swift`), even-aligned pixel sizes; quality presets live in the same export settings model.
- Save flow (`VideoEditorWindowController.showSaveConfirmation`): the editor commits to the current source; it does not promote a temporary Quick Access capture.
  - Temp capture (`after capture → save = false`): export to staging, replace the existing temp URL using the same backup/swap path, refresh the linked Quick Access thumbnail, and close. The card remains available; its Save action later moves the edited file to the export destination and updates history/metadata.
  - Saved capture (`after capture → save = true`): prompt Replace Original vs Save As Copy. Replace Original commits to the existing destination using the same backup/swap path; Save As Copy opens `NSSavePanel`. Permission-denied falls back to a Save As Copy prompt.
  - In-place edits re-copy the edited recording when copy-after-capture is enabled and mark an existing linked cloud upload stale. A failed commit leaves the editor and current file in place.
  - Save as copy: `_trimmed` suffix suggestion (`generateCopyFilename`, counter on collision) + `NSSavePanel`.
- After a successful saved-file export, `offerPostExportUpload` offers a cloud upload — gated by `CloudManager.shared.isConfigured` **and** `QuickAccessActionConfigurationStore.shared.isEnabled(.uploadToCloud)`. Temporary in-place commits do not offer promotion/upload; the Quick Access card remains the owner of the later save/upload actions. Accepting an offered upload uses `CloudManager.upload`, copies the public URL to the pasteboard, and syncs the cloud URL back to the linked Quick Access item.

## GIF Editing

- GIF mode is dimension-change only — no trim, zoom, or speed; saving with unchanged dimensions shows a "no changes" alert.
- `Services/GIFResizer.swift`: ImageIO per-frame resize that preserves loop count and frame delays; `resize` is `async` and runs the frame loop in a detached task (one `autoreleasepool` per frame) so the main actor stays responsive, with progress reported off main; `GIFMetadata` reads source properties; `VideoEditorAnimatedGIFView` renders the animated preview.
- Temporary GIFs resize into staging and replace their current Quick Access file in place; saved GIFs keep the Replace Original / Save As Copy choice. Both use the `_resized.gif` copy naming convention.

## Undo / Redo

- In-memory `undoStack`/`redoStack` of `EditorAction` (max 50) inside `VideoEditorState`; covers zoom add/remove/update, speed add/remove/update/toggle, mute, background changes, and the clip sequence (add/remove/update/move/split — which subsumes trim). Shortcuts: ⌘Z / ⇧⌘Z (toolbar buttons in `VideoEditorToolbarView`).
- Any recorded action sets `hasUnsavedChanges` → `isDocumentEdited` + close alert.
- Undo groups: `beginUndoGroup()` / `endUndoGroup()` (nestable) collect actions into one `EditorAction.group`; an empty group pushes nothing, a single action is pushed as is. ⌘Z/redo are ignored while a group is open, and the preview composition rebuilds once when it closes. The AI prompt and its quick actions use one group per run.
- Continuous zoom/speed drags and settings gestures record one update when the interaction ends. A clamped/no-op update does not publish or add history; undo/redo finalizes any active transaction first.

## Timeline interaction performance

- Timeline, tracks and clip strip subscribe to their own model dependencies. Playback updates the playhead independently. Offscreen segments, clips, thumbnails and ruler ticks are culled with viewport overscan; selected items, open settings and active drags stay mounted.
- Pointer hit testing retains true-time bounds before grab-area bounds, selected-item priority, nearest-center selection and later-index ties. Shared state range resolvers keep the displayed drag range consistent with committed clamping; release commits the final pointer location.
- Speed drags keep the existing preview composition until release, then rebuild it once. Zoom center changes remain live. Repeated estimates are coalesced; source file-size lookup runs off the main actor and is cached.
- Source autofocus reconstruction and clip-layout remapping run on a serial worker with cancellation and revision checks. Range-only zoom edits reuse source paths. Per-frame camera lookup reads the prepared timeline paths; it does not remap all recording samples. Preview holds the last ready camera path while newer work completes.
- Export captures an immutable recipe and asset references before awaiting exact autofocus paths. Subsequent editor changes cannot mix into that export.
- The editor disables authoring controls and shortcuts while exporting and persisting the session; the exported file and saved session use the same recipe.
- Debug builds expose `VideoEditor` signposts when the `perf.signposts` user-default is enabled before launch. Use Instruments to measure pointer handling, model updates, path work and release settling. Close cancels pending performance work.
### Rendering rules

These keep playback, scrubbing, sidebar edits and opening ⌘K smooth. Break one and the editor re-renders at playback rate again.

- **No unguarded `@Published` writes on hot paths.** `@Published` notifies on every assignment, equal or not, and some views still observe the whole `VideoEditorState`. Anything called per tick, scrub, seek or drag event writes only real changes (`updateClipActionAvailability`, caption progress, viewport `setScrollOffset` / `setGeometry`). `testPlaybackTicksAndScrubbing_doNotPublishEditorStateWhenNothingChanged` guards this. In Debug, `VideoEditorRenderRateGuard` logs a warning when `VideoEditorMainView` or `VideoControlsView` re-renders more than 5×/s while playing.
- **Views read values, not the state.** A view that observes `VideoEditorState` is invalidated by every edit, even when its output is the same. Hold `state` as a plain `let` and read an `Equatable` value through `VideoEditorObserving` / `VideoEditorObservedValue` (`Components/VideoEditorRegionIsolation.swift`), which publish only when that value changes. Tracks do the same with `VideoEditorTimelineObservation`.
- **The timeline and the sidebar have their own hosting view.** SwiftUI walks every layer of a hosting view when any of them changes, so `VideoEditorHostedRegion` keeps a sidebar slider from paying for the timeline. SwiftUI's environment stops there: only the enabled state is handed over, and named coordinate spaces don't cross.
- **Scrolling renders no track.** `TimelineScrollHost` moves the tracks, `TimelineStickyBadge` keeps the lane badges in view, and tracks observe `viewport.contentLayout` (content width and render range), never `scrollOffset`. The playhead is a Core Animation layer moved from `playbackState`.
- **Many small items are drawn, not built.** The caption track and the clip thumbnails are one `Canvas` each, with shared gestures and one popover. Context menu items are wrapped in `TimelineSegmentMenu`, so they are made when needed instead of for every clip on each render.
- **Only leaf views follow the playhead.** Views observing the editor state hold `playbackState` as a plain `let` and use `.onReceive`. The controls bar's time label (whole seconds), play glyph and auto-zoom badge are leaves.
- **The timeline draws a snapped range.** `viewport.renderRange` is the visible window ±1 viewport, snapped to whole viewport widths, so scrolling and auto-follow don't invalidate the equatable tracks. The caption track culls to it too. Zoom and speed tracks ignore trims, which never move clip slots.
- **Drags preview cheaply and commit once.** Clip trims hold the speed preview rebuild until release (like speed drags), and the auto-focus remap waits 100 ms while trimming. Clip drag sessions cache snap candidates once on drag start, skip snap scans when pushing directly across an abutting seam, and write updates only when live drag geometry changes.
- **No layout animation of the player column.** The left sidebar and the ⌘K panel change width in one non-animated step. The sidebar's content fades in; the AI panel slides by offset one main-queue turn after the editor narrows, and its prompt field takes focus one turn later. The controls bar must stay horizontally compressible, because the hosting view turns its minimum into the window's content minimum. A rigid row made ⌘K widen the window. The AI slot is compressible with layout priority, and the status badges drop out (measured, not `ViewThatFits`) when they don't fit. `testAIPanelOpen_withLeftSidebar_keepsWindowWidth` guards this.
- **No per-frame offscreen work on live content.** The preview shadow, the AI panel shadow, and the dragged clip shadow are cast by static shapes, not by the video, thumbnails, or glass content. The blurred wallpaper is rendered once into a bitmap (preview off main, export once per size). The AI status shimmer runs at 30 fps and pauses while the panel is parked.
- **Export reuses its bitmaps.** Core Image keeps every `CGImage` it is given. The corner mask is cached per size in the compositor; one per frame cost 4 GB in an 8 s 4K export.
- **Loading stops on close.** `cancelPendingPerformanceWork()` cancels frame extraction, clip thumbnails, waveforms and the audio split. Decoding loops on a dispatch queue check a `VideoEditorLoadingToken`, because `Task.isCancelled` says nothing there.
- **Lookups that run per tick are indexed.** The caption resolver is cached and binary-searches visible segments. The cursor resolver's `updating(settings:)` reuses the smoothed path and activity times.

- Run `scripts/run-video-editor-benchmark.sh OUTPUT [TEST…]` to measure the real editor window on a 20 min 4K60 project: playback, timeline gestures, sidebar sliders, memory, export, and reference pictures. It waits for a quiet machine; compare runs taken one after the other, with the display on (`refresh=0` means nothing was drawn, which flatters every number).
- Run `scripts/run-video-editor-performance-probe.sh` for the reproducible CPU matrix, or `--quick` for a shorter equality check. The runner can attach Instruments to a running process with `--attach PID --duration 30 --template 'Time Profiler'`. CPU results isolate camera algorithms; they do not measure native pointer-to-frame latency.

## AI Prompt

Two layouts, picked in Settings → AI → Video Editor: **Sidebar** (default), a full-height right panel (the editor and toolbar narrow beside it; its close button replaces the AI toggle) toggled by the toolbar's AI button or ⌘K (conversation transcript, clickable edit steps, quick actions, provider chip, Undo per reply); or **Floating dock** over the bottom of the player (orb → prompt, quick-action chips, result pill with Undo). The agent edits clips, zooms, speeds, frame and audio through the state's mutators, one undo step per prompt, and can read activity (silence/idle/motion, Studio clicks), frames, on-screen text and an on-device transcript. On Studio recordings it also restyles the cursor and camera, zooms on clicks and edits or translates captions. Authoring is locked while it runs; playback stays live. Not for GIFs. Full reference: [AI.md](AI.md#video-editor).

## Editor Shortcuts (video only)

| Action | Key |
| --- | --- |
| Add zoom at playhead | `Z` |
| Split at playhead | `S` |
| Delete selected zoom/speed, else selected clip | `⌫` |
| Set trim start at playhead | `I` |
| Set trim end at playhead | `O` |
| Timeline zoom in/out/fit | `⌘=` / `⌘-` / `⌘0` |
| Cloud upload | `⌘U` |
| AI prompt (open / refocus / close) | `⌘K` — configurable (Settings → Shortcuts → Video Editor Actions, `shortcuts.video_editor.ai_prompt`) |

- The single-key shortcuts (Z, S, ⌫, I, O) are off while the AI prompt is open, so typing never edits the timeline. Close the prompt (Esc / ⌘K) to use them again.
- The AI prompt shortcut cannot take a built-in editor combo (⌘Z, ⇧⌘Z, ⌘S, ⌘U, ⌘B, ⌘=, ⌘-, ⌘0, ⌘C/V/X/A, ⌘W/Q/M/H, ⌘,) or an enabled global hotkey; see [SHORTCUTS.md](SHORTCUTS.md#video-editor-shortcuts).

## Bottom Bar (HEAD)

`Components/VideoEditorBottomBar.swift`: **Cancel** | optional cloud-upload button (only when `CloudManager.shared.isConfigured && QuickAccessActionConfigurationStore.shared.isEnabled(.uploadToCloud)`; label flips to re-upload when a cloud key exists; disabled while the card was already uploaded) | **Convert/Save** (⌘S; title is "Save" for temp captures, "Convert" otherwise) with a monochrome glass progress card (`VideoEditorExportProgressOverlay`: circular progress ring + percent on a Liquid Glass panel; native glass on macOS 26+, layered material fallback on macOS 13–15). ⌘U uploads directly (`VideoEditorMainView`).

## Key Files

| File | Responsibility |
| --- | --- |
| `Snapzy/Features/VideoEditor/VideoEditorManager.swift` | Window lifecycle, activation policy, Quick Access countdown pause |
| `Snapzy/Features/VideoEditor/Managers/VideoEditorWindowController.swift` | Save/replace/copy/GIF flows, unsaved-changes alert, post-export upload offer |
| `Snapzy/Features/VideoEditor/VideoEditorState.swift` | Central editor model, playback, trim/cut/zoom/speed/clip mutations, undo/redo |
| `Snapzy/Features/VideoEditor/Models/VideoEditorSessionData.swift` | Versioned edit recipe and recording metadata bridge for reopenable sessions |
| `Snapzy/Features/VideoEditor/Models/VideoEditorTimelineClip.swift` | `TimelineClip` model + `TimelineSequence` layout/projection math |
| `Snapzy/Features/VideoEditor/Services/VideoEditorTimelineTimeMap.swift` | `TimelineSequenceMap` — sequence ↔ output (speed) mapping |
| `Snapzy/Features/VideoEditor/Models/VideoEditorZoomSegment.swift` | Zoom segment model and clamps |
| `Snapzy/Features/VideoEditor/Models/VideoEditorTimelineViewport.swift` | Timeline zoom/scroll window state and mapping math |
| `Snapzy/Features/VideoEditor/Components/VideoEditorRegionIsolation.swift`, `VideoEditorTimelineScrollHost.swift` | Scoped state observation, isolated hosting views, AppKit timeline scrolling |
| `Snapzy/Features/VideoEditor/Models/VideoEditorSpeedSegment.swift` | Speed segment model and rate presets |
| `Snapzy/Features/VideoEditor/Models/VideoEditorAutoFocusSettings.swift` | Follow Mouse tunables (followSpeed, focusMargin) |
| `Snapzy/Features/VideoEditor/Models/VideoEditorExportSettings.swift` | Dimension presets, audio roles/mix factory, quality presets |
| `Snapzy/Features/VideoEditor/Services/VideoEditorAutoFocusEngine.swift` | Smart Camera path reconstruction from `RecordingMetadata` |
| `Snapzy/Features/VideoEditor/Services/VideoEditorZoomCalculator.swift` | Per-frame zoom progress/crop math, easing, transition clamps |
| `Snapzy/Features/VideoEditor/Services/VideoEditorExporter.swift` | Export routing, composition build, replace/copy, audio normalization |
| `Snapzy/Features/VideoEditor/Services/VideoEditorSessionStore.swift` | Private source snapshots, sidecar validation, package moves, and cleanup |
| `Snapzy/Features/VideoEditor/Services/VideoEditorZoomCompositor.swift` | Custom `AVVideoCompositing` per-frame zoom/background renderer; Studio hooks `compositeSourceSpaceLayers` (before zoom) / `compositeCanvasSpaceLayers` (after background); explicit screen track + auxiliary (camera) track IDs |
| `Snapzy/Features/VideoEditor/Models/VideoEditorStudioRecipe.swift` | Sendable Studio layer recipe (cursor/camera/captions) carried by the compositor instruction; empty ⇒ no behaviour change |
| `Snapzy/Features/VideoEditor/Components/VideoEditorStudioOverlayHost.swift` | Preview hosts: `.source` inside the zoom transform, `.canvas` over the padded composite |
| `Snapzy/Features/VideoEditor/Services/VideoEditorCursorResolver.swift`, `VideoEditorCursorLayer.swift` | Studio cursor: pure resolver and Core Image export layer (+ output → source time mapping) |
| `Snapzy/Features/VideoEditor/Components/VideoEditorCursorOverlayView.swift`, `VideoEditorCursorSettingsPanel.swift` | Cursor preview overlay and left-sidebar panel |
| `Snapzy/Features/VideoEditor/Services/GIFResizer.swift` | ImageIO GIF resize preserving loop/delays |
| `Snapzy/Features/VideoEditor/Components/VideoEditorClipStripView.swift` | The clip sequence strip: select, reorder, trim, split, delete |
| `Snapzy/Features/VideoEditor/Components/VideoEditorLeftRail.swift` | Collapsed left rail: Background and Zoom configuration entries |
| `Snapzy/Features/VideoEditor/Components/VideoEditorLeftSidebar.swift` | Left sidebar panels (background canvas settings, zoom item configuration) |
| `Snapzy/Features/VideoEditor/Services/VideoEditorClipThumbnailCache.swift` | Frame strips for inserted clips, cached per URL |
| `Snapzy/Features/VideoEditor/Components/VideoEditorBottomBar.swift` | Cancel / cloud-upload / Convert-Save bar |
| `Snapzy/Features/VideoEditor/Services/VideoEditorFontManager.swift` | `VideoEditorFontResolver` (CoreText registry, launch registration, face resolution) and `VideoEditorFontManager` (installed / downloaded / imported fonts, download and import entry points, integrity warnings) |
| `Snapzy/Features/VideoEditor/Services/VideoEditorOFLFontCatalog.swift` | Pinned `google/fonts` commit, host, 5 MB cap, curated OFL families with SHA-256 per file |
| `Snapzy/Features/VideoEditor/Services/VideoEditorOFLFontInstaller.swift`, `VideoEditorBoundedFontDataDelegate.swift` | Catalog download, verification, staging, launch re-verification; bounded fetch with redirect refusal |
| `Snapzy/Features/VideoEditor/Services/VideoEditorFontFileValidator.swift` | Font magic / extension / CoreText parse checks and SIL OFL 1.1 license check |
| `Snapzy/Features/VideoEditor/Components/VideoEditorFontPickerField.swift`, `VideoEditorFontLibraryPopover.swift`, `VideoEditorFontLibraryRows.swift`, `VideoEditorFontLicenseSheet.swift` | Shared font field used by Captions and Text Studio |
| `Snapzy/Features/VideoEditor/Agent/` | AI prompt: toolbox, tool catalog, controller, analyzer, vision/OCR, transcriber, Apple Intelligence tools (see [AI.md](AI.md#source-map)) |
| `Snapzy/Features/VideoEditor/Components/VideoEditorAIPanelView.swift` | AI assistant right sidebar: transcript, edit steps, quick actions, composer |
| `Snapzy/Features/VideoEditor/Components/VideoEditorAIDockView.swift` | AI floating dock layout: orb, prompt row, quick-action chips, result pill |
| `Snapzy/Features/VideoEditor/Services/VideoEditorShortcutManager.swift` | Configurable editor action shortcuts (AI prompt) and reserved editor combos |
| `Snapzy/Services/Capture/RecordingMetadata.swift` | Metadata consumed by Follow Mouse and multitrack audio |

## Related docs

- [`RECORDING.md`](RECORDING.md) — recording pipeline, GIF conversion, Smart Camera metadata format and store
- [`CAPTURE.md`](CAPTURE.md) — post-capture routing, Quick Access actions, history restore
- [`STRUCTURE.md`](STRUCTURE.md) — runtime map and persistence layout
- [`AI.md`](AI.md) — AI prompt providers, tools, privacy
