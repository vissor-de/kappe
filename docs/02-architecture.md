# Kappe: Architecture

## Stack

| Layer | Choice |
| --- | --- |
| Language | Swift 6, strict concurrency |
| UI | SwiftUI for windows and settings, AppKit where SwiftUI is not enough (overlay, Shelf panel, drag and drop, editor canvas) |
| Capture | ScreenCaptureKit (`SCShareableContent`, `SCScreenshotManager`) |
| Text recognition | Vision (`VNRecognizeTextRequest`, accurate mode, on-device) |
| Image work | Core Image, Core Graphics, ImageIO |
| Index | SQLite via GRDB, with FTS5 for text search |
| Shortcuts | Kappe's own `KappeShortcuts` (Carbon RegisterEventHotKey, no third-party code) |
| Typeface | Geist Sans (OFL), bundled in `app/App/Fonts/` (Regular, Medium, SemiBold), registered at launch via `ATSApplicationFontsPath`. All UI text goes through the `textStyle(_:)` helper at token sizes |
| Icons | Tabler outline (MIT), stroke 1.75, stored as template vector PDFs in `Assets.xcassets/Icons/`. Add one with `app/scripts/add-icon.sh NAME`; use with `Icon("name", size: 16)` |
| Updates | Sparkle, with its own EdDSA update signing (no Apple account needed), appcast and DMG served as static files from kappe.pro |
| AI connector | Kappe's own minimal MCP server in `KappeMCP` (stdio, newline-delimited JSON-RPC 2.0), no third-party code |
| Minimum macOS | macOS 14 (same as Ununu; `SCScreenshotManager` needs 14) |
| Licence | GPL-3.0-or-later, same as Ununu. Every source file carries `SPDX-License-Identifier: GPL-3.0-or-later` |

No network code anywhere in the app except Sparkle's update check, which can be turned off.

## App shape

Kappe is a menu bar app (`LSUIElement = YES`, no Dock icon by default).

| Surface | Implementation |
| --- | --- |
| Menu bar item | `NSStatusItem` with a SwiftUI menu |
| Capture overlay | One borderless `NSPanel` per display at `.screenSaver` level, covering the full screen, drawing a frozen frame of the screen captured at trigger time |
| Shelf | Non-activating floating `NSPanel` (`.nonactivatingPanel`, `.floating` level), so it never steals focus from the app you are working in |
| Library | Standard `NSWindow` hosting SwiftUI, with a minimum content size |
| Editor | Standard `NSWindow`, AppKit canvas view hosted in SwiftUI chrome, minimum content size |
| Pin | Borderless, non-activating floating `NSPanel` per pinned image on every Space, optional `ignoresMouseEvents` for click-through (⌥ over the pin gives control back); the controls bar is a child panel shown on hover; pins are not restored after relaunch |
| Precision tools | Reuse the capture overlay in tool mode |
| Settings | SwiftUI `Settings` scene |
| Onboarding | SwiftUI window shown on first launch: permissions, shortcut takeover, launch at login |

## Project layout

One Xcode project, app target plus local Swift packages so each part can be built and tested on its own.

```
kappe/
  docs/                      these documents
  App/                       app target: entry point, menu bar, windows, settings, onboarding
  Packages/
    KappeCore/               models, paths, settings, file store, index (GRDB), cleanup
    KappeCapture/            ScreenCaptureKit wrapper, overlay, snapping, scrolling capture
    KappeVision/             text recognition, secret detection for redaction, image registration
    KappeEditor/             annotation model, canvas, renderer, export
    KappeShelf/              Shelf panel, drag source, quick actions
    KappeLibrary/            Library window views and view models
    KappeTools/              colour picker, measure, pin, grab text
    KappeShortcuts/          Kappe's own shortcuts
  MCP/
    kappe-mcp/               command line target, the Claude connector
```

## Storage

### Files

- Captures live in `~/Pictures/Kappe/YYYY/MM/`.
- File name: `Kappe 2026-12-07 at 11.05.32.png`. If two captures share a second, append ` 2`, ` 3`.
- Format: PNG, with the correct display scale (Retina captures stay at 2x pixel density, DPI metadata set so they display at the right size).
- The save location can be changed in settings. Kappe then asks whether to move existing captures into the new folder or keep them where they are (see Capture roots).

### Originals and edits

- When a capture is edited for the first time, the untouched original is copied to `~/Library/Application Support/Kappe/originals/<id>.png` (the capture's own extension, so `.jpg` for JPEG captures).
- The annotation document is stored as JSON in `~/Library/Application Support/Kappe/edits/<id>.json`: `schema` (currently 5; versions 1 to 4 are migrated on load, a newer schema is refused rather than misread), the image size in points and its scale, the crop as a rectangle in the original's pixels (absent: the whole image), the presentation (background `none`, `light`, `dark` or `wallpaper`, padding in points), and every object bottom to top with its kind, geometry in image points (origin top left), colour, width, arrow style, text, text size, step number, blur or pixelate strength, and for objects made by smart redaction the suggestion they hide; plus the dismissed redaction suggestions and the lifted subject (`lift`, see Click to cut out). Code: `KappeEditor` (`EditDocument`, `EditStorage`, `EditRenderer`).
- Saving renders the original plus the objects with Core Graphics at the original's pixel density: the crop, plus the padding on every side, over the background. Blur (Gaussian) and pixelate (CIPixellate) are computed with Core Image from the original's pixels under each area and drawn above the image, below every other object, so the saved file holds no trace of what they cover; objects outside the crop stay in the JSON but are not drawn. With a lifted subject the order is the lift's (see Click to cut out). The canvas draws with the same `EditRenderer`. The rendered result replaces the library file atomically, keeping its star and note attributes. The row gets `edited_at` (migration `v4`), the new file size and date, and its text goes back to pending. Revert to original puts the original file back and removes both files from Application Support.
- The PNG in the library folder is always the rendered, current version. Other apps always see the finished image.
- Reopening the editor loads original plus JSON, so every edit stays changeable.

### Index

`~/Library/Application Support/Kappe/index.sqlite`, opened through a GRDB `DatabasePool` (WAL) with a `DatabaseMigrator`. Code: `KappeCore` (`IndexDatabase`, `Capture`, `CaptureStore`).

Table `captures` (migration `v1`):

| Column | Type | Notes |
| --- | --- | --- |
| id | TEXT | UUID as lowercase string, primary key |
| file_name | TEXT | not null, e.g. `Kappe 2026-12-07 at 11.05.32.png` |
| relative_path | TEXT | not null, unique, relative to the save folder, e.g. `2026/12/Kappe 2026-12-07 at 11.05.32.png` |
| created_at | DATETIME | not null, capture time |
| width | INTEGER | not null, pixels |
| height | INTEGER | not null, pixels |
| scale | DOUBLE | not null, 1.0 or 2.0 |
| source_app_name | TEXT | nullable, app in front at capture time |
| source_bundle_id | TEXT | nullable |
| title | TEXT | nullable |
| note | TEXT | nullable, user note (empty notes stored as NULL) |
| starred | BOOLEAN | not null, default false |
| on_shelf | BOOLEAN | not null, default true |
| text_status | TEXT | not null, default `pending`; pending, done, failed |
| deleted_at | DATETIME | nullable, set when the capture is moved to the Trash |

Indexes: `captures_created_at` on `created_at`, `captures_source_bundle_id` on `source_bundle_id`.

FTS5 virtual table `capture_text(capture_id UNINDEXED, body)` with tokenizer `unicode61 remove_diacritics 2`, so "cafe" finds "Café".

Rules:

- The folder is the source of truth. The index is a cache.
- On launch, and when the folder changes (FSEvents), Kappe reconciles: new PNGs are added and queued for text recognition, missing files are removed from the index.
- Deleting the index loses only stars, notes and Shelf state, never images. Stars and notes are also written to the file as extended attributes (`pro.kappe.starred`, `pro.kappe.note`) so a rebuild recovers them.

### Capture roots

Captures can live in more than one folder. Migration `v3` adds a `root` column to `captures`: NULL means the current save folder, otherwise it holds the absolute path of an earlier save folder; `relative_path` is unique per root (index `captures_root_path` on `IFNULL(root, '')`, `relative_path`). When the save folder changes and the old one holds captures, Settings asks "Move your captures to the new folder?". Move (`KappeLibrary` `FolderMover`) moves every indexed file into the new folder under the same `YYYY/MM` path, keeping its extended attributes, with the ` 2`, ` 3` rule for names already taken, then clears the rows' roots; a file that cannot be moved stays where it is with its old root. Keep where they are only records the old folder as the root of its rows. Either way no capture is marked deleted. At launch every known root (the save folder plus each distinct `root` of a capture that is not deleted) gets its own `FolderSync` rescan and FSEvents watcher; a root nested inside another is left out of the outer one's scan. Only a file missing from a readable root marks its capture deleted: a root that is missing or cannot be listed (an unplugged drive, no permission, an unreadable subfolder) is skipped.

### Auto cleanup

Phase 13, KappeCore `AutoCleanup` (on, 30 days by default; 7, 30 or 90 in Settings › Library). A capture is taken when it is not deleted, not starred, not on the Shelf, not open in the editor, not pinned, has no Text note the user edited (`notes.user_edited`, migration `v7`: set by saves in Kappe's editor and changes to the file outside Kappe, not by the Apple Intelligence clean-up), and was created more than the chosen days ago. Its image, its Text note and its editor original and annotations (Application Support `originals/<id>.*`, `edits/<id>.json`) go to the Trash with `FileManager.trashItem`; rows get `deleted_at`, so a file put back from the Trash is restored by the folder sync. Nothing is deleted permanently: a file whose volume has no Trash, or that cannot be moved, stays, and so does the rest of that capture. Runs after the launch rescan and every 24 hours while Kappe runs, oldest first in batches of 200, at utility priority, logged with counts (category `cleanup`). Leaving soon in the Library is the same rule (`CleanupRule.leavesSoon`): what the cleanup takes within the next 7 days.

Manual Delete (Library, Shelf; KappeShelf `CaptureTrash`, the one delete path) moves the image to the Trash, marks the row deleted, and moves the editor original and edit JSON to the Trash too, like the cleanup. The Text note stays and keeps working in the Text view, its source shown as gone (Source panel hidden). The image put back is restored by the folder sync under the same id, so an original and edit JSON put back with it are used by the editor again. A leftover original that cannot be moved is logged and left.

## Capture pipeline

1. Shortcut fires.
2. Kappe grabs a still frame of every display with `SCScreenshotManager` before showing anything, so menus and hover states are preserved.
3. Overlay panels show the frozen frames.
4. User selects region, window, element or full screen.
5. Kappe crops from the frozen frame (region, full screen) or captures the window directly with `SCContentFilter(desktopIndependentWindow:)` for a clean window image with transparent corners.
6. Write PNG to the library folder, write index row, copy to clipboard, add to Shelf.
7. Queue text recognition in the background at low priority.

Target: from mouse release to clipboard in under 150ms for a typical Retina region.

### Snapping

- **Windows:** `SCShareableContent` window list, filtered to on-screen, non-Kappe windows, ordered by layer.
- **UI elements:** Accessibility API (`AXUIElementCopyElementAtPosition`, then walk up to a reasonable container and read `kAXFrameAttribute`). Needs Accessibility permission; without it, element snapping is simply unavailable and everything else works.

### Colour picker loupe

Only the colour picker shows a loupe; region capture has none. It is drawn from the frozen frame, so it is exact, and shows a zoomed pixel grid, the cursor position and the colour under the cursor.

### Scrolling capture

Built in Phase 12 (Scrolling.png; S3 in 04-decisions.md).

1. Scrolling mode of the capture overlay (toolbar button and key 4, the menu panel, ⌃⇧⌘4). The region is selected as in region mode, ⌘ snapping included; releasing the drag (or ⌘-click on an element, Return, double-click) starts the scrolling state. The self-timer does not apply.
2. The overlay closes. A frame window (dim outside the region, the glow border inside its edge, the hint "Scroll to capture more · Return finish · Esc cancel") ignores the mouse, so clicks and scrolling reach the app beneath. The user scrolls; Kappe does not scroll for them.
3. `DisplayCapturer.regionCapture` makes one `SCContentFilter` (the display, leaving out Kappe's app) and an `SCStreamConfiguration` with the region as `sourceRect` at native pixels; `SCScreenshotManager` takes a frame every 125 ms (about 8 per second). `ScrollCaptureEngine` (an actor) feeds a frame to the stitcher only when its pixels differ from the last frame.
4. `ScrollStitcher` aligns each frame with the last accepted one: candidates from Vision `VNTranslationalImageRegistrationRequest` and from row hashes (8-row windows), each confirmed by a row-difference check over the whole overlap; a failing frame is rejected and the reference stays. Rows identical at the top and bottom while content moves are sticky bands, kept once (top from the first frame, bottom from the lowest). Output at native pixels, at most 20,000 px tall: at the limit capturing stops and the panel says so.
5. The preview panel (nonactivating, takes the keyboard so the scrolled app stays in front) shows the top of the result at its width with seam lines, the frame count ("3 of ?"), the size in pixels and which sticky bands were kept. Return or Done saves through the normal path (FileStore, captures row, clipboard, Shelf, toast); Escape cancels.

## Shelf

- Holds captures where `on_shelf = 1`, newest on top.
- Drag out provides both the file URL and the image data, so it works in apps that accept files (Claude, Slack, Finder) and in apps that accept only images.
- Multi-select drag provides all selected file URLs.
- "Clear Shelf" sets `on_shelf = 0`. Files stay in the library.
- Position: left or right screen edge, on the display with the cursor at capture time.

## Text recognition and search

- Vision accurate mode, automatic language detection, language correction on.
- Runs in a background queue after each capture and for any file added to the folder from outside.
- Results go into FTS5. Search matches OCR text, notes, app name and window title.

## Smart redaction

Code: `KappeVision/Redaction` (detection), `KappeEditor` (`Redaction.swift`, schema 3), `App/Editor/RedactionReview.swift` (banner, review, canvas).

**Detectors** (`SecretDetectors`, pure Swift and Foundation, no network). They run over the recognised lines joined with newlines, so an address on two lines is one match. Where two overlap, the more specific wins, in this order:

- Private keys: a PEM `BEGIN … PRIVATE KEY` header with the base64 lines under it and the END line.
- Links with secrets: `user:password@` in a URL, and the value of `key=`, `token=`, `secret=`, `password=`, `sig=` (and parameter names ending in them) in the query.
- API keys with known prefixes: `sk-ant-`, `sk-`, `sk_live_`/`sk_test_`, `ghp_`, `gho_` (and the other `gh?_`), `github_pat_`, `AKIA`, `xoxb-`, `xoxp-`, `AIza`, `glpat-`.
- JWTs: three base64url parts whose first part decodes to a JSON object.
- IBANs: country code, check digits and exactly that country's length, then the mod-97 check.
- Payment cards: 13 to 19 digits (single spaces or dashes allowed) passing Luhn.
- Email addresses.
- IP addresses: IPv4 with valid octets; IPv6 accepted by `inet_pton` with at least three groups written out (times and `::1` are not).
- Phone numbers (`NSDataDetector`, 7 to 15 digits) and street addresses (`NSDataDetector`).
- High-entropy strings: 20+ characters without white space, Shannon entropy above 4.0 bits per character, letters and digits and at least three of lower, upper, digit, symbol (hex digests and UUIDs stay out).

**Box narrowing.** Text recognition stores, per line, every word (white-space separated run) with the box Vision gives for exactly that character range (`VNRecognizedText.boundingBox(for:)`). A match covers the words it spans; a word only partly inside the match is cut in proportion to its characters. One box per line of the match, padded by 2 pt and kept inside the image.

**OCR cache.** Lines with their line and word boxes live in `~/Library/Caches/pro.kappe.Kappe/ocr/<id>.json`, stamped with the size and modification date of the image they were read from (the saved original of an edited capture, else the library file); a different file is read again. A capture that was never edited and whose indexed text (`capture_text`) has nothing for the detectors skips recognition altogether.

**Review.** Detection runs in the background when the editor opens. Open suggestions show the privacy banner above the image (Review, Hide all); Review shows the boxes on the canvas and the list in the inspector (Editor-redact.png): tick or untick, Hide with Blur, Pixelate or Solid, Skip, Hide N items, and Hide or Dismiss per item. Accepting makes ordinary blur, pixelate or solid objects at Strong, tagged with the suggestion's fingerprint and label ("Email hidden" on the canvas); they move, resize, delete and undo like any object, and deleting one offers the suggestion again. Dismissed fingerprints (a hash of kind, text and place, never the text) are stored in the edit JSON (schema 3) and are not offered again for that capture; a capture with dismissals and no other edits keeps a JSON with only them, and its image stays the original. Nothing is redacted silently. Copy, Copy for AI and Save As render the current document, so accepted objects are always in them.

**Phase 10 hook.** `RedactionPass` returns `RedactionSuggestion`s for the recognised lines; `RuleBasedRedactionPass` is the first. `RedactionScanner` runs the passes in order and drops a later suggestion for a place already covered. The Apple Intelligence pass (see Smarter redaction under Apple Intelligence) runs after it in the background when Smarter redaction is on; its suggestions carry `source: .intelligence`, which shows the sparkle and "Names and addresses found by Apple Intelligence" in the review.

## Copy for AI

- Downscale so the long edge is at most 1568px, keeping aspect ratio. Smaller images are not upscaled.
- Keep PNG for screenshots of UI and text (sharper text than JPEG).
- Put the result on the clipboard as image data and as a temporary file URL, so it pastes into Claude and drops into upload fields.
- Code: the `KappeAI` package (`CopyForAI`), used by the Shelf, the Library and the editor through the app's `CopyForAIService`. A capture is copied from its library file, so saved edits are included; the editor copies its live render.
- The long edge comes from the Copy for AI size setting (1092, 1568 or 2048 px; 1568 by default).
- The temporary file is `~/Library/Caches/pro.kappe.Kappe/ai/Kappe <title or app> <yyyy-MM-dd at HH.mm.ss>.png` (" 2", " 3"… when taken). Files older than 24 hours are removed at launch.
- One pasteboard item per image (PNG data plus file URL), in selection order, at most 10 at once; more shows the error toast "Copy for AI works with up to 10 captures".
- Feedback: the Copy-ai.png toast with the final size. Its Apple Intelligence description line comes in Phase 10 (`CopyForAIService.describe`).

## Kappe connector for Claude (MCP)

A small command line tool `kappe-mcp` inside the app bundle at `Kappe.app/Contents/MacOS/kappe-mcp`.

- Transport: stdio. Claude Code or Claude Desktop starts it on demand. Nothing listens on a network port.
- Reads the index and files directly, read-only. Works even when the Kappe app is not running.

Tools:

| Tool | Input | Returns |
| --- | --- | --- |
| `list_recent` | `limit` (default 5, max 20), optional `since` | List of captures: id, time, app, window title, size, starred |
| `get_screenshot` | `id`, optional `max_edge` (default 1568) | The image, downscaled, plus its metadata |
| `get_latest` | optional `count` (default 1, max 5) | The newest images with metadata |
| `search` | `query`, optional `limit` | Matching captures with the matched text snippet |
| `list_starred` | optional `limit` | Starred captures |

Limits not fixed by the table: `max_edge` 100 to 4096; `search` limit 1 to 20, default 10; `list_starred` limit 1 to 50, default 20; `get_latest` images use 1568. Out-of-range input is an MCP invalid-params error with a plain sentence.

Behaviour:

- Opens `index.sqlite` with GRDB `readonly` (works with WAL; SQLite may create the `-shm` file, no data is written). Never writes, never touches the network. Logs to stderr only.
- Reads files from their capture roots and the save folder from the `pro.kappe.Kappe` defaults domain, read-only.
- Images are PNG (base64 MCP image content) with the same downscale as Copy for AI (`KappeCore/ImageDownscale`), each followed by a text block: id, time, app, window title, title, ai title and ai description (when made), size, starred, note.
- `search` is the Library's FTS5 query and returns the snippet with matches in bold. Deleted captures are never returned; a missing file is skipped with a note.

"What Claude can read" switches, read on every call:

| Switch off | Effect |
| --- | --- |
| Recent captures | `list_recent` and `get_latest` answer that it is turned off in Kappe settings |
| Text search | `search` answers that it is turned off |
| Starred captures | `list_starred` answers that it is turned off |

`get_screenshot` opens any capture while Recent or Text search is on; with only Starred on, only starred captures; with all three off it answers that reading is turned off.

Code: tool logic in `Packages/KappeMCP`, the executable's `main.swift` in `MCP/kappe-mcp` (target `kappe-mcp` in `project.yml`, embedded in `Contents/MacOS`, signed with Hardened Runtime). Setup logic in `KappeAI/ClaudeSetup.swift`, the settings side in `App/Settings/ClaudeConnector.swift`.

Setup from Kappe settings, one click each. Both use the real path of the running bundle (`Bundle.main`), never a fixed `/Applications` path:

- **Claude Code:** finds `claude` on PATH, `~/.claude/local`, `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin` and runs `claude mcp add --scope user kappe -- <bundle>/Contents/MacOS/kappe-mcp` (an existing entry is removed first). Without the CLI the command is copied to the clipboard. Connected when `claude mcp get kappe` succeeds and points at this bundle.
- **Claude app:** after a sheet showing the exact entry, adds `"kappe": {"command": "<path>"}` under `mcpServers` in `~/Library/Application Support/Claude/claude_desktop_config.json`. Every other key is kept, the file is created if missing, the previous file is backed up to `claude_desktop_config.json.kappe-backup`, and invalid JSON is refused untouched. Remove follows the same backup rule. The Claude app must be restarted.
- An entry pointing at another copy of Kappe shows as stale, with Update.

## Shortcut takeover

### Goal

⌘⇧3, ⌘⇧4 and ⌘⇧5 open Kappe.

### Mechanism

macOS stores its screenshot shortcuts in `com.apple.symbolichotkeys` (`AppleSymbolicHotKeys`). The relevant entries:

| ID | Native action | Default |
| --- | --- | --- |
| 28 | Save picture of screen as file | ⌘⇧3 |
| 29 | Copy picture of screen to clipboard | ⌃⌘⇧3 |
| 30 | Save picture of selected area as file | ⌘⇧4 |
| 31 | Copy picture of selected area to clipboard | ⌃⌘⇧4 |
| 184 | Screenshot and recording options | ⌘⇧5 |

Decision (spike S1, 2026-12-07): Kappe never writes `com.apple.symbolichotkeys`.

On macOS 27.0.1, writing disabled entries plus `activateSettings -u` turned the native shortcuts off immediately, but restoring them (deleting the keys, or writing explicit enabled entries, plus `activateSettings -u`) did not turn them back on without a logout. Programmatic takeover and restore is therefore not reliable.

Flow:

1. Onboarding guides the user to switch off the native screenshot shortcuts once in System Settings › Keyboard › Keyboard Shortcuts › Screenshots, with a button that opens that pane.
2. Kappe registers ⌘⇧3, ⌘⇧4 and ⌘⇧5 as its own shortcuts.
3. The "native shortcuts work when Kappe is not running" behaviour is dropped. There is no restore LaunchAgent.

### Global shortcuts

`KappeShortcuts` registers every shortcut of Settings › Shortcuts: Region ⇧⌘4, Window ⌥⇧⌘4, Full screen ⇧⌘3, Scrolling ⌃⇧⌘4, Repeat last region ⌥⇧⌘R, the capture overlay with its mode toolbar ⇧⌘5, and the tools Pick colour ⌥⌘C, Measure ⌥⌘M, Grab text ⌥⌘T, Pin last capture ⌥⌘P. It uses Carbon `RegisterEventHotKey` itself (one registration per shortcut, one `kEventHotKeyPressed` handler, no Accessibility permission). Shortcuts are stored in UserDefaults as `shortcuts.<action>` (JSON, `false` when cleared, absent for the default); values from pre-release builds' `KeyboardShortcuts_<action>` keys are copied once, then never read. A combination macOS or another app holds fails to register, and the Shortcuts tab says so under that row. While a menu tracks, hot keys do not arrive, so key presses are matched from the event queue instead. Every shortcut has a handler since scrolling capture was built (Phase 12); `KappeShortcut.isAvailable` stays as the switch for a shortcut whose feature is not built, so it never takes keys from other apps. A shortcut on ⇧⌘3, ⇧⌘4 or ⇧⌘5 is active only while "Use ⇧⌘3, ⇧⌘4 and ⇧⌘5 for Kappe" is on; every other one is always active once set. Recording refuses a combination another Kappe shortcut already uses. Kappe reads, never writes, `com.apple.symbolichotkeys` (CFPreferences, ids 28, 30 and 184; a missing entry counts as enabled) to tell whether macOS still owns those keys, when Kappe becomes active and every 2 s while the Shortcuts tab or onboarding page 3 is on screen, and shows a status line there. A shortcut skips the wait for the menu fade that menu actions need, so the overlay appears sooner.

## Apple Intelligence

Optional layer, compiled in for everyone, active only where supported. Kappe's minimum stays macOS 14; this code is behind `#available(macOS 27, *)` and the model's availability check.

### Activation

- `KappeIntelligence/IntelligenceService` (main actor, observable) holds the availability: available, model not ready, not enabled, device not eligible, macOS too old. It reads `SystemLanguageModel.default.availability` at launch, whenever Kappe becomes active, and every minute while the answer is "model not ready" or "not enabled". Settings › Intelligence shows this state; nothing calls FoundationModels directly anywhere else.
- Available: the features run (unless the user turned one off) and the backfill names existing captures.
- Not available: nothing runs. The Intelligence tab shows the reason in plain words and its toggles show off.
- No setting needs to be flipped by the user for activation. It is automatic both ways.
- Every FoundationModels call is behind `#if canImport(FoundationModels)` and `#available(macOS 27, *)`; the app weak-links the framework (`-weak_framework FoundationModels`), so Kappe still launches on macOS 14.

### Automatic names

Code: `KappeIntelligence` (prompt, validation, queue, renamer, power rule), `App/AI/AutomaticNames.swift` (wiring).

- **Input.** The recognised text (first 1500 characters, blank lines and runs of spaces collapsed), the source app name and the capture time, plus the image scaled to 768 px on its long edge when the model reports `.vision` (S4). Text only otherwise; the output is the same either way.
- **Instructions.** Never invent names, numbers, dates or facts; when unsure, say what kind of screen it is ("Settings window with two toggles"); never repeat secrets.
- **Output.** Guided generation (`@Generable`): `title` and `description`. No tags (no design shows them; `ai_tags` stays empty). `NamingValidator` then enforces: title 3–7 words (cut at 7, trailing joining words dropped; fewer than 3 is a failure), sentence case (Title Case output is lowered, acronyms and mixed case like iPhone kept), quotes and trailing period removed; description one or two sentences, at most 220 characters, ending in a full stop.
- **Queue.** `NamingQueue`, one request at a time at utility priority, 20 s timeout per capture, one `LanguageModelSession` per capture. Time per capture is logged (`pro.kappe.Kappe`, category `intelligence`). An error, timeout or unusable output is logged and the capture keeps its fallback title; it is tried again on the next launch.
- **When.** After each capture once its text recognition is done (`TextRecognitionQueue` reports every finished capture; with recognition off, right after saving), while "Automatic names" is on. An editor save asks for a new name (the text is read again first). Then the backfill: captures without an AI title, newest first, only on power or above 30 % battery, and not while a capture overlay or self-timer is open (checked again every minute and when the overlay closes). Never runs while unavailable.
- **Titles shown.** The user's title (`captures.title`) always wins and is never written by Kappe; then `ai_title`; then the fallback ("App, HH:MM"). Shelf tiles put an 11 pt sparkles icon before an AI title (Shelf-light.png); the Library, the menu panel and Copy for AI file names use the AI title without a sparkle. The sparkles icon is only used for AI-made content.
- **Toast.** A capture named within 30 s of being taken shows "Saved as “…” | ✦ Apple Intelligence" (Shelf-light.png).
- **File rename.** With a name, the file becomes `<title> 2026-12-07 at 11.05.32.png` (title part: no `/ \ : |` or control characters, no leading dots, at most 80 characters cut at a word; " 2", " 3"… when taken). Tied to "Automatic names", whose row says the title is "used in the file name"; there is no separate switch in the designs. Skipped when the capture has the user's title, when the file has a name given outside Kappe (anything not ending in Kappe's date stamp), and while it is open in the editor. `CaptureRenamer` moves the file, then records the new path and file stats in the index, so the folder sync sees no outside change (an FSEvents batch arriving in between is matched as a move of the same capture by size and date).

### Copy with description

When "Copy with description" is on, Apple Intelligence is available and the capture has a description made from the image as it is now (no editor save since, no unsaved edits in the editor), the description goes as plain text (`public.utf8-plain-text`) in the same pasteboard item as the PNG and the file URL. With one capture the toast reads "Copied for AI with description" and shows the description line and "✦ Apple Intelligence" (Copy-ai.png). With several, each item carries its own description and the toast has no description line.

### Ask your library

Code: `KappeIntelligence` (`AskQuery`, `AskPrompt`, `LibraryAsk`), `CaptureStore.askCandidates`, `App/Library/LibraryAsk.swift` (UI). On-device only; nothing leaves the Mac.

- **Where.** A mode of the Library's search field (Ask-light.png): the sparkles at the end of the empty search field switch it to Ask. The header then reads "Ask", the field is 420 pt with the sparkles in front and the view switch is hidden. Shown only while Apple Intelligence is available and "Ask your library" is on; otherwise hidden. Return asks, Escape clears (and, with nothing to clear, goes back to search). One question at a time.
- **Retrieval.** The question becomes an FTS5 query: words as the tokenizer sees them, lower case, English stop words, question words and "screenshot"-type words removed, joined by OR, prefix on the last word. Time words become a date range in the user's calendar and time zone: today, yesterday, this/last week, this/last month, this/last year, a month name ("in December": the most recent one not in the future; "May" and short names only after "in"). App names from the index found in the question as whole words (longest first) become an app filter. Matching runs on `capture_text` (only while text recognition is on) and on `capture_meta`'s title, note, app, AI title and AI description (not the file name). Top 8 by bm25 rank, newest first on ties; deleted captures never. A question with only filters takes the newest 8 in range.
- **Answer.** Each candidate goes to the model numbered 1–8 with time, app, title, description and the first 600 characters of its text. Guided generation returns `answer` (cut to 3 sentences) and the `ids` used; ids that are not candidates are dropped. The instructions forbid inventing and ask for a plain "not found" with a search suggestion. 20 s timeout. Nothing matched: the model is not asked ("No captures match"). Model error or timeout: the plain search results with "Couldn’t write an answer."
- **Shown.** "N captures match ✦ Apple Intelligence", the answer, one grid of only the captures it used (the first selected, its card line "Best match: …", the others their description), and "Found by meaning, not only by matching words. Runs on this Mac." While working: "Looking through your captures…". The detail pane in Ask shows preview, title, file name, Copy, Copy for AI, the description with "✦ Apple Intelligence", App and Captured. No streaming.
- **Privacy.** Text recognition off: only titles, descriptions, notes and app names are used. The Claude tab's limits (starred only and the like) are for Claude and do not apply here.

### Smarter redaction

A second `RedactionPass` (`IntelligenceRedactionPass`, KappeIntelligence) after the rule-based one, only when Apple Intelligence is available and Settings › Intelligence › Smarter redaction is on (`RedactionPasses.intelligence()` in the app). Input: the recognised lines from the OCR cache, joined with newlines (`RedactionText`, shared with the rule-based pass) and cut to 4000 characters at a line break. Guided generation returns spans, each with the exact text, a kind (person name, postal address, other personal detail such as a date of birth or an ID number) and a short reason; the instructions limit it to personal data about people and rule out product and company names, UI labels, public places and code identifiers, leaving out anything unsure. Validation drops empty spans and unknown kinds, dedupes, and keeps at most 40. Each span is found in the OCR text (`SpanMatcher`: case-sensitive first, then ignoring case; whitespace in the span matches any whitespace, so a span across a line join matches) at every place it occurs, then cut to word boxes with the same narrowing and 2 pt padding as the rules; unmatched spans are dropped. Kinds: `personName`, `address`, `personalDetail`. Suggestions carry `source: .intelligence` (sparkle, "found by Apple Intelligence"). The editor shows the rule-based suggestions first, then runs this pass in the background with a 20 s timeout and merges its results (`RedactionScanner.merge`: a suggestion over a place already covered is dropped, so rule-based ones win); the banner and review update when they arrive, and unticked items stay unticked. Without the pass, a never-edited capture whose indexed text has no rule-based match skips recognition; with it, only one without indexed text does. The model is mocked in tests.

### Click to cut out

The editor's Cut out tool (Cutout-select.png), Vision's `VNGenerateForegroundInstanceMaskRequest` (macOS 14), independent of FoundationModels; the inspector shows the Apple Intelligence label as the design does. Entering the mode runs the request once per editor session off the main thread (`ForegroundInstances`, KappeVision) and makes each instance's soft mask at the original's size (`generateScaledMaskForImage`). The canvas shows the whole original dimmed (45 % black); the instance under the pointer (from Vision's label map) and the selected ones are drawn undimmed, the selection outlined in white. Click selects, Shift-click adds or removes, a click on the background clears. The masks' maths has no Vision in it (`AlphaMask`, `CutoutMath`, KappeEditor): bounds of the pixels at 3 % or more, crop, union of several instances, alpha from the mask.

**Subject selected** (Cutout-select.png). Under the selection, "Subject, W × H" in pixels (Vision does not name what it found) and the action bar: Lift to layer (primary), Remove background, Copy, Save. Both keep their screen size at any zoom; they sit 14 pt and 10 pt below the subject, move above it when they would leave the visible canvas at the bottom, and stay 12 pt inside every edge and above the hint bar (`CutoutBarLayout`). The inspector: "Cut out" with the Apple Intelligence label, the hint, the preview on a checkerboard, what Lift to layer does, and Lift to layer, Copy cut-out and Save as capture stacked at the bottom; in a short editor the preview gives up height first, so the buttons never leave the panel. Copy cut-out puts a PNG on the clipboard; Save as capture adds a PNG capture to the Library with the same source app and the title "<title> cutout". Both are the subject alone on transparency, cropped to its bounds. Lift to layer (Return) lifts the selection on background Original; Remove background lifts it on background None. Both switch to Select with the subject selected.

**The lift model** (`SubjectLift`, KappeEditor, edit schema 5). The edit JSON's `lift` holds the selection's mask (`mask`: bounds in the original's pixels plus an 8-bit gray PNG of the mask), `offset` in image points, `scale` (uniform around the centre of the mask's bounds, 0.1 to 8), `background`, `behindCount`, `subjectHidden` and `backgroundHidden`. `LiftBackground` is `original` (the screenshot as it is, with its blur, pixelate and solid areas), `blur` with an amount from 0 to 100 (100 is a 40 pt Gaussian blur of that screenshot), or `colour` with White, Sand, Blush, Ink or none (None: transparent). `behindCount` is how many annotations, from the bottom of `annotations`, are drawn behind the subject; the rest are in front. Blur, pixelate and solid areas belong to the pixels: they are always at the bottom of `annotations`, apply to the background and the subject alike, and are not listed as layers. A schema 4 file's `cutout` mask is migrated to a lift with that mask on background None, in place, nothing behind it. Put Subject Back (the Subject row's menu, or Delete), Restore Background (the canvas menu), undo and Revert take the lift away.

**Render order** (`EditRenderer.drawLifted`): the background (Original: the screenshot and its areas; Blur: the same, blurred; Colour: the fill, or nothing for None), the objects behind the subject, the subject (the screenshot's pixels and its areas through the mask, moved by `offset` and scaled by `scale`), then the objects in front. A hidden layer is not drawn, exported or hit. A JPEG capture gets the Light background where a lift on None leaves it transparent.

**Moving needs a Colour background.** Offset and scale only apply with Colour (`LiftBackground.allowsMoving`). With Original or Blur the screenshot behind still holds the subject in its place, and Kappe cannot fill the hole a moved subject would leave, so the subject stays where it is: the handles still show, and the first attempt to move it in an editor window shows the toast "Switch the background to Colour to move the subject." Switching back to Original or Blur puts the subject back in place without forgetting its offset and scale.

**Editing a lift** (Select tool). A click on the subject's pixels selects it (`hitLayer`, front to back with the objects). Drag inside it to move it, drag a corner handle to scale it uniformly around the opposite corner, an edge handle around the opposite edge's midpoint; one drag is one undo step. Arrow keys nudge by 1 pt, 10 pt with Shift; presses less than a second apart merge into one undo step. Delete puts the subject back. Cursors: open hand over the subject, closed hand while dragging, resize cursors on the handles (macOS 14 has no diagonal resize cursor and shows a crosshair on the corners).

**Layers panel** (Cutout-layers.png, Cutout-colour.png; `LayerList`, `LayersInspector`), shown with the Select tool while the subject or nothing is selected. Rows front to back: the objects in front, Subject, the objects behind, Background, each with a thumbnail, name, detail and an eye that hides the layer (`Annotation.hidden`, `subjectHidden`, `backgroundHidden`), each change one undo step. Object rows can be dragged: above the Subject row puts the object in front, below it behind; a 2 pt line in the ring colour shows where it goes, nothing goes below Background, and the drop rewrites the annotation order and `behindCount` together in one undo step. Below the list: Background (Original, Blur, Colour), the Blur amount slider (60 the first time) or the Colour swatches (24 pt swatches in 33 pt cells, 6 pt apart), and Copy subject only and Save subject as capture at the bottom. The list never scrolls on its own: when the panel is taller than the window, the whole panel scrolls, buttons included.

No subject found: the toast "No subject found" and back to Select. The tool follows Settings › Intelligence › "Click to cut out" alone (off: shown dimmed, with the reason as its tooltip). Because it uses Vision rather than Apple Intelligence it works on every supported Mac: unlike the other Intelligence rows, that row stays usable while Apple Intelligence is not available, and its subtitle then adds "Works on this Mac."

### Index additions

Migration v5 adds to `captures`: `ai_title`, `ai_description`, `ai_tags` (reserved), `ai_model_version` (e.g. "apple-on-device macOS 27.0.1") and `ai_generated_at`, all nullable. A capture needs naming when `ai_generated_at` is empty or older than `edited_at`. The name search table `capture_meta` is rebuilt with `ai_title` and `ai_description` columns (FTS5 tables cannot gain columns) and its triggers recreated, so search finds AI titles and descriptions. kappe-mcp adds `ai title:` and `ai description:` lines to each capture's metadata when present, and its `title:` follows the same order as the app.

## Text notes

- A note is a Markdown file next to its capture: `Kappe 2026-12-07 at 10.40.12.md` beside the `.png`, with a small front matter block (`capture`, `app`, `created`, `title`).
- Raw text comes from the stored Vision OCR result (lines with positions). Without Apple Intelligence, lines are joined in reading order into paragraphs.
- With Apple Intelligence, a guided-generation pass turns the OCR lines plus the image into Markdown: headings, lists, tables, fenced code, links, and a title.
- Clean-up rules (Phase 11 step 2, `KappeIntelligence/NoteCleanup.swift`):
  - Input: the note's plain text (the recognised lines in reading order, with their line breaks), the source capture downscaled to 768 px on its long edge when the model reads images, and the source app. Texts over 6,000 characters stay plain.
  - Guided generation returns a title (3 to 7 words, sentence case, no period; checked like automatic names) and a Markdown body. The instructions: keep every piece of information in the same order; only restore lists, pipe tables with a header row, fenced code (language hint only when obvious), headings the source clearly has, links only for URLs visible in the text; join OCR line breaks inside sentences; never add, summarise, translate or invent.
  - Safety check before accepting: both texts are lowercased and stripped of Markdown (fence lines with their language hint, table rule lines, list, quote and heading markers, every non-letter, non-digit character) and compared as word sets. More than 3 % of the original words missing, or more than 5 % new words, rejects the result; the note keeps its plain text and the reason is logged.
  - The title becomes the body's first "# " heading (a first heading already saying it is kept; other top-level headings become "## ") and the front matter `title`; `ai_cleaned` is set.
  - 30 s at most, one at a time, utility priority. Runs while Apple Intelligence is available and "Automatic names" is on (the Intelligence settings have no Text switch).
  - After Keep as text the plain note is written at once, then replaced when the clean-up is ready, only if it is unedited: never cleaned, modified when created, its text and file unchanged, and no typing waiting to be saved. Otherwise it stays as the user has it.
  - Backfill: unedited notes that were never cleaned, newest first, with the power rule of automatic names (on power or above 30 % battery, no capture overlay open). A note that fails is not tried again until the next launch.
  - "Clean Up with Apple Intelligence" (the Text view's note menu, shown only while Apple Intelligence is available) cleans any note, edited or not, from its current text; the editor puts the result in as one undo step, and undoing it also clears `ai_cleaned`.
- Index (migration v6): table `notes` (id, capture_id, relative_path, root, title, created_at, modified_at, deleted_at, ai_cleaned, file_size, file_mtime) and `notes_fts` (title, body) with the captures' tokenizer. The title is the first "# " heading, else the first line; Kappe keeps the front matter `title` in step with it. One note per capture.
- Search: the Library's capture search also matches note text (the capture is the result), the Text view searches notes, and Ask your library reads the note body as a capture's text.
- Folder sync reads `.md` files: changed outside Kappe updates the index, removed marks the note deleted (a file put back is restored), a new `.md` beside a capture without a note is attached to it, any other `.md` is ignored. Notes move and are renamed with their capture.
- Editing: a plain text editor with live Markdown styling for headings, lists and tables. Saves to the file; the folder stays the source of truth.
- Kappe connector gains `list_notes`, `get_note` and note results in `search`, under the "Search by text in captures" switch (the Claude settings have no notes switch).

## Permissions

| Permission | Why | Without it |
| --- | --- | --- |
| Screen Recording | Required by macOS for any screen capture | Kappe cannot capture; onboarding blocks until granted |
| Accessibility | Snap to UI elements, measure between elements | Element snapping and element measuring are off, everything else works |

No other permissions. No network entitlement needed beyond Sparkle.

## Distribution

- Not sandboxed, not on the Mac App Store (sandboxing blocks shortcut takeover and the MCP setup).
- No paid Apple Developer account. The DMG is downloaded from kappe.pro and from GitHub Releases on vissor-de/kappe.
- The app is signed with a free, self-made code signing certificate that stays the same for every release. This matters: macOS ties the Screen Recording and Accessibility permissions to the app's signature. With a stable certificate, users grant permissions once and keep them across updates. With plain ad-hoc signing, every update would ask for the permissions again.
- Not notarized, so on first open macOS blocks the app once. The user opens it via System Settings, Privacy & Security, Open Anyway. The download page and the DMG background show this step clearly. After that it opens normally.
- Sparkle 2.10.1 updates, signed with Sparkle's own EdDSA key, appcast on kappe.pro (`SUFeedURL` https://kappe.pro/appcast.xml, `SUPublicEDKey` and `SUScheduledCheckInterval` 86400 in `project.yml`). The private key is in the maintainer's login keychain only (Sparkle account "kappe"). Automatic checks start after Sparkle's own permission prompt on the second launch; Settings has no switch for them (no design shows one), so the prompt, or `defaults write pro.kappe.Kappe SUEnableAutomaticChecks -bool false`, turns them off. `AppUpdater` (App/Settings) wraps Sparkle's standard interface: a failed background check is only logged, a failed manual check shows one plain message. A benchmark run never starts the updater. Sparkle's helpers (Autoupdate, Updater.app, Installer.xpc, Downloader.xpc) are re-signed with Kappe Development and Hardened Runtime by a build phase before the app is signed. The app has the `com.apple.security.cs.disable-library-validation` entitlement: Hardened Runtime loads only frameworks from the same Apple team, and the self-made certificate has no team ID, so without it Sparkle.framework is refused at launch. Sparkle is the only dynamic library Kappe embeds.
- Release: `app/scripts/make-dmg.sh` builds Release (universal), checks the signature, and writes `dist/Kappe-<version>.dmg` with dmgbuild (Finder is never driven): Kappe at (170, 194), an Applications link at (490, 194), window 660 × 440, background drawn from the tokens by `make-dmg-background.swift` into `design/dmg/`. `app/scripts/make-appcast.sh` writes `dist/appcast.xml` with `generate_appcast`, release notes from CHANGELOG.md, downloads under https://kappe.pro/download/.
- No Homebrew cask for now: Homebrew is moving away from apps that are not notarized (to verify before release).

## Performance targets

| Measure | Target |
| --- | --- |
| Shortcut to overlay visible | under 100ms |
| Mouse release to clipboard | under 150ms |
| Library open with 10,000 captures | under 500ms, smooth scrolling |
| Search results | under 100ms while typing |
| Idle memory | under 80 MB |
| Idle CPU | near 0% |

## Performance results

Phase 13, step 2 (2026-12-07) and step 3 (2026-12-08). Apple M3 Pro, 18 GB, macOS 27.0.1, three displays. Release build, synthetic library of 10,226 captures (10,000 generated plus the benchmark's own), each with recognised text, a Text note on every fifth. Medians, with p90 where measured.

How it was measured: `app/scripts/benchmark.sh [label] [--idle] [--keep]`. It builds a Debug copy with Release optimisation (the harness is compiled only into Debug builds: `#if DEBUG`; a Release build has no benchmark code and reads no benchmark launch arguments) and starts it with `-KappeBenchmarkRoot <temporary folder>` (library, index, caches and a separate settings suite all inside that folder) and `-KappeBenchmark generate|run|idle`; `KAPPE_BENCH_ONLY=overlay,capture,library,search,shelf,editor,text` picks parts. The harness (`App/Debug/Benchmark.swift`) is not in any menu. Its windows are transparent and click-through, it never activates, copies to a private pasteboard and registers no shortcuts, so it runs next to a normal Kappe without disturbing it. Results land in `results-<label>.json` with the load average at the start of each part; the folder is removed at the end unless `--keep`.

Machine load matters, so every row names it (the 1-minute load average). Step 2's "after" runs had loads of 14 to 21 (headless Chrome, a renderer, compilers); step 3's runs had 3 to 6. The overlay and capture need awake, unlocked displays.

| Measure | Target | Before (step 2 start) | Step 2 | Step 3 | Result |
| --- | --- | --- | --- | --- | --- |
| Shortcut to overlay visible (first display) | under 100 ms | 108 ms (p95 158) | 126 ms, load 14 | 66 ms, p90 73, load 3.2 | Met |
| Shortcut to overlay on all 3 displays | | (same as above) | (same) | 113 ms, p90 121, load 3.2 | Each display shows as its frame arrives |
| Mouse release to clipboard | under 150 ms | 25 ms | 119 ms, load 14 | 59 ms, p90 68, load 3.2 | Met |
| Mouse release to file saved / Library row | | 24 ms | 118 ms, load 14 | 59 ms, p90 68, load 3.2 | |
| Mouse release to thumbnail | | 64 ms | 177 ms, load 14 | 90 ms, p90 97, load 3.2 | |
| Library first open, 10k captures | under 500 ms | 398 ms | 478 ms, load 21 | 251 ms, load 3.0 | Met |
| Library reopen | | 398 ms (window kept) | 90 ms | 99 ms | |
| Library fast scroll (200 pt a frame, 12,000 pt/s), frames over 16 ms | smooth | not measured | 37 %, median 13 ms, load 21 | 0.03 % (1 of 3,300), median 1.9 ms, p90 2.2, load 5.8 | Met (target under 5 %) |
| Library normal scroll (one screen a second, 30 s), frames over 16 ms | smooth | not measured | not measured | 0 % (0 of 1,601), median 0.7 ms, p90 1.3 | Met |
| Memory after scrolling all 10k | | 784 MB | 274–329 MB | 343 MB (84 thumbnails), released when the window closes | |
| Search, one word, results shown | under 100 ms | 1,300 ms (query 57 ms) | 85 ms, load 21 | 65 ms, p90 66 (query 29 ms), load 3.0 | Met |
| Search, three words | under 100 ms | 236 ms | 60 ms | 48 ms, p90 50 (query 18 ms) | Met |
| Search, prefix ("dashbo") | under 100 ms | not measured | 85 ms | 64 ms, p90 65 (query 29 ms) | Met |
| Launch to ready, rescan of 10k | | 856 ms | 660 ms | 717 ms | |
| Text recognition, 2880×1800 | | 282 per minute | 72 per minute, load 21 | 226 per minute | Load-bound; code unchanged |
| Editor open, 5K capture | | 185 ms | 272 ms, load 21 | 148 ms, p90 150 | |
| Editor save, blur, crop, 20 objects | | 82 ms | 246 ms, load 21 | 84 ms, p90 226 | |
| Shelf, 50 items, visible | | 17 ms (all thumbnails 72 ms) | 104 ms, load 21 | 40 ms (all thumbnails 135 ms) | |
| Menu panel open | | 61 ms first, 20 ms later | 19 ms later | 51 ms first, 8 ms later | |
| Idle memory, 10 minutes after launch | under 80 MB | 36 MB | 23 MB | 25 MB, load 2.1 | Met |
| Idle CPU, sampled over 60 s | near 0 % | not measured | 0.02 %, 0 wakeups | 0.00 %, 1 wakeup per 10 s | Met |

The overlay rows are 20 runs; the first capture after the windows have been swapped for fresh ones (a minute idle) takes 100 ms median over 5 runs. The capture rows are 10 runs.

What changed in step 2:

- Search: one query for matching ids (text, notes and metadata in a materialised CTE) instead of building every snippet for every hit; snippets load only for rows on screen, in batches. The Library no longer re-renders on identical index updates (`removeDuplicates`).
- Library: day grouping went from 83 ms to 5 ms for 10k captures (sorted input, day ranges, shared formatters); captures are found through an id index instead of a scan. Each thumbnail has its own observable slot, so loading one redraws one tile, not the grid. Closing the window drops thumbnails and the window's views.
- Shelf and menu panel: hidden panels are released with their thumbnails, except the four the menu panel shows.
- Capture: the overlay toolbar is built once and reused; the window list is fetched after the frames instead of competing with them.
- Caches and settings follow `Paths`, so the benchmark (and tests) never touch the user's own.

What changed in step 3:

- Overlay windows are made ahead of time, one per display (`OverlayWindowPool`), and rebuilt when the displays change. A capture only gives each window its new frozen frame, resets it and orders it in; after the capture the windows are hidden, not closed, and let go of their frames. The windows are made deferred, so they hold no window-server surfaces until first shown, and a minute after the last capture they are swapped for fresh deferred ones: idle memory stays at 25 MB (the pre-made windows had cost about 50 MB).
- The frames of all displays are still taken in parallel, but each display's overlay shows as soon as its own frame arrives (`DisplayCapturer.frames`). While the frames are taken, the hidden windows go on screen fully transparent and click-through, so the window server's work of showing them (20–25 ms) overlaps the capture. The colour picker loupe's copy of the frame's pixels is read in the background and the loupe follows a moment after the frame. A display ScreenCaptureKit does not list (asleep, just reconnected) is left out instead of failing the whole capture.
- Tried and dropped: showing the capture's GPU surface directly (no copy, but its colours come back in Rec. 709 rather than the display's profile, which would change saved captures) and preparing Core Animation's copy of the frame in the background (no gain).
- Library grid: AppKit `NSCollectionView` with reused tiles instead of SwiftUI's lazy grid (same tokens and the same interaction layer: selection, keyboard, drag-out, context menu, day headers). With thumbnails already decoded off the main thread at tile size, the SwiftUI grid still missed a frame in 10–15 % of fast-scroll frames: making each tile anew was the cost. Banners (permission, folder problems) sit above the grid instead of scrolling with it.
- Thumbnails are decoded with ImageIO at the tile's exact pixel size (`ThumbnailCache.thumbnail(id:source:covering:)`, `kCGImageSourceThumbnailMaxPixelSize`, `kCGImageSourceShouldCacheImmediately`) on background tasks. The rows two screens above and below the visible ones are loaded ahead, and loads for rows that scroll far away are cancelled. Memory keeps the visible and loaded-ahead rows only: (2 × 10 + 8) rows × columns, at least 60 thumbnails.
