# Quick Access

Floating post-capture card stack: appears after every screenshot/video/GIF when the default after-capture automation has its Show Quick Access step on (`showQuickAccess` matrix cell), offering hover actions, gestures, countdown auto-dismiss, pin windows, and the entry point into Annotate / Video Editor / cloud upload. Code lives in `Snapzy/Features/QuickAccess/`.

## Panel

- `QuickAccessPanel` — borderless `.nonactivatingPanel` NSPanel at `.floating` level; mouse-passthrough outside the card region (`updatePassthroughRegion`, `ignoresMouseEvents` toggled by hit-test). Registered via `CaptureChromeWindowRegistry.configureAppWindow`: `sharingType` is `.readOnly` (visible to screen recorders and meeting shares) only when "Include Snapzy in screenshots" (`screenshot.includeOwnApp`) or "Include Snapzy in recordings" (`recording.includeOwnApp`) is on, else `.none`; Snapzy screenshots leave it out by window ID unless `screenshot.includeOwnApp` is on (#628); applied once per panel since `show()` builds a fresh one.
- Show/hide transitions (`QuickAccessPanelController`) cannot wedge: a `show()`/`hide()` landing mid-transition force-closes the superseded panel instead of being dropped, and a watchdog force-completes any transition whose `NSAnimationContext` completion handler is dropped by AppKit (token-guarded, first finish wins). `QuickAccessManager` re-ensures the panel on every added card (`showPanelIfNeeded`), so a desynced panel self-heals on the next capture.
- `QuickAccessManager` — singleton stack state; `maxVisibleItems = 5` cards in the stack, newest at top, plus a separate `maxCollapsedItems = 16` parked on the edge (`QuickAccessStackCapacityPolicy`). When the stack is full, a new capture evicts the oldest unselected stack card, then the oldest stack card; parked cards are never evicted for it. Parking a 17th card evicts the card parked longest ago.
- Mouse monitors suspended during area capture (`suspendForCapture()` → panel + pin windows). Self-heal: `setWindowOpen(isOpen: false)` (editor window closed) reinstalls the panel's monitors — macOS can silently disable the global event tap after a runloop stall, which otherwise leaves hover dead.
- Slide-in animation: spring 0.4s (`QuickAccessAnimations.panelEnter`, damping 0.75); falls back to fade under reduceMotion. Appear sound via `QuickAccessSound`.
- Card hide/reappear (editor open/close) is driven by a SINGLE animation source: `QuickAccessStackView.animation(value: visibleItems.count)` — `QuickAccessManager.setWindowOpen` deliberately does NOT wrap its mutation in `withAnimation` (two compounding springs caused reappear jank).
- Position: 4-corner model `QuickAccessPosition`; prefs UI exposes left/right (bottom corners). Overlay scale 0.75–1.5 step 0.25 (`overlayScale`, scales `QuickAccessLayout` 180×112 base). Animation style slide/scale (`quickAccess.animationStyle`).
- Multi-display (#467): the panel is pinned to the display it appeared on (`QuickAccessScreenAnchor`, resolved by `CGDirectDisplayID`), and every later reposition — corner change, overlay resize, slide-out — targets that anchored screen, so moving the cursor to another display never teleports a visible panel. Each new capture re-anchors it: `showPanelIfNeeded` calls `moveToActiveScreenIfNeeded()`, which replays the slide-in on the capture display when the cursor has moved to a different one (instant jump under reduceMotion). Anchor falls back to the active screen if the display is unplugged. A panel mid slide-out is not reusable (`isDismissing`) — that path gets a fresh `showPanel()` instead, so a capture landing during the exit is never swallowed.

## Card Anatomy

- 180×112 pt base (`QuickAccessLayout.cardWidth/cardHeight`), scaled by overlay scale; 8pt spacing, stack scale/opacity falloff per card.
- `QuickAccessCardView` — thumbnail (`QuickAccessThumbnailGenerator`), duration badge for videos, pin indicator, progress overlays (`QuickAccessProgressView`): GIF conversion spinner/ring/check/fail and cloud upload states.
- Hover → dim + up to 2 center text buttons + up to 4 corner icon buttons (staggered reveal). Double-click opens the editor; right-click context menu mirrors actions plus a fixed **Rename…** entry just above the destructive group (not a slot action; see [HISTORY.md](HISTORY.md#rename)), destructive group last.
- Assigned-but-unavailable actions (already-uploaded cloud, screenshot-only on video) stay visible disabled.

## Actions

`QuickAccessActionKind` (9, all live): `copy`, `saveOrOpen`, `dismiss`, `delete`, `edit`, `uploadToCloud`, `pinToScreen`, `optimize`, `collapseToEdge`.

Default slots (`QuickAccessActionSlot.defaultAssignments`): centerTop copy, centerBottom saveOrOpen, topTrailing dismiss, topLeading delete, bottomLeading edit, bottomTrailing uploadToCloud. `pinToScreen`, `optimize` and `collapseToEdge` unassigned by default.

| Action | Behavior |
| --- | --- |
| `copy` | Runs the `copyFile` automation step (or copies the cloud link as text when the card has one) through `QuickAccessActionPerformer`, then dismisses; temp file kept on disk for paste-time reads (orphans cleaned next launch) |
| `saveOrOpen` | Temp: `TempCaptureManager.saveToExportLocation` (via `moveTempCapture`) move + history path update + annotation/video-editor sidecar move, then reveal in Finder unless Open in Finder After Saving is off (`quickAccess.openInFinderAfterSave`). Saved: reveal in Finder |
| `dismiss` | Card removed; temp file deleted unless a history record exists or the general pasteboard still references the file (#234 paste-integrity guard) |
| `delete` | Removes history record + annotation sidecar, deletes temp or trashes saved file, deletes recording metadata for videos |
| `edit` | Opens Annotate (screenshots) or Video Editor (video/GIF); pauses countdown. Video Editor restores its persisted cut/zoom/speed recipe when available. Editor Save commits to the current file and leaves a temporary card available for this card's later Save action |
| `uploadToCloud` | Runs the `upload` + `copyLink(url)` steps through `QuickAccessActionPerformer` (`CloudShareService.upload(fileURL:replacingKey:)`): sets the card's cloud link, copies the public link, deletes the old key on re-upload; gated by `CloudManager.isConfigured` |
| `pinToScreen` | Opens always-on-top pin window (screenshots only) |
| `collapseToEdge` | Tucks the card into the screen edge as a peek (see [Collapse to Edge](#collapse-to-edge-591)); non-destructive, also assignable as a swipe action (collapses from either direction) |

### Actions on step handlers (milestone 6)

`QuickAccessActionPerformer` (`Snapzy/Features/QuickAccess/Services/QuickAccessActionPerformer.swift`) is the one place card Copy and Upload touch the pasteboard or the network: it builds a one-file `AutomationRunState` bound to the card (invocation `quickAccess`, card id registered so the upload step sets that card's cloud link) and calls the same handlers automations use (`CopyFileStepHandler`, `UploadStepHandler`, `CopyLinkStepHandler`). Re-upload passes the card's old cloud key so the previous object is replaced (`QuickAccessActionEnvironment`). Nothing is written to the Activity log: a card button is not an automation run. `QuickAccessCardView` itself has no pasteboard or upload code (`scripts/check-automation-signals.sh` greps for it). Copy completes before the card is dismissed so the temp file still exists for the pasteboard read.

Not steps, still in `QuickAccessManager` / the optimize store: save-or-open, reveal, pin, delete, optimize, edit, dismiss, collapse. They move or rewrite the card's own temp file, history row and session data, which no step does. See [AUTOMATIONS.md](AUTOMATIONS.md).

Keyboard: hovering a card arms its action shortcuts (⌘C copy, ⌘S save/open, ⌘E edit, ⌘U upload, ⌘P pin, ⌘O optimize, ⌘⌫ delete, ⌘W dismiss, ⌥H collapse to edge). Bindings are routed only while `QuickAccessManager.hoveredItemID` is set, matched against the full key code + modifier set, and exact matches route back into `performAction` so keyboard and click share one path. Unregistered combinations always pass through to the focused app. Full mechanics, teardown paths, and validation rules: [SHORTCUTS.md](SHORTCUTS.md).

Customization: `QuickAccessActionConfigurationStore` — context-menu order (`quickAccess.actions.order.v1`), enabled set (`...enabled.v1`), slot assignments (`...slots.v1`). Settings → Quick Access preview card supports drag-to-slot + swipe zones + reset. Note: commit `dd4ccd5` removed only the after-capture auto-upload preference option; the manual `uploadToCloud` card action stays, additionally gated by `isEnabled(.uploadToCloud)`.

## Run Automation

Context menu → **Run Automation** submenu (placed after Upload, or before the destructive group when Upload is not in the menu). Lists automations from `AutomationStore.automations(for: .quickAccess, fileKind:)`: enabled, "Show in Quick Access" on, and at least one enabled step accepts the card's file kind (image / video / GIF). Hidden when empty.

- Runs `AutomationTriggerActions.runFromQuickAccess` → `AutomationLauncher.launch(invocation: .quickAccess, input:)` with the card's file, `isAlreadyInHistory: true` and `sourceQuickAccessItemID` = this card. The automation's capture source is skipped.
- The card is reused: an upload sets this card's cloud link; no second card, no new History row, no default canvas preset. The card's countdown is paused while the run is in flight.
- Rejections show a warning toast. Details: [AUTOMATIONS.md](AUTOMATIONS.md).

## Gestures

### Drag multiple captures

With drag and drop enabled, **Shift-click** each floating card to include it. Shift-click it again to remove it. An outline and a number show the order in which the files will be sent. The countdown pauses on selected cards. Drag any numbered card in any direction to drop the selection together. Dragging an unselected card sends only that file.

A successful drop dismisses the delivered cards and leaves the files available to the destination. Drop targets inside Snapzy that take only some of the files (an empty Annotate canvas, Mockup, the empty Video Editor) report which ones through `QuickAccessFileDrag.reportAccepted`, so the other cards stay selected. Other apps cannot report this, so an accepted drop dismisses every dragged card. Cancelling keeps the selection for another attempt. If a file is missing, the drag does not start. Dismiss or deselect that card and retry. Hidden and collapsed cards leave the selection. History keeps its own selection gestures.

### Other gestures

`QuickAccessDraggableView`:

- Mouse drag: 30pt direction threshold; drag toward panel edge = swipe-dismiss; drag away = drag-to-app file drag.
- Two-finger trackpad swipe: `QuickAccessTrackpadSwipeHelpers`, dismiss at distance 80 / velocity 300, sensitivity 0.5–3.0 multiplier; mode natural/inverted (`quickAccess.trackpad.swipe.mode`, default inverted).
- Per-direction action assignment via `QuickAccessSwipeActionStore` (`quickAccess.swipe.action.left/right`, both default dismiss).
- End-of-swipe decision is the pure `QuickAccessSwipeResolver` (snap back / perform action / collapse), locked by `QuickAccessGestureCharacterizationTests`.
- Two-finger move **down** over a card collapses it to the edge (#591). `handleVerticalSwipe` claims the gesture once the first 1.6pt of movement over the card is vertical-dominant (`QuickAccessVerticalSwipeHelpers`, ratio 1.35, precise deltas only), also when the pointer slid onto the card mid-scroll. Events without a scroll phase (smooth-scrolling mice) never start it, because they never report an end; otherwise the horizontal path runs unchanged. Direction uses physical finger movement (`isDirectionInvertedFromDevice`), so it is the same with natural scrolling on or off. Commit at 60pt or a ≥450pt/s flick past 12pt (`QuickAccessCollapseSwipePolicy`); the card follows the fingers (scale to 0.9, drop 28pt, drift 24pt toward the edge) and springs back below threshold. Gated by the `collapseToEdge` action being enabled; independent of the two-finger swipe toggle.

## Collapse to Edge (#591)

A card can be tucked into the screen edge and stay an active item while it is out of the way.

- **Collapse:** two-finger move down on a card, `collapseToEdge` action (⌥H hover shortcut, context menu, optional card slot or swipe action), or — when `quickAccess.swipeTowardEdgeCollapses` is on (default off) — a swipe toward the panel's edge instead of that direction's swipe action.
- **Restore:** click the peek, two-finger move up on it, or a two-finger sideways swipe back out of the edge (`inwardDelta`); same thresholds as collapse.
- **Model:** `QuickAccessItem.isCollapsed`; `isShownInPanel(hideCardWhenWindowOpen:)` drops collapsed cards from the stack and the panel's passthrough metrics. `QuickAccessManager.collapseItem(id:)` / `restoreCollapsedItem(id:)`. Collapsed cards hold their countdown (`isItemCountdownHeld`) and are skipped by `openEditorForNewestItem`. Restoring into a full stack parks the oldest stack card instead, sparing cards restored recently or selected for a drag.
- **Peek windows:** `QuickAccessEdgePeekController` keeps one fixed-size borderless `.nonactivatingPanel` per collapsed card, flush with the anchored screen's `visibleFrame` edge (`QuickAccessEdgePeekLayout`), so the main panel geometry and click-through rules are untouched. Rest, hover (16→44pt revealed) and enter/exit only move the full-size card inside the window with one spring (`QuickAccessEdgePeekView.motion`); the window never resizes. Hover only previews — restoring needs an explicit click or swipe, so brushing the edge never pulls cards out. Hovered peeks are ordered front so the panel gutter cannot swallow their clicks. Re-synced on item, position, scale, capture-display and screen-parameter changes. Capture-excluded via `CaptureChromeWindowRegistry`.
- **Click-through:** never assign `ignoresMouseEvents` on a live peek, trigger or drawer window, not even `false`. Once it is set, AppKit stops passing clicks through transparent pixels and the window blocks scrollbars and cards behind it. The main panel's transparent bleed along the edge and below the stack (`collapseBezelBleed`, `collapseBottomBleed`) passes clicks through in `shouldPassMouseThrough`.
- **Drawer:** a trigger tab beside the peeks opens a drawer with every parked card (`QuickAccessEdgeShelfView`): click it, or swipe it inward. It closes on a click outside, Esc, an outward swipe, Restore, or Open Editor, and is removed at once when a capture starts (`dismissEdgeSidebarImmediatelyIfNeeded`). The drawer is a non-activating panel that takes the keyboard while open: arrows select, Return restores, ⌘Return edits, ⌘C copies, ⌫ closes the card. Keys typed in another Snapzy window are left alone. **Restore (N)** counts what it will bring back: the free stack slots, or one card swapped in when the stack is full. GIFs show a still preview without Play, since AVFoundation cannot open them.
- **Drawer controls:** related actions share one glass pod (`.quickAccessEdgePod(on:)`) and highlight with a plain veil, so glass is never nested. Pods on a capture pin the glass dark with white ink; pods on the drawer follow the app appearance. Reveal them with scale, never opacity. The trigger tab is a convex capsule that runs past the screen edge, because native glass leaks a rectangle around concave ears.
- **Drawer spacing:** content sits `sidebarContentPadding` from all four sides, and the grip lives inside that padding rather than adding to it. Blocks are `sidebarCardSpacing` apart. With up to three cards the drawer height follows the real card heights, so no slack shows at the bottom.
- **Look:** peek and stack card share `QuickAccessCardSurface` (clip, backdrop, cached shadow, stroke) and `QuickAccessCardThumbnail`, so a collapsed card is the same card. Crowded columns overlap like a deck instead of shrinking cards.

## Auto-Dismiss Countdown

- `autoDismissDelay` 3–30s, default 10; pause on hover `pauseCountdownOnHover` default on.
- Countdown pauses while editing / GIF-converting / cloud-uploading, resumes when work finishes (`pauseCountdownForEditingItem` pauses the edited item + all newer items).
- Pinned items bypass the countdown.

## Pin Windows

- `QuickAccessPinWindowManager` + `QuickAccessPinWindow` + `QuickAccessPinWindowState` — screenshots only, always-on-top.
- Zoom presentation is selected in Settings → Quick Access → Pinned Image. `QuickAccessPinZoomModeStore` persists `fixedViewport` by default or `windowFollowsImage`; a setting change resets zoom/pan and updates all open pins while preserving their centers.
- Both modes use `NSScrollView` for image display. Pinch events are handled by the image document view over the image and by the scroll view over empty viewport space. Pinch zoom is clamped to 0.4x–8x, with 800% in the capsule menu. Fit returns to 100%; window-follows-image mode restores its initial window size, and fixed mode centers the image.
- Window follows image: the initial image keeps its aspect ratio and fits within 80% of the screen’s visible area. At 40% zoom, the window keeps a 240×180 minimum interactive frame and centers the image at its selected magnification, so exact pointer anchoring gives way to centering while the image is smaller than that minimum frame. Pinch and vertical scrolling zoom at the pointer and resize the window around that focal point; horizontal scrolling does not zoom. Images remain within the window, so image panning is unnecessary.
- Fixed viewport: the initial image is scaled to at most 80% of the screen width and the viewport height is capped at 80% of the visible screen. Unmodified precise two-finger scrolling pans only when the image overflows. Coarse and non-⌘-modified scrolling do not manipulate the image; ⌘-scroll zooms in both modes. Pan is clamped to image bounds, centering axes where the image is smaller.
- Lock mode: click-through except the unlock button; image fades to 0.18 on hover. Locked pins reject zoom and pan. A normal one-finger background drag moves the unlocked window; Esc closes an unlocked pin.
- Background dragging has one application-owned down/drag/up sequence, starts immediately past 4pt, and keeps a fixed screen-space grab offset across displays. Native background dragging is disabled; there is no timed native-to-manual fallback. Controls and the file drag-out handle retain their own events. While a pin owns the gesture, all pins defer hover/key-window changes; release, cancellation, flight, close, and capture monitor suspension clear ownership. Hover publishes only when its value changes, and viewport updates do not reassign an unchanged image for drawing.
- Debug drag summaries distinguish the requested origin, AppKit's actual `constrainFrameRect` result, and the final frame. Large raw differences at a screen's top edge can be constraints; the remaining difference must be checked separately for tracking drift.
- The Quick Access preferences compare both modes with a synchronized SwiftUI illustration of a fictional long page. The page is drawn from shapes and contains no bundled screenshot or photo.
- Drag-out handle (`QuickAccessPinDragHandleView`) re-exports the current rendered image to `Captures/PinDrags/` — saved edits included even while file write is in flight.
- Closing unpins the QA item and restarts its countdown. Transient `pinScreenshot(url:)` supports pinning arbitrary files.
- Screen Memory's Image mode opens these pin windows directly, even when the Quick Access stack is disabled. Its PNGs live in managed `Captures/` storage and enter History only when the global History setting is enabled; Text cards are separate, ephemeral cards (see [Screen Memory](CAPTURE.md#screen-memory)).
- Managed image pins hold a file reference through closing, including the exit animation, so retention and cache cleanup leave the active file intact. After the last pin releases it, an owned temporary image is reclaimed when no History or clipboard reference requires it; cleanup defers if the History reference state cannot be determined. Pinning an existing external file does not transfer ownership or delete that file on close.

## Flow In

```mermaid
flowchart TD
    A["Capture saved"] --> B["PostCaptureActionHandler"]
    B -->|showQuickAccess on| C["QuickAccessManager.addScreenshot / addVideo"]
    D["GIF output"] --> E["Placeholder card -> GIFConverter.convert"]
    E --> F["Swap item URL to GIF"]
    F --> G["handleVideoCapture(skipQuickAccess: true)"]
    H["History open"] --> I["QuickAccessManager.restoreHistoryItem(record)"]
    I --> J{"Card for URL exists?"}
    J -->|Yes| K["Reuse card (dedupe by URL)"]
    J -->|No| L["Insert restored card with history thumbnail"]
    K --> M["Annotate / Video Editor"]
    L --> M
```

- See [POST_CAPTURE.md](POST_CAPTURE.md) for the routing matrix, [RECORDING.md](RECORDING.md) for the GIF swap, [HISTORY.md](HISTORY.md) for restore.
- **Ask Where to Save**: for normal captures, `PostCaptureActionHandler` prompts and moves the temp file before the default automation runs, so the Quick Access card is created directly for the saved URL (cancelling or a move failure keeps the temp file and shows the card's Save button). For flows that already created a card before `handleVideoCapture(url:skipQuickAccess: true)` runs (GIF conversion, studio recordings), `RecordingCoordinator` holds the card's non-idle processing state until post-capture routing completes (so auto-dismiss and card actions cannot race with the Save panel), and a confirmed move calls `QuickAccessManager.replaceItemURL(_:with:)` (delegating to `updateItemURL(id:newURL:)`) so the existing card points at the moved file without adding a second card.
- Clipboard copy runs before Quick Access work so pasteboard updates stay immediate. Exception: the re-copy after an EDITED save runs off-main (decode/encode in background, serialized) and lands ~100-300ms after the window closes — keeps the card reappear stall-free.
- Save/copy/drag of a pinned screenshot pushes the new render into the open pin window as soon as the background render completes (~50-100ms after save-and-close). The instant 200px anti-flash thumbnail is card-only and is never sent to the pin window (pin sizing derives from the full-res image).

## Editor Session Handoff

- Opening Annotate or Video Editor associates the window with the Quick Access item, hides that card, and pauses the item countdown plus newer cards.
- Editor Save is an in-place commit. For a temporary capture, the edited media stays at its temp URL and the card remains the owner of promotion. For a saved capture, Replace Original writes to the existing destination; Save As Copy is an explicit alternate.
- Video Editor sessions persist a versioned recipe plus a private unrendered source snapshot. Reopening the card or a matching History record restores the cut/trim sequence, zoom blocks, speed blocks, and export context so another edit can continue from the original source.
- When a temp card is promoted, `QuickAccessManager` moves the video-editor session package from the temp path to the saved destination. Deleting the card removes the package; retention cleanup removes packages whose media is no longer active.
- The card is refreshed while the editor is still hidden, then reappears only after the editor closes. Thumbnail and URL updates preserve the item’s window, pin, processing, and cloud state.
- Editing a cloud-linked capture marks its old cloud object stale; the card’s upload action can re-upload the edited file. Dismissing the card still controls session-cache cleanup and temp-file lifecycle.

## Preferences Surface

Settings → Quick Access: position (left/right), overlay size, sound effects, open in Finder after saving, auto-close delay + pause on hover, two-finger swipe (mode, sensitivity, per-direction actions), swipe toward edge to collapse, action customization. See [PREFERENCES.md](PREFERENCES.md).

## Related docs

- [POST_CAPTURE.md](POST_CAPTURE.md) — default after-capture automation and routing into Quick Access
- [CAPTURE.md](CAPTURE.md) — capture flows producing cards
- [RECORDING.md](RECORDING.md) — GIF conversion placeholder swap
- [ANNOTATE.md](ANNOTATE.md) — edit action, sidecars, drag-to-app
- [VIDEO_EDITOR.md](VIDEO_EDITOR.md) — video/GIF editor entry
- [HISTORY.md](HISTORY.md) — restore-to-Quick-Access flow
- [AUTOMATIONS.md](AUTOMATIONS.md) — Run Automation on a card
- [CLOUD.md](CLOUD.md) — manual upload gating
- [PREFERENCES.md](PREFERENCES.md) — settings keys
