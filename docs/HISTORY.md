# Capture History

Persistent history of screenshots, videos, and GIFs backed by GRDB SQLite, with Traditional and Hanging presentations of the same records. Both use the restore-to-Quick-Access flow to reopen captures in Annotate or Video Editor with editable sessions. Code: `Snapzy/Features/History/` + `Snapzy/Services/History/`.

## Entry Points

- Status bar menu (Capture History).
- Deep link `snapzy://open/history` (aliases `history`, `capture-history`).
- Global shortcut `GlobalShortcutKind.history`, default ⌘⇧H (`ShortcutConfig.defaultHistory`), rebindable in Preferences → Shortcuts.

## Floating Panel

- `HistoryFloatingManager` — panel state. Modes `compact` / `expanded`; position `topCenter` / `bottomCenter` (`HistoryPanelPosition.center` exists for config import, not in UI); panel scale 0.8–1.4 (`history.floating.scale`); `maxDisplayedItems` default 10; background `HistoryBackgroundStyle` hud / solid; toggle-mode shortcut default ⌘E (`defaultToggleModeShortcut`); pin state `isPinned` (session-based, elevated window level `floating + 2`, suppresses auto-dismiss on blur).
- `HistoryFloatingPanel` keyboard: unmodified Left/Right moves the compact carousel focus one card at a time; expanded-grid arrows move within the four-column grid without wrapping. With one expanded card selected and focused, an unmodified arrow moves both selection and focus; with zero or multiple cards selected, or when a singleton selection differs from focus, it moves focus only. Shift-click and Shift+arrows share a reversible selected range, including after a singleton focus move. Enter opens the focused card even during multi-selection. ⌘C copies selected records (or the focused card when none are selected), ⌘A selects all, ⌘P toggles pin, and ⌫ deletes selected records. Search-field caret movement remains native; arrow and panel shortcuts are suppressed while text input is active.
- Compact: type filter pills + horizontal `HistoryCompactCarouselView` cards + trailing controls (Open Full History, Pin, Close).
- Expanded: type pills + filename search (150ms debounce, `HistorySearchViewModel`) + time filters all / 24H / 7D / 30D (`HistoryFloatingTimeFilter`) + 4-column grid + multi-select + selection bar + custom `HistoryFloatingScrollbar` + trailing controls (Collapse, Pin, Close).

## Hanging History

Select **Settings → History → Display style → Hanging** to enable the top-edge shelf. Traditional remains the default; switching styles does not copy or delete captures.

- Move the pointer to the physical top edge of a display and pause briefly to reveal the shelf. Moving away hides it after a short delay; **Keep Open** holds it in place.
- The cable spans the display's top corners. The row shows the newest matching captures that fit, up to the configured maximum, without horizontal scrolling. A displaced card falls and fades out when a new capture arrives; its History record remains available.
- Hover over a card for a larger preview. Screenshot cards support independent image pins. Open, copy, drag-out, and context-menu actions reuse the existing History flow; **Browse All** opens the traditional expanded browser.
- Selection overlays and still captures temporarily hide the shelf and its preview. An already-open shelf returns afterward with its Keep Open state intact. Dismissing it or switching styles during selection cancels restoration.
- Recording controls do not block the shelf: top-edge reveal remains available while recording or paused. Hanging windows follow the existing **Include Snapzy** capture preferences; they are excluded by default.
- Reduce Motion disables card transitions. Large previews decode at most 1200 pixels on their longest side, use a bounded memory cache, and do not write preview files to disk.

`HistoryHangingManager` owns the shelf, cable, and capture suspension. `HistoryHangingLayout` contains screen geometry, row capacity, and hover timing; `HistoryHangingPreviewController` manages passive preview windows.

## Card Actions

- Context menu (`HistoryContextMenu`): Open in Finder, Copy, Edit, Upload to Cloud (only when `CloudManager.isConfigured`; live overlay states via `HistoryCloudUploadOverlayView`), Delete — destructive last.
- Double-click opens the editor; cards expose a Restore pill.
- Compact-carousel and expanded-grid cards also support native file drag-out. Dragging a card carries its existing screenshot, video, or GIF file directly to Finder, Messages, Mail, Notes, Slack, Discord, browser file-upload controls, editors, and other compatible drop targets. Single-click selection and double-click editor opening remain unchanged. When a scrollable list receives an unambiguous primary-axis mouse drag, the list keeps scrolling; cross-axis or diagonal card movement starts the file drag.
- History drag is file-centric: apps that only accept inline pixel data may reject it, and cards whose source file is missing do not start a drag. History records and files remain in place after a successful drop.
- Cloud upload here is manual; commit `dd4ccd5` removed only the after-capture auto-upload preference option, not this surface.

## Restore Flow

```mermaid
flowchart TD
    A["History item open / Edit"] --> B["HistoryWindowController.openItem(record)"]
    B --> C["QuickAccessManager.restoreHistoryItem(record)"]
    C --> D{"Quick Access card for URL exists?"}
    D -->|Yes| E["Reuse existing card"]
    D -->|No| F["Insert restored card with history thumbnail metadata"]
    E --> G{"Capture type"}
    F --> G
    G -->|Screenshot| H["AnnotateManager.openAnnotation(for:)"]
    H --> H1{"Editable session?"}
    H1 -->|QA cache| H2["In-memory AnnotationSessionData"]
    H1 -->|Sidecar| H3["AnnotationSessionStore.load (signature-validated)"]
    H1 -->|No| H4["Open flattened image"]
    G -->|Video / GIF| I["VideoEditorManager.openEditor(for:)"]
```

- Sidecar package format and signature validation: see [ANNOTATE.md](ANNOTATE.md#session-sidecars).
- Restored saves follow the same Quick Access session behavior as fresh captures; already-saved files expose Open in the save/open slot.

## Run Automation

`HistoryContextMenu` (shared by the grid, carousel and floating views) adds a **Run Automation** submenu after the cloud upload item. Lists `AutomationStore.automations(for: .history, fileKind:)`: enabled, "Show in History" on, with at least one enabled step accepting the record's kind (`captureType` → image / video / GIF). Hidden when empty; items are disabled when the file no longer exists.

- Runs `AutomationTriggerActions.runFromHistory` → `AutomationLauncher.launch(invocation: .history, input:)` with the record's file and `isAlreadyInHistory: true`: no new History row, no canvas preset, the original file is not modified.
- Rejections show a warning toast. Details: [AUTOMATIONS.md](AUTOMATIONS.md).

## Storage

- Database: GRDB SQLite at `~/Library/Application Support/Snapzy/snapzy.db` via `DatabaseManager` (`Services/Cloud/`). Migrations: `v1_createCloudUploadRecords`, `v2_createCaptureHistoryRecords`. Launch repair/reset recovery archives db files to `DatabaseRecovery-<timestamp>/`.
- `CaptureHistoryStore` — GRDB `ValueObservation` publishes records; `add` is a no-op when `history.enabled` is off; `updateFilePath` (temp→export move), `markFileChanged`, `hasRecord(forFilePath:)`, `removeByFilePath`.
- Media files: temp captures live in Application Support temp root; saved captures in the user export folder — history only records paths.
- Thumbnails: `HistoryThumbnailGenerator` — JPEG, max dimension 208, stored in `HistoryThumbnails/`; `NSCache` memory cache 160 items / 48MB.

## Retention

- `CaptureHistoryRetentionService` — sweep at launch + every 24h timer.
- Prefs: `history.retentionDays` (default 30, 0 = forever), `history.maxCount` (default 500, 0 = unlimited).
- Sweep deletes: records older than retention, count-overflow records, unreferenced temp files, orphan thumbnails, orphan annotation sidecars (source gone / no active record / signature mismatch).
- The sweep reads records straight from the database (`CaptureHistoryStore.fetchRecords()`), not the observed `records`, which is still empty at launch until the GRDB observation publishes; if the read fails the sweep skips orphan cleanup instead of treating history as empty.
- `clearAllHistory()` deletes records + thumbnails + sidecars but keeps capture files on disk.
- `history.floating.autoClearDays` is persisted/exported but never consumed — dead setting.

## Temp File Interplay

- Launch `TempCaptureManager.cleanupOrphanedFiles` skips files referenced by active history records and keeps recent temp files while history is enabled (retention window); retention owns their eventual deletion.
- Quick Access dismiss deletes the temp file unless a history record exists or the general pasteboard still references it (`ClipboardHelper.isReferencedByGeneralPasteboard`, changeCount-matched); Quick Access delete removes the record first so the temp file actually goes away.

## Preferences Surface

Settings → History: enable toggle, floating panel (position, scale, max items, background, toggle-mode shortcut), display, retention days / max count, storage info. See [PREFERENCES.md](PREFERENCES.md).

## Dead / Legacy Code

Unused (kept in tree): `HistoryMainView` (except `HistoryBackdropView`, still used by the floating panel + preferences + cloud history), `HistoryItemView`, `HistoryToolbar`, `HistoryFilterBar`, `HistoryGridView`. Live card views are `HistoryCardView` / `HistoryExpandedCaptureCardView` / `HistoryCompactCarouselView`.

## Related docs

- [QUICK_ACCESS.md](QUICK_ACCESS.md) — restore target and card lifecycle
- [AUTOMATIONS.md](AUTOMATIONS.md) — Run Automation on a record
- [ANNOTATE.md](ANNOTATE.md) — editable session restore, sidecar format
- [VIDEO_EDITOR.md](VIDEO_EDITOR.md) — video/GIF restore target
- [POST_CAPTURE.md](POST_CAPTURE.md) — where history records are created
- [CLOUD.md](CLOUD.md) — upload records sharing `snapzy.db`
- [PREFERENCES.md](PREFERENCES.md) — settings keys
