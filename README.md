# Kappe

[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue.svg)](LICENSE)

Kappe is a free, open source Mac app for screenshots. It makes sure you never lose one, and that any screenshot reaches where it needs to go in one move: the clipboard, a drag into another app, or Claude.

Taking a screenshot on a Mac is easy. Everything after it is the hard part: files pile up on the Desktop with names like "Screenshot 2026-12-07 at 11.05.32", the one from yesterday is hard to find, and getting it into a chat, a design file or a ticket means a trip through Finder. Kappe lives in the menu bar and takes care of the whole life of a screenshot: capture, hold, find, edit, hand off and clean up.

## What it does

### Capture

- **Region**, with a plain crosshair. Arrow keys move the selection by 1 pt, Shift and an arrow key by 10 pt. Width and height show while you drag. Pixel colours and coordinates are in Pick colour.
- **Window**, with a clean background and padding, or a transparent background with the window's real corners.
- **Snap to UI elements**: hold ⌘ to snap to buttons, panels and sidebars of the app under the pointer.
- **Full screen**: with several displays, click the one to capture.
- **Scrolling capture**: scroll a long page or list and Kappe stitches it into one image.
- **Repeat last region** and a **timer** of 3, 5 or 10 seconds.
- ⇧⌘3, ⇧⌘4 and ⇧⌘5 can open Kappe instead of the macOS screenshot tool, and every action has its own shortcut you can change.

Every capture is saved as a PNG in one folder (`~/Pictures/Kappe` by default), copied to the clipboard and shown on the Shelf. Never on the Desktop.

### The Shelf

A small stack of recent captures at the edge of the screen. Drag any capture, or several at once, straight into Claude, Slack, Figma, Mail, a browser or a ticket. Hover a capture to copy it, copy it for AI, edit, pin, star or delete it, or right-click to show it in Finder. The Shelf can be hidden, collapsed to a thin handle or hidden after a set time.

### The Library

One window with every capture, grouped by day and filtered by the app it was taken in.

- **Search by the text inside the image**, read on your Mac. Type "error 500", "invoice" or a name and find the shot.
- Star the keepers and add a short note.
- Large preview, keyboard navigation and Quick Look with Space.
- Every capture stays a plain PNG file in a normal folder you can open in Finder.

### Editor

Arrow, line, rectangle, ellipse, text, highlighter, numbered steps, blur and pixelate. Crop with aspect presets and exact pixel fields. Background and padding for presentation shots. Edits never change the original, so you can open an edit later and change it.

**Smart redaction** finds email addresses, phone numbers, API keys, tokens and similar secrets and covers them in one click.

### Precision tools

From the menu bar or by shortcut, without taking a screenshot first:

- **Pick colour**: any pixel on screen, copied as HEX, RGB, HSL, SwiftUI or CSS.
- **Measure**: between two points, or the spacing between UI elements, snapping to edges.
- **Pin**: float a capture above all windows as a reference, with adjustable opacity and a click-through mode.
- **Grab text**: select an area and copy the text in it.

### Text

Keep the text of a screenshot as a note: from Grab text or from any capture. A note is a plain Markdown file next to its image, searchable together with your captures and editable in the Library.

### Built for AI

- **Copy for AI** copies a version sized to what AI models actually read (long edge at most 1568 px by default, 1092 or 2048 px in Settings › Claude): the same result for the model, fewer tokens, faster upload.
- **The Kappe connector** lets Claude Code and the Claude app read your Library. Ask "look at my last 3 screenshots" or "find the screenshot with the stack trace from this morning". See [Connect Claude](#connect-claude).

### Apple Intelligence

On a Mac with Apple Intelligence, these turn on by themselves. On every other Mac they stay hidden and the rest of Kappe works the same. Everything runs on your Mac.

- **Automatic names**: every capture gets a real title, such as "Checkout flow, step 3", also used in the file name.
- **Ask your library**: search in plain words, such as "the error from the billing page last week".
- **Smarter redaction**: also finds names, addresses and other personal details.
- **Copy with description**: copies the image together with a short description.
- **Clean up notes**: text notes keep their lists, tables and code, and get a short title.

**Click to cut out** uses Apple's Vision framework rather than Apple Intelligence, so it works on every Mac: click an element in a screenshot and Kappe isolates it on a transparent background.

### Auto cleanup

Captures you did not star move to the macOS Trash after 30 days. You can change the days or turn cleanup off. Kappe never deletes anything for good: it only moves files to the Trash, so you can put anything back.

## Requirements

- macOS 14 or later.
- The Apple Intelligence features need macOS 27 or later, a Mac with Apple silicon, and Apple Intelligence turned on in System Settings. Kappe notices when that changes and turns them on by itself.
- Screen Recording permission, which macOS needs for any screen capture. Accessibility permission is optional: it lets Kappe snap to and measure UI elements.

## Install

Download the latest `Kappe-<version>.dmg` from [kappe.pro](https://kappe.pro) or from [GitHub Releases](https://github.com/vissor-de/kappe/releases). [CHANGELOG.md](CHANGELOG.md) lists what each version changes.

1. Open the DMG and drag Kappe to the Applications folder.
2. Open Kappe from Applications.

Kappe is signed, but not notarized by Apple, because that needs a paid Apple account. So the first time you open it, macOS blocks it once:

1. macOS says it could not verify Kappe. Click **Done**.
2. Open **System Settings › Privacy & Security**.
3. Scroll down to the message about Kappe and click **Open Anyway**.
4. Confirm with your password or Touch ID, then click **Open**.

After that, Kappe opens normally, and updates do not ask again. Every release is signed with the same certificate, so the permissions you grant stay in place when you update.

### Updates

Kappe checks for updates once a day. On its second launch it asks whether it may check automatically; you can say no. You can always check by hand in **Settings › About › Check for updates**. Updates are signed, and Kappe only installs an update whose signature matches the key built into the app.

To turn automatic checks off later, run:

```sh
defaults write pro.kappe.Kappe SUEnableAutomaticChecks -bool false
```

## Connect Claude

Kappe comes with a small connector, `kappe-mcp`, inside the app. Claude starts it when it needs it. It only reads your Library, never changes it, and does not use the network.

1. Open Kappe's **Settings › Claude**.
2. Click **Connect** next to Claude Code, the Claude app, or both.
   - **Claude Code**: Kappe runs `claude mcp add` for you. Without the `claude` command line tool, Kappe copies the command so you can paste it in Terminal.
   - **Claude app**: Kappe shows the exact entry it will add to the Claude app's settings file, keeps a backup of the file, then adds it. Restart the Claude app afterwards.
3. Under **What Claude can read**, choose whether Claude may read recent captures, search the text in captures, and read starred captures.

To set it up by hand for Claude Code:

```sh
claude mcp add --scope user kappe -- /Applications/Kappe.app/Contents/MacOS/kappe-mcp
```

If you move Kappe, open Settings › Claude and click **Update**.

## Privacy

Your screenshots never leave your Mac unless you send them somewhere yourself. Text recognition, redaction, Apple Intelligence and the Claude connector all run on your Mac. There is no account, no analytics and no server of Kappe's own.

The only network request Kappe makes is the update check: it downloads one small file, `https://kappe.pro/appcast.xml`, and an update when you choose to install one. It sends nothing about you or your Mac beyond what any download sends, such as Kappe's version. You can turn the check off (see [Updates](#updates)).

## Build from source

You need macOS 14 or later, Xcode 27 or later (the Apple Intelligence features use the macOS 27 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/vissor-de/kappe.git
cd kappe
brew install xcodegen
app/scripts/make-signing-cert.sh
cd app
xcodegen generate
xcodebuild -project Kappe.xcodeproj -scheme Kappe -configuration Release -derivedDataPath build build
```

`make-signing-cert.sh` creates a code signing certificate named "Kappe Development" in your login keychain, once. macOS keeps the Screen Recording permission for an app by its signature, so a stable certificate means you grant it once and keep it across rebuilds. macOS may ask for your keychain password while the script runs. The project signs with that name (`app/Config/Signing.xcconfig`); to use another identity, put `CODE_SIGN_IDENTITY = …` in `app/Config/Local.xcconfig`, which git ignores (see [CONTRIBUTING.md](CONTRIBUTING.md)).

The app is in `app/build/Build/Products/Release/Kappe.app`. You can also open `Kappe.xcodeproj`, choose the Kappe scheme and press Run. The Xcode project is generated from `app/project.yml` and is not part of the repository. [CONTRIBUTING.md](CONTRIBUTING.md) explains the tests and the release scripts.

## Problems and ideas

Report a bug or suggest an idea in [Issues](https://github.com/vissor-de/kappe/issues). A security problem goes through [SECURITY.md](SECURITY.md), never a public issue.

## Licence and trademarks

Kappe is free software under the GNU General Public License, version 3 or later (GPL-3.0-or-later). See [LICENSE](LICENSE).

Bundled third-party material keeps its own licence: the Geist font (SIL Open Font License 1.1), Tabler Icons (MIT), GRDB (MIT) and Sparkle (MIT and others). Kappe's Settings › About shows each licence in full.

Claude is a trademark of Anthropic. Other product names are trademarks of their owners. Kappe uses them only to name the apps it works with, is not affiliated with any of them, and the GPL does not cover them.

Kappe is made by Vissor.
