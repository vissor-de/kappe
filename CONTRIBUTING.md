# Contributing to Kappe

Thank you for helping. Kappe sees everything on people's screens and keeps every screenshot they take, so every change is held to one standard: it must never lose a capture, and never send or expose anything the user did not choose to share. This guide explains how to build and test, how the project is laid out, the principles a change must keep, and how releases are made.

Bugs and ideas go to [Issues](https://github.com/vissor-de/kappe/issues); changes come as [pull requests](https://github.com/vissor-de/kappe/pulls). To report a security problem, do not open an issue. See [SECURITY.md](SECURITY.md).

## Building and testing

You need macOS 14 or later, Xcode 27 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

### The app

Never edit `Kappe.xcodeproj` by hand: change `app/project.yml` and run `xcodegen generate` in `app` again. The project builds with Swift 6 and strict concurrency checking, and a change adds no warnings.

Kappe is signed with a stable, self-made certificate named "Kappe Development". macOS keeps the Screen Recording and Accessibility permissions for an app by its signature, so a stable certificate means you grant them once and keep them across rebuilds. Create yours once:

```sh
app/scripts/make-signing-cert.sh
```

The project signs with the identity named "Kappe Development", set in `app/Config/Signing.xcconfig`, so your own certificate of that name is used without changing anything:

```sh
cd app
xcodegen generate
xcodebuild -project Kappe.xcodeproj -scheme Kappe -configuration Debug -derivedDataPath build build
```

Or open the generated project, choose the Kappe scheme and press Run. The generated project is not committed.

To sign with another identity, create `app/Config/Local.xcconfig` (git-ignored) with one line, for example `CODE_SIGN_IDENTITY = <fingerprint>` when two certificates in your keychain share the name, or `CODE_SIGN_IDENTITY = -` to sign ad hoc (macOS then asks for the permissions again after every build). `Signing.xcconfig` includes it when it exists; run `xcodegen generate` after creating it. For `make-dmg.sh`, set `KAPPE_SIGN_IDENTITY` to the same identity.

### Tests

Each package under `app/Packages` has its own tests. Run them all from the repository root:

```sh
for package in app/Packages/*/; do
  (cd "$package" && swift test) || break
done
```

Tests never touch the real Library, the real `~/Pictures/Kappe`, the network, or the user's settings: they use temporary folders and their own settings suites. The Apple Intelligence model is mocked. A few tests use Vision text recognition on images they draw themselves; they run on any Mac.

### Performance benchmark

`app/scripts/benchmark.sh [label] [--idle] [--keep]` builds a Debug copy of Kappe with Release optimisation (the benchmark is compiled only into Debug builds; a Release build has no benchmark code and ignores its launch arguments) into `~/Library/Caches/kappe-build/bench`, then starts it against a synthetic library of 10,000 captures in a temporary folder and measures the overlay, capture, Library, search, Shelf, editor and text recognition. Its windows are transparent and click-through, it never takes focus or the clipboard, and it registers no shortcuts, so it runs next to your own Kappe. The overlay and capture parts need awake, unlocked displays. Results and how to read them are in [docs/02-architecture.md](docs/02-architecture.md) "Performance results". A change to capture, the Library or search reports its numbers before and after.

### Release builds

Releases are signed with the maintainers' "Kappe Development" certificate, the same one for every release, so people keep their permissions when they update. Contributors don't need it.

The maintainers make a release with:

```sh
app/scripts/make-dmg.sh
app/scripts/make-appcast.sh
```

`make-dmg.sh` generates the project, builds the Release configuration, checks the signature with `codesign --verify --deep --strict`, and writes `dist/Kappe-<version>.dmg` (not committed), with the version from `app/project.yml`. The window shows the background from `design/dmg/` with Kappe on the left and an Applications link on the right, and explains the one-time Open Anyway step. The disk image is signed with the same certificate, and the script prints its size and SHA-256 checksum. It uses [dmgbuild](https://github.com/dmgbuild/dmgbuild), which it installs into a private Python environment in `~/Library/Caches/kappe-build` the first time, so it never needs to control Finder.

`make-appcast.sh` runs Sparkle's `generate_appcast` on `dist/` and writes `dist/appcast.xml` with an EdDSA signature for every DMG. The private update signing key lives only in the maintainers' login keychain, never in the repository or any file; the matching public key is `SUPublicEDKey` in `app/project.yml`. Both files are then uploaded to kappe.pro and the DMG to GitHub Releases.

### Generated files

- After changing an icon, add it with `app/scripts/add-icon.sh NAME`. It converts the Tabler SVG to a template PDF in `Assets.xcassets/Icons`.
- `app/scripts/svg2pdf.swift` converts an SVG to a vector PDF with macOS's own renderer.

## Project structure

```
kappe/
  app/
    project.yml         XcodeGen spec (the Xcode project is generated, not committed)
    App/                SwiftUI and AppKit app target: menu bar, capture overlay, Shelf, Library,
                        editor, settings, onboarding
    MCP/kappe-mcp/      the Claude connector's command line target
    Packages/
      KappeCore/        paths, settings, file store, index (GRDB), auto cleanup
      KappeCapture/     ScreenCaptureKit, frozen frames, snapping, scrolling capture
      KappeVision/      text recognition, secret detection, foreground masks
      KappeEditor/      annotation model, renderer, export
      KappeShelf/       Shelf model, drag out, thumbnails, Trash
      KappeLibrary/     Library model, folder sync, search
      KappeTools/       colour picker, measure, pin, grab text
      KappeShortcuts/   Kappe's own shortcuts
      KappeAI/          Copy for AI, Claude setup
      KappeMCP/         the connector's tools
      KappeIntelligence/ Apple Intelligence features
    Config/             Signing.xcconfig (your own Local.xcconfig next to it, git-ignored)
    scripts/            signing certificate, icons, benchmark, DMG and appcast
  docs/                 product brief, architecture, build plan, decisions
  design/               design tokens, screens, app icon and DMG background
```

Names follow one convention. A `…Model` holds one area's state and logic (`LibraryModel`, `ShelfModel`). A `…Service` does one job in the background for the app (`CleanupService`, `CopyForAIService`). A `…Controller` owns a window or panel (`LibraryWindowController`, `MenuPanelController`). A `…Store` keeps something on disk (`CaptureStore`). Each file is named after the main type it holds.

The documents in `docs/` describe how each part works. Read [docs/02-architecture.md](docs/02-architecture.md) before changing storage, capture, the connector or anything that moves files.

## Principles

A change must keep all of these. If it cannot, open an issue first and explain why.

1. **Nothing gets lost.** Every capture is saved before anything else happens to it. Kappe never deletes a file for good: cleanup and Delete move files to the Trash, and an edit never changes the original.
2. **Your files stay yours.** Captures are plain PNG files and notes plain Markdown files in a normal folder. The index can always be rebuilt from the folder.
3. **Nothing leaves the Mac.** No analytics, no account, no server. The update check is the only network request, and it can be turned off. Text recognition, redaction and Apple Intelligence run on the Mac.
4. **The connector only reads.** `kappe-mcp` opens the index read-only, never writes and never uses the network, and it follows the "What Claude can read" switches on every call.
5. **No surprises on screen.** Kappe takes no focus, clipboard or shortcut the user did not ask for.
6. **Calm and exact.** Few controls, each one precise. Interface text is plain, and follows `design/tokens.md`.

## Versioning

- The app follows [semantic versioning](https://semver.org): MAJOR.MINOR.PATCH, set as `MARKETING_VERSION` in `app/project.yml`, with the build number in `CURRENT_PROJECT_VERSION`. Sparkle compares build numbers, so every release raises `CURRENT_PROJECT_VERSION`. The app reads both from its bundle and never hard-codes them.
- Every release gets a git tag `vX.Y.Z` and an entry in [CHANGELOG.md](CHANGELOG.md). Changes collect under the next version's entry, marked unreleased, until the release.

## Pull request checklist

- [ ] The change does one thing, and the description says why.
- [ ] Every package's tests pass, and the app builds with no warnings.
- [ ] Changes to storage, cleanup or the connector come with tests.
- [ ] Changes to capture, the Library or search report benchmark numbers before and after.
- [ ] Interface text is plain, precise English.
- [ ] No personal data, real screenshots, paths from your own Mac, secrets or build output in the diff. Sample data is invented.
- [ ] New files carry the SPDX header (`SPDX-License-Identifier: GPL-3.0-or-later`).

By contributing, you agree that your contribution is licensed under the GNU General Public License, version 3 or later, and you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
