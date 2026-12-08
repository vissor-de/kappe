# Changelog

All notable changes to Kappe are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Kappe uses [semantic versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Cut out: Lift to layer. A selected subject becomes its own layer that you can move and resize, with objects in front of or behind it.
- Background options for a lifted subject: Original, Blur with an amount, or Colour (None, White, Sand, Blush, Ink).
- A Layers panel with show and hide for every layer, and reordering by dragging.

### Changed

- The Cut out panel: the action bar sits next to the subject, and the buttons no longer run off the panel's edge.
- The app icon: the ring now sits exactly in the centre.

## [1.0.0] - 2026-12-08

The first version.

### Added

- A menu bar app. Every capture is saved as a PNG in one folder (`~/Pictures/Kappe` by default), copied to the clipboard and shown on the Shelf. Never on the Desktop.
- Capture modes: region, window, full screen (with several displays, of the display you click), scrolling capture, repeat last region, and a timer of 3, 5 or 10 seconds.
- A capture overlay that opens in under 100 ms, with live width and height and arrow key nudging (1 pt, 10 pt with Shift).
- Window capture with a clean background and padding, or a transparent background with the window's real corners.
- Snap to UI elements with ⌘, using Accessibility. Without Accessibility permission, everything else works.
- Shortcuts: every action has its own shortcut you can change. Onboarding helps switch off the macOS screenshot shortcuts once, so ⇧⌘3, ⇧⌘4 and ⇧⌘5 open Kappe.
- The Shelf: recent captures at the edge of the screen, dragged out one at a time or several together, with quick actions to copy, copy for AI, edit, pin, star or delete, and Show in Finder on right-click. It can be hidden, collapsed to a handle, or hidden after a set time.
- The Library: every capture grouped by day, filtered by app, with stars, notes, a large preview, keyboard navigation and Quick Look. Smooth scrolling with 10,000 captures.
- Search by the text inside images, recognised on the Mac. Stars and notes are kept on the files themselves, and the Library follows changes made to the folder in Finder.
- The editor: arrow, line, rectangle, ellipse, text, highlighter, numbered steps, blur and pixelate, crop with presets and exact fields, background and padding. Edits never change the original and can be opened again. A capture changed in another app after editing is never overwritten: Kappe starts fresh from the new version.
- Smart redaction: email addresses, phone numbers, API keys, tokens and similar secrets are found and covered in one click.
- Precision tools: pick colour (HEX, RGB, HSL, SwiftUI, CSS), measure between points or UI elements, pin a capture above all windows with opacity (⌘↑ and ⌘↓ in 10 % steps) and click-through, and grab text.
- Text notes: keep the text of a screenshot as a plain Markdown file next to its image, searchable and editable in the Library.
- Copy for AI: a copy sized to what AI models read (long edge at most 1568 px by default; 1092 or 2048 px in Settings).
- The Kappe connector for Claude Code and the Claude app, set up in one click from Settings. It only reads, runs on the Mac, and follows the "What Claude can read" switches.
- Apple Intelligence, on by itself on Macs that support it and hidden on others: automatic names (also used in file names), Ask your library, smarter redaction, copy with description, and notes cleaned up with their lists, tables and code.
- Click to cut out in the editor, with Vision, on every Mac.
- Auto cleanup: captures you did not star move to the Trash after 30 days (7, 30 or 90, or off). Kappe never deletes anything for good, and waits for another launch when the Mac's date looks wrong or a run would take more than half of your captures.
- Updates with Sparkle: a daily check of kappe.pro after you allow it, and Check for updates in Settings, About. Updates are verified with Kappe's own update key.
- Light and dark appearance, Geist type and Tabler icons.
- VoiceOver actions on Shelf tiles and on Library tiles and rows, keys for the Shelf once it has focus, and menus with shortcuts while the Library is open (Keep as Text ⌃⌘T, Add to Shelf ⌃⌘S).
- Runs on macOS 14 or later; the Apple Intelligence features need macOS 27. Free software under GPL-3.0-or-later.
- No account, no analytics. The update check is the only network request.

[Unreleased]: https://github.com/vissor-de/kappe/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/vissor-de/kappe/releases/tag/v1.0.0
