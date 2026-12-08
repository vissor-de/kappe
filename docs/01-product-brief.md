# Kappe: Product Brief

## In one line

Kappe makes sure you never lose a screenshot, and that any screenshot reaches where it needs to go in one move.

## The problem

Taking a screenshot on a Mac is easy. Everything after it is broken.

- Files land on the Desktop, pile up, and get named "Screenshot 2026-12-07 at 11.05.32".
- Finding the one you took yesterday means scrolling through hundreds of thumbnails.
- Getting a screenshot into Claude, Slack, Figma or a ticket means hunting for the file, dragging, then cleaning up.
- The native editor is thin. Third-party apps either pile on features until they feel like a toolbox, or look rough.
- Nobody treats AI tools as a real destination, even though that is now where a large share of screenshots go.

## What Kappe is

A menu bar app that owns the whole life of a screenshot: capture, hold, find, edit, hand off, and clean up.

Capture itself is a commodity. Kappe is about everything that happens after the shot.

## Who it is for

Everyone who takes a lot of screenshots: designers, engineers, IT and support people, product people, writers. Designers and engineers set the quality bar, because they notice precision first.

## Principles

1. **Nothing gets lost.** Every capture goes to one place, every time.
2. **One move to anywhere.** Clipboard, drag, or AI, with no Finder trip.
3. **Your files stay yours.** Plain PNG files in a normal folder. No database lock-in, no cloud, no account.
4. **Calm over clutter.** Few controls, each one exact. Power is there when you reach for it, out of the way when you don't.
5. **Precision.** Pixel-accurate capture, snapping, measuring and colour reading, built for people who notice 1px.
6. **Private by design.** Everything runs on the Mac: text recognition, redaction, AI connector. Kappe never talks to a server of its own.
7. **Free and open source.** GPL-3.0-or-later, published by Vissor. No paid tier, no upsell, no telemetry.

## The experience

### 1. Capture

Triggered by shortcut or the menu bar icon.

- **Region:** drag a rectangle. Arrow keys nudge the selection by 1px, Shift plus arrow by 10px. Width and height shown live.
- **Snap to window:** hover a window, it highlights, click to capture it. Optional clean background and padding around the window, or a transparent background with the window's real corners.
- **Snap to UI element:** hold a modifier while hovering to snap to buttons, panels, sidebars and other elements of the app under the cursor.
- **Full screen:** current display, or all displays.
- **Repeat last region:** one shortcut captures exactly the same rectangle again. Ideal for before/after shots.
- **Timer:** 3, 5 or 10 seconds, for menus and hover states.
- **Scrolling capture:** capture a long page or list by scrolling, stitched into one image.

Every capture, in every mode:

- is saved to the Kappe library as a PNG,
- is copied to the clipboard,
- appears on the Shelf.

Never on the Desktop.

### 2. The Shelf

A small, quiet stack of recent captures at the edge of the screen.

- Drag any capture straight into Claude, Slack, Figma, Mail, a browser upload field or a ticket.
- Hover a capture for quick actions: copy, copy for AI, edit, pin, star, reveal in library, delete.
- Captures stay on the Shelf until you clear them, so you can keep working and drag them out later.
- Select several and drag them out together.
- The Shelf can be hidden, collapsed to a thin handle, or set to auto-hide after a set time.

### 3. The Library

One window that holds every capture.

- Grouped by day, and filterable by the app it was taken in (Figma, Safari, Xcode and so on).
- **Search by text inside the image**, using on-device text recognition. Type "error 500", "invoice" or a person's name and find the shot.
- Star the keepers. Add a short note to any capture.
- Large preview, keyboard navigation, quick look with Space.
- Everything is a real PNG file in a normal folder you can open in Finder.

### 4. Auto cleanup

- Unstarred captures older than 30 days move to the macOS Trash automatically. Starred ones are kept forever.
- The 30 days can be changed, or cleanup turned off.
- Nothing is ever permanently deleted by Kappe. It only moves files to the Trash, so anything can be restored.

### 5. Built for AI

- **Copy for AI:** copies a version sized to what AI models actually read (long edge at most 1568px). Same visual result for the model, fewer tokens, faster upload.
- **Kappe connector for Claude:** a local connector (MCP) that lets Claude Code and the Claude app read your Kappe library directly. Examples:
  - "Look at my last 3 screenshots"
  - "Find the screenshot with the stack trace from this morning"
  - "Compare the two screenshots I starred today"
- The connector runs only on the Mac and only reads. One click in Kappe's settings sets it up for Claude Code and Claude Desktop.

### 6. Editor

Opens instantly from the Shelf or the Library. Fast, not a design tool.

- Arrow, line, rectangle, ellipse, text, highlighter, numbered steps, blur and pixelate.
- Crop, with aspect presets and pixel-exact fields.
- Background and padding for presentation shots.
- **Smart redaction:** Kappe detects emails, phone numbers, API keys, tokens and similar secrets, and offers to cover them in one click.
- **Cut out with layers:** a subject found with Click to cut out becomes its own layer. Behind it goes the screenshot as it was, the screenshot blurred by an amount, or a colour (None, White, Sand, Blush, Ink). Objects can sit in front of the subject or behind it. With a Colour background the subject can be moved and resized; with Original or Blur it stays in place, because the screenshot behind it still shows the subject there and Kappe cannot fill the hole it would leave. A Layers panel shows and hides every layer and reorders objects by dragging.
- Edits are non-destructive: the original is kept, so any edit can be reopened and changed later.

### 7. Precision tools

Available from the menu bar and by shortcut, without taking a screenshot first.

- **Colour picker:** pick any pixel on screen, copy as HEX, RGB, HSL or a SwiftUI/CSS value.
- **Measure:** measure the distance between two points, or the spacing between UI elements, with snapping to edges.
- **Pin:** float any capture on top of all windows as a reference, with adjustable opacity. Click-through mode so it can sit over your work.
- **Grab text:** select any area on screen and copy the text in it (on-device text recognition).

### 8. Apple Intelligence

Kappe uses Apple's on-device model wherever the Mac supports it. There is nothing to set up and nothing to buy: when a Mac has Apple Intelligence, these features turn on by themselves. On every other Mac they are hidden, and the rest of Kappe works exactly the same. Everything runs on the Mac. Nothing is sent anywhere.

When it turns on: Apple silicon (M1 or later), Apple Intelligence switched on in System Settings, and macOS 27 or later (image understanding arrived in macOS 27). If a user turns Apple Intelligence on later, or updates macOS later, Kappe notices and activates the features on its own.

- **Automatic names:** every capture gets a real title ("Checkout flow, step 3") instead of a timestamp. The title is shown everywhere and, by default, used in the file name.
- **Ask your library:** search in plain words ("the error from the billing page last week") on top of the normal text search.
- **Smarter redaction:** finds names, addresses and customer data that pattern matching misses, added to the redaction suggestions.
- **Click to cut out:** click an element in a screenshot (a button, a card, a photo) and Kappe finds the subject. Copy it or save it as its own capture on a transparent background, or lift it to its own layer in the editor (see Editor).
- **Copy with description:** copies the image together with a short description, for tickets, alt text and AI chats.

How it shows in the design: every Apple Intelligence feature carries the sparkles icon. Settings has an Intelligence tab that shows the status ("Ready on this Mac" or "Turns on by itself when this Mac has Apple Intelligence") and one switch per feature.

### 9. Text

Many screenshots are really text locked in a picture: an error, a receipt, a slide, a table in a video call. Text keeps that text instead of copying it once and forgetting it.

- **Keep as text:** a button on the Grab text result and on every capture. Kappe saves the text as a note, with the screenshot attached as its source.
- **Cleaned up by Apple Intelligence:** lists stay lists, tables become real tables, code keeps its formatting, links work, and the note gets a short title. Without Apple Intelligence the note holds the plain recognised text.
- **Text in the Library:** its own place in the sidebar, next to captures. Searchable together with everything else, editable as simple text.
- **Your files:** every note is a plain Markdown file stored next to its image.
- **Claude can read notes** through the Kappe connector.
- Out of scope: folders, rich formatting, sync, collaboration. Kappe does not try to be a notes app.

Working name in the app: Text (final name to be confirmed by Visar).

## Shortcuts

- By default Kappe takes over the macOS screenshot shortcuts (⌘⇧3, ⌘⇧4, ⌘⇧5), so existing muscle memory just works.
- The native shortcuts stay off once switched off; they can be switched back on in System Settings at any time.
- Takeover is offered during first launch.
- Every action has its own customisable shortcut.

## Defaults

| Setting | Default |
| --- | --- |
| Save location | ~/Pictures/Kappe |
| Format | PNG |
| Copy to clipboard after capture | On |
| Show on Shelf after capture | On |
| Take over macOS shortcuts | Offered on first launch |
| Auto cleanup of unstarred captures | On, 30 days, to Trash |
| Text recognition for search | On, on-device |
| Copy for AI max long edge | 1568px |
| Kappe connector for Claude | Off until set up in one click |
| Launch at login | Offered on first launch |
| Apple Intelligence features | On by themselves when the Mac supports them |
| Use automatic names in file names | On |

## Out of scope

- Screen recording, GIFs and video. Kappe is screenshots only.
- Cloud upload, share links, accounts, sync, servers of any kind.
- Paid tiers, licences, telemetry, analytics.
- Windows, Linux, iOS.
- A full design tool. The editor stays fast and focused.

## Brand

Name: Kappe. Domain: kappe.pro.

Brand, symbol, typeface, colours and tokens are set by Visar and recorded in `design/tokens.md` and `design/tokens.json`. The symbol is a ring with a dot; the app icon and symbol files are in `design/app-icon/`. Every screen, in light and dark, is on the Kappe design canvas linked in `design/README.md`.

UI rules (also in `design/tokens.md`):

- Tabler icons first.
- No drop shadows in Kappe's own UI elements (system window chrome excepted).
- No tracked uppercase labels.
- Filled items (list rows, cards, sidebar items) never touch each other; selected and hovered items always have a gap.
- Same outer margin on every edge of a window; nothing tight against a window edge.
- Text on a card always keeps the card's full padding.
- Nested boxes keep equal distance to the edges they hug, and their corner radius is the outer radius minus that distance.
- Every window has a sensible minimum size so layouts never squash or clip.
- No inner scroll containers that clip content at their edge.
- Sample and mock data is always invented. Never real companies, people, products or addresses.

## Website

kappe.pro, built later, after the app works. It should show the product in a striking, editorial way. Planned separately.
