# Screen Recording, GIF Output, and Smart Camera Capture

This doc covers the runtime path for screen recording: trigger, pre-record toolbar, the `ScreenRecordingManager` media pipeline, pause/resume, audio, in-recording overlays, GIF conversion, and the Smart Camera metadata recorded for the video editor. Editing recorded videos lives in [`VIDEO_EDITOR.md`](VIDEO_EDITOR.md); screenshots and other capture modes live in [`CAPTURE.md`](CAPTURE.md).

## Recording Flow

```mermaid
flowchart TD
    A["Trigger: menu bar Record Screen / Application, shortcut ⇧⌘5 toggle, snapzy://record/screen|record/application"] --> B["ScreenCaptureViewModel.startRecordingFlow(initialInteractionMode:)"]
    B --> C{"Remember last area (recordingRememberLastArea, default on) + saved rect still on-screen?"}
    C -->|Yes| D["RecordingCoordinator.shared.showToolbar(for: savedRect)"]
    C -->|No| E["AreaSelectionController.startSelection(mode: .recording)"]
    E --> D

    D --> F["RecordingToolbarWindow (pre-record) + RecordingRegionOverlayWindow per screen"]
    F --> G["User adjusts region / mode / audio / camera / format, presses Record"]
    G --> H["TempCaptureManager.makeRecordingSavePlan(exportDirectory:)"]
    H --> I["ScreenRecordingManager.prepareRecording(...)"]
    I --> J["ScreenRecordingManager.startRecording()"]

    J --> K["SCStream + AVAssetWriter in per-session Captures/RecordingProcessing/<UUID>/"]
    J --> L["RecordingMouseTracker starts on first video frame"]
    J --> M["Optional click-highlight + keystroke + annotation overlays"]
    J --> N["Optional MicrophoneAudioCapturer"]

    K --> O["stopRecording()"]
    L --> O
    O --> P["RecordingAudioCompatibilityExporter.normalizeIfNeeded (multitrack → 1 mixed AAC track + editor sidecar)"]
    P --> Q["Move final video to export dir (Save on) or temp capture root (Save off); delete processing dir"]
    Q --> R["Persist RecordingMetadata (mouse samples / audio source roles)"]
    Q --> S{"Output mode"}
    S -->|Video| T["PostCaptureActionHandler.handleVideoCapture()"]
    S -->|GIF| U["Quick Access placeholder card → GIFConverter.convert → updateItemURL swap"]
```

- Entry points: menu bar items (`AppStatusBarController` → `viewModel.startRecordingFlow()` / `startApplicationRecordingFlow()`), global shortcut `GlobalShortcutKind.recording` (default `⇧⌘5`, start/stop toggle via `toggleRecordingFromShortcut`), and deep links `snapzy://record/screen` / `snapzy://record/application`. Application mode enters the same flow with `.applicationWindow` as the initial interaction mode.
- Headless (CLI): `snapzy record screen|window|area` skips this flow entirely. `HeadlessRecordingService` (`Snapzy/Services/Capture/HeadlessCapture/`) calls `prepareRecording`/`startRecording` directly into the CLI staging folder with no toolbar, overlays, camera, GIF, Studio or post-capture actions. `RecordingCoordinator.stopFromStatusItem()` (menu bar Stop, recording shortcut, unexpected stream stop) routes to `HeadlessRecordingService.stopFromUser()` while it is active. See [`CLI.md`](CLI.md#recording).
- `ScreenCaptureViewModel.startRecordingFlow` (`Snapzy/Features/Capture/CaptureViewModel.swift`) hides own normal-level windows when own-app exclusion is on, then either restores the last area or runs an `AreaSelectionController` session in `.recording` mode.
- `RecordingCoordinator` (`Snapzy/Features/Recording/RecordingCoordinator.swift`) owns toolbar/overlay UX and stop/GIF handoff. `ScreenRecordingManager` (`Snapzy/Services/Capture/ScreenRecordingManager.swift`) owns media capture, timing, and metadata persistence.
- Remember-last-area: `RecordingCoordinator.saveLastAreaRect` persists the rect to `PreferencesKeys.recordingLastAreaRect` on selection/drag end; `loadLastAreaRect()` returns it only when it still intersects a connected `NSScreen`. Fullscreen selections are never saved (`RecordingDisplaySelectionLogic.shouldSaveLastArea`), so picking a whole display keeps the last real area. While a saved area exists, Record Screen skips the selection overlay; turn off "Remember last area" to get the overlay (and the display-picking gestures below) every time.

## Picking a Target in the Recording Overlay

The `.recording` selection overlay offers three ways to pick what to record:

- **Area.** Drag a rectangle with the crosshair. A press only becomes a drag once the pointer moves past 4 pt (`windowDetectionDragThreshold`).
- **Whole display, plain click.** A left click that never crosses the drag threshold selects the display under the release point. The result is `AreaSelectionTarget.display(displayID, frame:)`, which both recording consumers open as a `.fullscreen` toolbar. With "auto-detect window under cursor" on, a click on a highlighted element or window selects that instead; a click where nothing is highlighted still selects the display (`RecordingDisplaySelectionLogic.clickResolution`).
- **Whole display, Enter mode.** Return or keypad Enter switches the overlay to `.fullDisplay`: the display under the pointer is highlighted (driven by the controller's pointer-tracking tick, so exactly one display is lit), and a click selects it. Auto-detection is ignored in this mode. Enter again returns to area selection; the window key (`A` by default) switches to window selection.
- **Window.** The window key toggles `.applicationWindow`, unchanged.

Every recording press is parked as pending until it resolves as a click or a drag, including a press on a display that had no backdrop yet (`activatePendingSelectionIfNeeded`). Escape and right-click cancel from every mode.

The toolbar's Fullscreen toggle keeps the display already selected: `restartSelection(for: .fullscreen)` picks the display with the largest overlap with the current selection and falls back to the active screen only when nothing is selected.

## Capture Modes

`RecordingCaptureMode` (`Snapzy/Features/Recording/Components/RecordingToolbarCaptureAreaToggle.swift`): `.area`, `.fullscreen`, `.application`.

- Mode changes re-run selection through `RecordingCoordinator.restartSelection(for:)` while preserving the current toolbar configuration (format, quality, audio flags, output mode, cursor/overlay toggles).

### Toolbar display style

- `PreferencesKeys.recordingToolbarDisplayStyle` (TOML `[recording] toolbar_display_style`, Settings → Capture → Recording → Recording Controls) picks how the pre-record toolbar draws its controls. It reuses the All-in-One styles (`RecordingToolbarDisplayStyle` = `AllInOneDisplayStyle`): `iconAndLabel` (Stacked Tiles, default), `iconOnly` (the classic 32pt icons with text Options/record-type pills), `compactPill`, `iconAndKeycap`.
- Non-classic styles render `AllInOneUnifiedTileContent` (shared with the All-in-One HUD) through `ToolbarIconButtonLabel`; Record and the output type share one split button (`ToolbarRecordSplitButton`) in every style: the main segment records and shows the current type (Video/GIF) as its label, the chevron segment opens the type popover, and right-clicking either segment offers the same choice.
- Icon & Keycap shows real bindings only: `esc` on Close and the application-recording shortcut on Window; controls with a dropdown and Record show a text label, the rest show `·`.
- The style is read once in `RecordingToolbarWindow.showPreRecordToolbar()` (the window sizes to its fitting size), so a change applies the next time the toolbar opens. The in-recording status bar is unchanged.
- `.application` carries a `WindowCaptureTarget`; the content filter becomes `SCContentFilter(display:including:)` with the target window plus excepted overlay windows. If the window vanishes from shareable content, the filter falls back to rect capture.
- The pre-record region overlay (`RecordingRegionOverlayWindow`, one per screen) supports cross-display drag/resize/reselect: `RecordingRegionOverlayView` installs local + global `NSEvent` monitors on gesture start and clamps movement to the unified desktop frame (union of all screen frames). `SCStream` still records a single `SCDisplay` — the display with the largest overlap wins (same rule as area screenshots). During a drag the coordinator takes a lightweight path (`updateOverlayHighlightsOnly`) and persists/repositions only on gesture end.

## Media Pipeline

- State machine: `RecordingState { idle, preparing, recording, paused, stopping }` (`@Published` on `ScreenRecordingManager`). `prepareRecording` requires `.idle`, `startRecording` requires `.preparing`, `stopRecording` requires `.recording` or `.paused`.
- Writer session: video goes to a per-session internal directory `Application Support/Snapzy/Captures/RecordingProcessing/<UUID>/` from `TempCaptureManager.makeRecordingSavePlan(exportDirectory:)`. On stop, the finished file is moved to the export directory (Save enabled) or the temp capture root (Save disabled), then the processing directory and AVAssetWriter sidecars are deleted. Failed final moves recover into the temp root (`makeRecoveredRecordingURL`); if that also fails the processing directory is preserved.
- Geometry: `resolveCaptureGeometry` clamps the selection to display bounds, pixel-aligns to the display's `backingScaleFactor`, flips to SCK's top-left `sourceRect`, and derives native output dimensions. `RecordingVideoCompatibilityLimiter.clampedOutputSize` then applies a box fit and frame-rate macroblock budget; it never upscales and floors a clamped result to even dimensions, keeping every non-Native preset within H.264 Level 5.2 limits. macOS 14.2+ uses `.best` capture resolution.
- `RecordingSession` (`Snapzy/Features/Recording/RecordingSession.swift`) is a thread-safe (`@unchecked Sendable`, `NSLock`) holder for the `AVAssetWriter` so `nonisolated` SCK callbacks never cross `@MainActor`. The writer session starts lazily at the first complete video frame's PTS (`startSession(atSourceTime:)`); audio/mic samples earlier than the first video frame are dropped. Backpressure drops are counted in `videoWriteStats` and logged on stop.
- Formats: `VideoFormat { mov, mp4 }` (mp4 sets `shouldOptimizeForNetworkUse`). Quality: `VideoQuality { high, medium, low }` with bits-per-pixel-per-frame 0.20/0.13/0.08, min/max bitrate clamps, and per-preset H.264 profiles. Max Resolution: `RecordingMaxResolution { auto, native, uhd4k, qhd1440, fhd1080, hd720, sd480 }`, default `auto`. Codec: HEVC only for `mov + high` on arm64, with runtime fallback to H.264 when the writer rejects the HEVC input (`RecordingVideoEncodingSettings`).
- Browser compatibility: the Max Resolution cap bounds **H.264 Level only** (Level 5.2 allows 36,864 macroblocks per frame). It does not make every recording browser-playable. `mov + high` on arm64 emits HEVC, which is not guaranteed to play across browsers, and `canPlayType` reports `video/quicktime` as unsupported even where the decoder handles the file, so players that feature-detect before embedding will reject it. Use MP4 when browser playback matters: `preferredCodec` always returns H.264 for `mp4`, and `shouldOptimizeForNetworkUse` moves the `moov` atom ahead of `mdat` for progressive playback.
- Stream config: BGRA pixel format, `width`/`height` from the clamped output size, `scalesToFit = false`, `minimumFrameInterval` from fps (default 30, `PreferencesKeys.recordingFPS`), queue depth 8 at ≥60 fps else 5, `showsCursor` from `PreferencesKeys.recordingShowCursor` (default on).

## Pause / Resume

- `pauseRecording()` / `resumeRecording()` keep the stream alive and call `session.pause(atHostTime:)` / `session.resume(atHostTime:)` with `CMClockGetHostTimeClock()` time — the clock ScreenCaptureKit and the mic `AVCaptureSession` stamp samples with.
- `RecordingPauseTimeline` (inside `RecordingSession`) classifies every sample by its own PTS: samples captured in a paused span are dropped even if they reach the writer queue after resume, and later samples are shifted back by the accumulated paused time (audio/mic re-timed through `CMSampleBufferCreateCopyWithNewTiming`), so the output has no pause gap. Video frames whose output PTS would not advance past the last written frame are dropped, since a non-increasing PTS fails the `AVAssetWriter`.
- The menu bar / status bar timer is wall clock minus `pausedDuration` (`updateElapsedTime`).
- `RecordingMouseTracker.pause()/resume()` keeps sample times consistent with the same exclusion.
- Global shortcut `GlobalShortcutKind.pauseResumeRecording` ships unbound (seeded into `clearedShortcuts`; recommended `⌘⇧Space`); bound in Preferences → Shortcuts → Recording it dispatches `ScreenRecordingManager.togglePause()` only when `RecordingState.isPauseResumeEligible` (`.recording` / `.paused`), silent no-op otherwise. The menu bar also gains Pause/Resume during recording.

## Audio

- System audio: SCK (`config.capturesAudio`, 48 kHz stereo, `excludesCurrentProcessAudio = true`), encoded AAC-LC 128 kbps with an explicit stereo channel layout (`RecordingAudioEncodingSettings`).
- Microphone: independent `MicrophoneAudioCapturer` (`Snapzy/Features/Recording/MicrophoneAudioCapturer.swift`) — an `AVCaptureSession` + `AVCaptureAudioDataOutput`, works on macOS 13+ (not gated to SCK's macOS 15 mic output). The data output pins 48 kHz float LPCM so AVFoundation resamples at the capture source; without this a Bluetooth/HFP mic at ~16 kHz produces piercing spectral imaging above 8 kHz in the 48 kHz AAC writer. Mic stays native mono; the AAC encoder upmixes.
- Mic permission: checked in `setupStream`; `.notDetermined` requests access, denial throws `RecordingError.microphonePermissionDenied`. The coordinator's alert offers Open System Settings, **Continue Without Mic** (retries with `captureMicrophone = false`), or Cancel.
- Device selection: persisted in `PreferencesKeys.recordingMicrophoneDeviceID`. The toolbar mic tile opens `RecordingToolbarDevicePopover`: an on/off switch that remembers the last device, then `System Default Microphone` and the available input devices (choosing one also turns the mic on); `MicrophoneAudioCapturer` falls back to the system default when the stored device is unavailable.
- Tracks: two discrete AAC tracks are written (system + mic). Post-stop, `RecordingAudioCompatibilityExporter.normalizeIfNeeded` mixes multitrack output down to one stereo AAC-LC track (192 kbps, per-input headroom `1/trackCount`) for player/upload compatibility, atomically replacing the file. The pre-mix multitrack file is preserved as an editor-only sidecar via `RecordingMetadataStore.storeAudioSource` under `Captures/RecordingMetadata/AudioSources/`, with track-role metadata (`RecordingAudioSourceTrackRole.systemAudio/.microphone` keyed by `AVAssetTrack.trackID`).
- Metering: `RecordingAudioLevelMeter` computes per-source RMS directly from `CMSampleBuffer` audio buffer lists (`CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer`, supporting interleaved and non-interleaved Float32 / Int16 / Int32 with any channel count, including >2-channel interfaces without an `AudioChannelLayout`) off the capture queues and publishes a smoothed 0...1 level (attack/decay envelope, noise floor, silence knee) at up to 60 Hz on main. It drives the ambient `RecordingWaveformView` behind the recording status bar — shown only when mic capture is active (`RecordingToolbarState.isMicrophoneCaptureActive`, disabled in GIF mode). `freeze()/unfreeze()` hold the level across pause.

## Overlays During Recording

Snapzy windows are normally excluded from the stream; effect overlays are re-included via `ScreenRecordingManager.addExceptedWindow(windowID:)` so they appear in the video:

- **Click highlights** (pref `PreferencesKeys.recordingHighlightClicks`, default off): `MouseClickHighlightService` installs local+global NSEvent monitors for down/up/drag and forwards points to `MouseClickHighlightWindow` (`showClickEffect` ripple rings, hold circle while pressed, drag follow).
- **Keystroke overlay** (pref `PreferencesKeys.recordingShowKeystrokes`, default off): `KeystrokeMonitorService` observes session key events before other event taps can consume them and forwards every event unchanged, showing keystrokes only when a modifier (⌘/⌥/⌃) is held or a special key is pressed; rendered by `KeystrokeOverlayWindow.showKeystroke`.
- **Camera overlay** (pref `PreferencesKeys.recordingCaptureCamera`, default off): the toolbar lists the system camera and available devices, including iPhone Continuity Camera. `RecordingCameraOverlayWindow` shows a draggable borderless preview inside the recording area following Snapzy's Liquid Glass standard (0.75pt specular hairline rim, floating window shadow, frosted placeholder on disconnect). Users can choose between Default Rectangle (16:9), Square (1:1), and Circle (1:1) shapes with Small, Medium, and Large size presets and camera mirroring, configurable from both the toolbar camera popover (`RecordingToolbarDevicePopover` + `RecordingToolbarCameraSettings`, which stays open while the live overlay updates) and a right-click context menu on the overlay itself. It snaps to the four corners or the center of any side when dragged within 32 points on both axes of an anchor, smoothly anchoring transitions. It is a borderless, non-activating `NSPanel` that owns the whole left-button gesture in `sendEvent` — clicking or dragging the preview never activates Snapzy, changes key window state, or reaches AppKit's default window-move handling, so no system alert sound fires on drop. ScreenCaptureKit includes this window in the video. If the camera disconnects, screen recording continues, the overlay shows a waiting message, and Snapzy reconnects the same device when it returns. Camera audio is not used; select a microphone separately.
- **Live annotations**: `RecordingAnnotationState` + `RecordingAnnotationOverlayWindow` over the recording rect, plus a popover-style `RecordingAnnotationToolbarWindow` anchored to the status bar pencil button. The trigger center is reported by a transparent AppKit anchor reporter attached beside the button, so native Liquid Glass containers cannot isolate the measurement; the popover waits for a valid first layout and follows later updates. Tools: selection, rectangle, oval, arrow, line, pencil, highlighter, with per-tool auto-clear modes (persist / time-based / count-based). Global shortcut path: `RecordingCoordinator.togglePenFromShortcut()`. While the configured modifier is held (Shift by default), local and global key-down monitors route tool keys through `RecordingAnnotationState`; local matches are consumed, while global matches switch tools when the recorded app owns focus (Accessibility permission required). Matching uses `charactersIgnoringModifiers` so Control/Option do not change the selected tool key.

The camera overlay starts before `startRecording()` so it can be added to the initial content filter. The other overlays start after recording begins. Region overlay borders are hidden and interaction is disabled at the same moment. Every new stream re-registers all effect overlays, including windows retained across a restart, because preparing a stream clears its window exceptions.

- **Region dimming toggle** (pref `PreferencesKeys.recordingDimNonSelectedArea`, default on): `RecordingRegionOverlayView` fills the area outside the recording rect with `black@0.4` (window registered as `.recordingControls` capture chrome: third-party recorders see it, Snapzy's own recording excludes it — see `docs/CAPTURE.md` → Capture chrome visibility). The dim is always shown during pre-record selection for visual feedback. At record-start each per-screen overlay gets `setDimEnabled(dimNonSelectedArea)` in the same loop that calls `hideBorder()`, so when the pref is off the dim disappears the instant recording begins and non-selected windows stay fully usable. Surfaced in Settings (Capture → Recording → Behavior) and the pre-record toolbar Options popover; `RecordingCoordinator` observes `UserDefaults.didChangeNotification` and re-applies to live overlays while `RecordingState.isPauseResumeEligible` (mid-recording Settings toggles apply live). Pre-record selection dim is never affected by the toggle.

## GIF Output

- `RecordingOutputMode { .video, .gif }` switch in the toolbar's Record split button (chevron or right-click), persisted `PreferencesKeys.recordingOutputMode`. System audio and microphone capture are automatically disabled in GIF mode (`RecordingToolbarState.isSystemAudioCaptureActive` / `isMicrophoneCaptureActive`) without modifying the user's saved video toggles.
- Two-step flow (`RecordingCoordinator.handleGIFConversion`): the finished video is added to Quick Access immediately with `.processing(progress:)` state; `GIFConverter.convert` (`Snapzy/Services/Media/GIFConverter.swift`, pure AVFoundation + ImageIO, no FFmpeg) extracts frames via `AVAssetImageGenerator` and adds each to a `CGImageDestination` GIF as it arrives, so only a few decoded frames are held at once. `GIFFrameSequencer` restores frame order and folds a frame that fails to decode into the previous frame's delay, keeping the GIF's duration. Defaults: 15 fps, max width 960 px (never upscales), loop forever (`loopCount = 0`). Progress: 0–98 % extraction + encoding, then finalization.
- Max Resolution remains enabled in GIF mode. `GIFConverter.Options` caps the GIF at 960 px wide and scales by width only, so the control reduces the intermediate video and extraction cost but not usually the GIF: a video wider than 960 px produces a 960 px-wide GIF for caps at or above 960, while the 480p cap limits it to 854 px wide.
- On success: `QuickAccessManager.updateItemURL` swaps the card to the GIF with a fresh thumbnail, `PostCaptureActionHandler.handleVideoCapture(url:skipQuickAccess: true)` runs remaining actions (clipboard etc.), then the source video and its recording metadata are deleted.
- On failure: card shows `.failed`, auto-clears to `.idle` after 2 s, video kept.

## Studio Recording (editable cursor)

- Opt-in toggle "Studio Recording" (`PreferencesKeys.recordingStudioMode`, default off; TOML `[recording] studio_mode`): recording toolbar Options (hidden for GIF output) and Settings → Capture → Recording (disabled when Show Cursor is off). Applies only to video output with Show Cursor on (`RecordingToolbarState.isStudioRecordingActive`); off ⇒ behaviour unchanged. While it applies, the toolbar camera popover says the camera is saved separately and stays editable.
- While recording: `SCStreamConfiguration.showsCursor = false`; `RecordingCursorAppearanceTracker` polls `NSCursor.currentSystem` at 30 Hz (images deduped by PNG + hotspot hash, written to the `CursorImages/` sidecar on stop) and records clicks from global + local `NSEvent` monitors (down only inside the capture rect, up only after a matching down). Both use the mouse tracker clock, so pauses are excluded. The live click-highlight overlay is skipped; click rings are drawn from the captured clicks instead.
- Camera (Studio): the camera overlay still shows for the person recording but is kept out of the stream (`addRuntimeExcludedWindow` instead of `addExceptedWindow`). `RecordingCameraWriter` adds an `AVCaptureVideoDataOutput` to the overlay's own capture session (no second camera open) and writes an H.264 sidecar on the screen recording's timeline (`RecordingSession.recordingTime(forHostTime:)`: time 0 = first screen frame, pauses cut). Frame gaps > 0.5 s (camera unplugged) are recorded as `gaps`; the movie ends at the recording's duration. On stop it is stored in `CameraSources/` and described by `RecordingCameraSource` (natural size, mirroring, shape, overlay frame normalized to the capture rect at stop, overlay point size, gaps).
- On stop the metadata is saved with `cursorCapture` and `isCursorBaked = false`, then `RecordingCoordinator.handleStudioFlatten` runs `RecordingStudioFlattenJob`: the Quick Access card shows `.processing(progress:)` (drag/copy wait), the cursor-less original is cloned to the `StudioSources/` sidecar (`studioSourceFileName`, unless the multi-track audio source already serves as the editor source), and `RecordingStudioFlattenExporter` renders the file through `ZoomCompositor` in one pass with the editor's `VideoEditorCursorLayer` (`.recorded` settings: captured cursor at its hotspot, ripples when Highlight Clicks is on) and, with a camera sidecar, `RecordingStudioCameraLayer` (camera read as an auxiliary composition track, aspect-filled into the overlay rect, mirrored and masked to its shape, nothing drawn in gaps), AVAssetReader → AVAssetWriter with VideoToolbox (`PrioritizeEncodingSpeedOverQuality`, `RealTime = false`, explicit average bitrate from the source data rate, no frame reordering, source codec, recording fps, audio passed through). The flattened file replaces the shared file in place; post-capture actions run after.
- Flatten failure keeps the cursor-less recording (card shows `.failed` briefly) and still runs post-capture actions; nothing is lost. Measured: 1080p60, 60 s → 0.24× duration (M1 Pro, Debug).
- The video editor opens `studioSourceFileName` (or the audio source) instead of the flattened file (`VideoEditorState.editorAssetURL`), so the cursor is not baked into what the editor edits; the editor redraws it as an editable layer (see [`VIDEO_EDITOR.md`](VIDEO_EDITOR.md) → Cursor Layer).

## Smart Camera Metadata

- `RecordingMouseTracker` (`Snapzy/Services/Capture/RecordingMouseTracker.swift`) samples the cursor on a main-runloop timer at `clamp(fps*2, 60, 120)` samples/s plus a global mouse-move monitor (deduplicated), starting on the first video frame. Samples are normalized 0...1 in **top-left** coordinates relative to the capture rect, with `isInsideCapture` flags and pause-excluded timestamps.
- `RecordingMetadata` v6 (`Snapzy/Services/Capture/RecordingMetadata.swift`): `version`, `coordinateSpace`, `captureSize`, `samplesPerSecond`, `mouseSamples`, plus optional `audioSourceURL`, `audioSourceTrackRoles`, `audioSourceTracks` (trackID → role). v6 adds Studio fields (`RecordingStudioSources.swift`, `RecordingCursorCapture.swift`): `cursorCapture` (cursor images, appearance changes, clicks), `isCursorBaked` (absent ⇒ `true`, so every ≤v5 recording reads as baked; written only when `false`), `cameraSource` and `studioSourceFileName`. All decode with `decodeIfPresent`. Older versions are canonicalized on load (v1 bottom-left coordinates are flipped).
- Storage: `Application Support/Snapzy/Captures/RecordingMetadata/` with `Entries/<uuid>.json` (rejected above 256 MB), sidecar folders per `RecordingSidecarKind` (`AudioSources/`, `CameraSources/`, `CursorImages/`, `StudioSources/`, written via `RecordingMetadataStore.storeSidecar(from:kind:)`), and `index.json` (path + security-scoped bookmark per video). Legacy layouts (root-level store, `*.snapzy-recording.json` sidecars) are migrated on load. `RecordingMetadataCleanupScheduler` prunes orphans every 30 min (24 h grace after the video file disappears); deleting an entry deletes every sidecar it references inside the store (references outside it are never touched).
- Consumed later by the video editor's Follow Mouse — see [`VIDEO_EDITOR.md`](VIDEO_EDITOR.md).

## Menu Bar and Status Bar During Recording

- `AppStatusBarController` stays menu-first: normal Snapzy icon, optional live `MM:SS` timer (`PreferencesKeys.recordingShowTimeOnMenuBar`, default on), and Stop + Pause/Resume menu items.
- The floating controls bar (`RecordingStatusBarView`) is toggled by `PreferencesKeys.recordingHoverBarVisible` (default on, shared via `RecordingToolbarPreferences`). When hidden, the menu bar item becomes the primary stop control: stop glyph, left-click stops immediately via `RecordingCoordinator.stopFromStatusItem()`, right-click still opens the menu. Mid-recording toggles apply live (`UserDefaults.didChangeNotification`). When visible, the bar is drag-repositionable and its origin persists in `PreferencesKeys.recordingHoverBarFrameOrigin` (debounced, clamped to the containing screen).
- Status bar layout: drag handle, pulsing dot + timer, pause/resume, annotate toggle, restart (`restartRecording` re-prepares with the same settings), delete (`cancelRecording` + removes output), Stop.
- The `⇧⌘5` toggle is state-aware through `stopFromStatusItem()`: `.recording`/`.paused` → stop, `.preparing` → cancel, `.idle`/`.stopping` → no-op.
- Opening Preferences during recording with own-app capture enabled dynamically excludes the Settings window from the active stream (`addRuntimeExcludedWindow` / `removeRuntimeExcludedWindow`).

## Quick Screenshot From the Toolbar

The pre-record toolbar has a camera button (`RecordingToolbarView` → `RecordingCoordinator.captureScreenshot()`): hides toolbar + overlays, captures the selected rect via `ScreenCaptureManager.captureArea` (or `captureWindow` in application mode) through the normal screenshot save/post-capture pipeline, then closes the recording session.

## Known Limitations

- **macOS Accessibility Zoom (fullscreen style) is not reflected in recordings or screenshots** (issue #423, upstream platform limitation). Fullscreen zoom is applied in the WindowServer scanout stage; ScreenCaptureKit sources pixels from the logical desktop composition, and behavior differs by macOS version — macOS 15 streams zoom-scale content anchored at the display's top-left origin (pan offset dropped), while macOS 26 returns the unzoomed logical screen (verified 26.5.2 for `SCScreenshotManager`, `SCStream` + `sourceRect`, and `CGDisplayCreateImage`). No public API exposes the zoom pan offset, so captured output cannot match the magnified on-screen view. All capture geometry assumes image origin == display logical origin (`ScreenRecordingManager.resolveCaptureGeometry`, `ScreenCaptureManager.reconciledPixelCrop`). Workaround for users: avoid fullscreen zoom while capturing, or use the picture-in-picture zoom style.

## Key Files

| File | Responsibility |
| --- | --- |
| `Snapzy/Features/Capture/CaptureViewModel.swift` | Recording entry actions, shortcut toggle, remember-last-area restore |
| `Snapzy/Features/Recording/RecordingCoordinator.swift` | Toolbar/overlay UX, stop/restart/delete, GIF handoff, screenshot-from-toolbar |
| `Snapzy/Features/Recording/RecordingSession.swift` | Thread-safe AVAssetWriter session, lazy session start, pause-offset PTS re-timing |
| `Snapzy/Features/Recording/RecordingToolbarWindow.swift` | Pre-record toolbar + recording status bar window, hover-bar visibility and drag persistence |
| `Snapzy/Features/Recording/RecordingToolbarView.swift` | Pre-record controls (close, screenshot, mode toggle, mic/system audio, options, Record split button) |
| `Snapzy/Features/Recording/Components/RecordingStatusBarView.swift` | During-recording controls: timer, pause/resume, annotate, restart, delete, stop, waveform |
| `Snapzy/Features/Recording/Managers/RecordingRegionOverlayWindow.swift` | Cross-display region overlay (drag/resize/reselect) |
| `Snapzy/Features/Recording/Managers/RecordingCameraOverlayWindow.swift` | Camera discovery, preview session, and captured camera overlay |
| `Snapzy/Features/Recording/MicrophoneAudioCapturer.swift` | Independent AVCaptureSession mic capture, 48 kHz LPCM pinning |
| `Snapzy/Services/Capture/ScreenRecordingManager.swift` | SCStream + writer pipeline, state machine, audio normalization, metadata save |
| `Snapzy/Services/Capture/RecordingMouseTracker.swift` | Cursor sampling for Smart Camera |
| `Snapzy/Services/Capture/RecordingMetadata.swift` | Metadata v6 model, store layout, index, migration, orphan cleanup |
| `Snapzy/Services/Capture/RecordingAudioLevelMeter.swift` | RMS metering for the status bar waveform |
| `Snapzy/Services/Capture/MouseClickHighlightService.swift` + `KeystrokeMonitorService.swift` | Global mouse monitors and head session keyboard tap behind recording overlays |
| `Snapzy/Services/Capture/TempCaptureManager.swift` | Recording save plan, processing dir lifecycle, temp recovery |
| `Snapzy/Services/Media/GIFConverter.swift` | Video → GIF conversion (AVFoundation + ImageIO) |

## Related docs

- [`VIDEO_EDITOR.md`](VIDEO_EDITOR.md) — trimming, zoom/Follow Mouse, speed segments, export of recorded videos
- [`CAPTURE.md`](CAPTURE.md) — screenshots, OCR, cutout, scrolling capture, post-capture routing
- [`STRUCTURE.md`](STRUCTURE.md) — runtime map and persistence layout
