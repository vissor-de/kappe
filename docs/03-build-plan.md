# Kappe: Build Plan

Each phase is split into small, focused Claude Code prompts when we get there. One prompt at a time, report back, then the next. Phases are done in this order.

Every phase ends with the app building, launching, and the phase's feature working end to end on Visar's Mac.

## Design first

Design comes before any UI code. Visar leads the design; brand, icon, typeface and tokens are his.

1. **App icon:** designed by Visar, final files in `design/app-icon/`.
2. **Foundation:** design tokens (colour, type, spacing, radius), light and dark, in `design/tokens.json` and `design/tokens.md`, plus the base components (buttons, fields, list rows, panels, the Shelf tile).
3. **Screens:** every surface in light and dark: capture overlay, Shelf, Library, editor, precision tools, pin, settings, onboarding. Sources in `design/source/`, exports in `design/screens/`.

The Phase 0 spikes need no UI, so they can run while design is in progress.

## Phase 0: Spikes

Prove the risky parts before building on them. Throwaway code in a `spikes/` folder.

1. **Shortcut takeover:** done 2026-12-07. On macOS 27.0.1 native ⌘⇧3/4/5 could be disabled without logout, but not restored without logout. Programmatic takeover dropped; onboarding asks the user to switch off the native shortcuts once (decision 10, 02-architecture.md).
2. **Element snapping:** postponed 2026-12-07, then built in Phase 8 with fallback: no AX data means plain behaviour. Read element frames under the cursor with the Accessibility API in Safari, Figma, Xcode, Finder, Slack. Result decides how far element snapping goes in v1.
3. **Scrolling capture:** postponed 2026-12-07, done at the start of Phase 12 (2026-12-07): passes with synthetic pages, scrolling capture stays in v1 (S3 in 04-decisions.md).
4. **Apple Intelligence:** postponed 2026-12-07, tested at the start of Phase 10. On an M1 Mac with macOS 27, confirm the on-device model accepts image attachments, measure time per capture for a title and description, and test tap-to-segment. Result sets which Intelligence features ship in v1.

## Phase 1: Skeleton

Done 2026-12-07.

- Xcode project, packages from 02-architecture.md, Swift 6 strict concurrency.
- Menu bar item with a placeholder menu.
- Settings window with save location.
- Onboarding with Screen Recording permission.
- `KappeCore`: paths, settings, file store, index with GRDB and migrations.

## Phase 2: Capture

Done 2026-12-07.

- Frozen frame capture of all displays.
- Overlay with region selection, live size, arrow key nudging.
- Full screen capture.
- Window capture with transparent corners.
- Save PNG, index row, clipboard.
- Repeat last region, timer.

## Phase 3: Shelf

- Shelf panel, newest on top.
- Drag out single and multiple, file URL plus image data.
- Hover quick actions: copy, star, delete, reveal.
- Clear Shelf, position, auto-hide.
- Capture toast; custom menu bar panel.

Done 2026-12-07.

## Phase 4: Library and search

- Library window, grouped by day, filter by app.
- Preview, Quick Look, keyboard navigation, star, note.
- Folder reconciliation with FSEvents.
- Text recognition queue and FTS5 search.
- Extended attributes for stars and notes.

Done 2026-12-07.

## Phase 5: Shortcuts

- Own customisable shortcuts for every action.
- Onboarding step to switch off native shortcuts, then register ⌘⇧3/4/5.
- Onboarding step for launch at login.

Done 2026-12-07.

## Phase 6: Editor

- Canvas, arrow, line, rectangle, ellipse, text, highlighter, numbered steps, blur, pixelate.
- Crop with presets and exact fields.
- Background and padding.
- Non-destructive storage: originals plus JSON edits, rendered PNG in the library.

Done 2026-12-07.

## Phase 7: AI

- Copy for AI.
- `kappe-mcp` with all five tools.
- One-click setup for Claude Code and Claude Desktop in settings.

Done 2026-12-07.

## Phase 8: Precision tools

- [x] Colour picker loupe with colour readout in the capture overlay.
- [x] Colour picker tool with format options.
- [x] Measure between points and between elements.
- [x] Pin with opacity and click-through.
- [x] Grab text.
- [x] Snap to UI element in capture (built with fallback: no AX data means plain behaviour).

Done 2026-12-07.

## Phase 9: Smart redaction

- [x] Secret and personal data detectors.
- [x] Suggested blur boxes in the editor, accept all or one by one.

Done 2026-12-07.

## Phase 10: Apple Intelligence

- [x] Availability check and automatic activation.
- [x] Automatic names and descriptions, background backfill, file rename setting.
- [x] Ask your library.
- [x] Smarter redaction pass.
- [x] Click to cut out in the editor.
- [x] Copy with description.
- [x] Intelligence tab in settings (reads IntelligenceService).

Step 1 done 2026-12-07: service, automatic names and descriptions, Copy with description. S4 answered in code (04-decisions.md).
Step 2 done 2026-12-07: Ask your library.
Step 3 done 2026-12-07: Apple Intelligence redaction pass, cut out (edit schema 4; lifted to layers in schema 5, see After v1).

Done 2026-12-07.

## Phase 11: Text

- [x] Keep as text from Grab text and from any capture.
- [x] Note files, index and search.
- [x] Text view in the Library with the note editor.
- [x] Apple Intelligence clean-up pass (tables, lists, code, title).
- [x] Notes in the Kappe connector.

Step 1 done 2026-12-07: Text notes (files next to the image, index v6, folder sync for .md, Keep as text, Text view, list_notes and get_note). The notes hold the plain recognised text; the clean-up is step 2.
Step 2 done 2026-12-07: Apple Intelligence clean-up (after Keep as text, backfill, Clean Up action), with the word check.

Done 2026-12-07.

## Phase 12: Scrolling capture

- [x] Starts with the scrolling capture spike. Built only if it passes. Otherwise moved after v1.
- [x] Stitching engine with tests (offsets, sticky bands, repeated patterns, unchanged frames, 20,000 px limit).
- [x] Scrolling in the capture toolbar (key 4), the menu panel and ⌃⇧⌘4; the scrolling state of Scrolling.png.

Done 2026-12-07.

## Phase 13: Cleanup and polish

- [x] Auto cleanup to Trash, setting for days, starred kept.
- [x] Full settings pass, empty states, error states.
- [x] Performance pass against the targets in 02-architecture.md.

Step 1 done 2026-12-07: auto cleanup (KappeCore `AutoCleanup`, index v7 `notes.user_edited`), every setting wired (show in menu bar, click to cut out), empty and error states.

Step 2 done 2026-12-07: Click to cut out works on every Mac (Vision), manual Delete also moves the original and annotations to the Trash, performance pass with a hidden benchmark harness (`app/scripts/benchmark.sh`, results in 02-architecture.md "Performance results").

Step 3 done 2026-12-08: overlay under 100 ms (pre-made overlay windows per display, each display shown as its frame arrives), smooth Library scrolling (AppKit collection view, thumbnails decoded at tile size and loaded ahead). Results in 02-architecture.md "Performance results".

Done 2026-12-07.

## Phase 14: Release

- [x] GPL-3.0-or-later LICENSE, README, contributing guide, code of conduct, security policy, changelog and .gitignore (same set as Ununu).
- [x] Version 1.0.0, build 1.
- [x] Sparkle 2.10.1: feed https://kappe.pro/appcast.xml, daily checks after Sparkle's permission prompt, Settings › About › Check for updates; EdDSA key in the login keychain only, public key in project.yml; helpers signed with Kappe Development and Hardened Runtime.
- [x] DMG with an Open Anyway guide (the signing certificate was made in Phase 2, decision 17): `app/scripts/make-dmg.sh`, background from `app/scripts/make-dmg-background.swift`.
- [x] Appcast with EdDSA signatures: `app/scripts/make-appcast.sh` (not uploaded).
- [ ] Appcast and DMG on kappe.pro.
- [x] GitHub Releases on vissor-de/kappe.
- [x] Make the repository public.

Step 1 done 2026-12-08: release preparation, nothing published.

## After v1

- kappe.pro website (domain owned).
- [x] Cut out with layers (edit schema 5): Lift to layer, background Original, Blur or Colour, objects in front of or behind the subject, a Layers panel with show and hide and reordering, moving and resizing with a Colour background.

Step 1 done 2026-12-08: the lift model and renderer (`SubjectLift`, `LiftBackground`, `behindCount`, schema 5; a schema 4 `cutout` becomes a lift on background None).
Step 2 done 2026-12-08: the subject selected screen: the action bar next to the subject, the new Cut out inspector, Return lifts to a layer.
Step 3 done 2026-12-08: the Layers panel: rows, eyes, Put Subject Back, Background, Blur amount, Colour swatches.
Step 4 done 2026-12-08: moving and resizing with a Colour background, nudging, reordering by dragging, the panel scrolling as a whole, Delete puts the subject back.
- Anything moved out of v1 by the spikes.
