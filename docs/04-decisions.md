# Kappe: Decisions

## Locked

| # | Decision | Date |
| --- | --- | --- |
| 1 | Name is Kappe. Domain kappe.pro. | 2026-12-07 |
| 2 | Screenshots only. No screen recording, GIF or video. | 2026-12-07 |
| 3 | Free and open source. No server, no accounts, no paid tier, no telemetry. | 2026-12-07 |
| 4 | For everyone who takes many screenshots: designers, engineers, IT, support, product. | 2026-12-07 |
| 5 | Captures never land on the Desktop. One library of plain PNG files, also copied to the clipboard, also shown on the Shelf. | 2026-12-07 |
| 6 | The Shelf is a core feature: recent captures at the screen edge, drag out anywhere. | 2026-12-07 |
| 7 | Library with on-device text search, stars and notes. | 2026-12-07 |
| 8 | Local Claude connector (MCP) is in v1. | 2026-12-07 |
| 9 | Auto cleanup on by default: unstarred captures older than 30 days go to the Trash. Adjustable, can be turned off. | 2026-12-07 |
| 10 | Kappe never writes `com.apple.symbolichotkeys`. Onboarding guides the user to switch off the native screenshot shortcuts once in System Settings › Keyboard › Keyboard Shortcuts › Screenshots (button opens the pane), then Kappe registers ⌘⇧3/4/5 as its own shortcuts. Native shortcuts do not come back when Kappe is not running. No restore LaunchAgent. (Spike S1.) | 2026-12-07 |
| 11 | Native Swift app, not sandboxed, distributed outside the Mac App Store as a DMG from kappe.pro and GitHub Releases. | 2026-12-07 |
| 12 | Website at kappe.pro comes after the app works. | 2026-12-07 |
| 13 | Brand, app icon, typeface, colours and tokens are supplied by Visar. | 2026-12-07 |
| 14 | Published by Vissor. | 2026-12-07 |
| 15 | Licence GPL-3.0-or-later, same as Ununu. | 2026-12-07 |
| 16 | Repository in the vissor-de GitHub organisation, made public once v1 is ready. | 2026-12-07 |
| 17 | No paid Apple Developer account. Stable self-made signing certificate, not notarized, users confirm Open Anyway once. Certificate created in Phase 2, used for all builds ("Kappe Development", made by app/scripts/make-signing-cert.sh, Hardened Runtime on). | 2026-12-07 |
| 18 | Minimum macOS 14. | 2026-12-07 |
| 19 | Design comes before UI code: app icon, then foundation, then screens. | 2026-12-07 |
| 20 | Apple Intelligence features are in v1: automatic names, ask your library, smarter redaction, click to cut out, copy with description. | 2026-12-07 |
| 21 | Apple Intelligence turns on by itself whenever the Mac supports it, and stays hidden otherwise. Nothing leaves the Mac. | 2026-12-07 |
| 22 | Symbol is a ring with a dot. Glow (Blush, Peach, Sun) is used only for the symbol, the app icon and the capture frame. Controls are solid neutrals. Typeface Geist. | 2026-12-07 |
| 23 | The menu bar icon is single-colour so macOS can tint it. | 2026-12-07 |
| 24 | Text is part of Kappe: captures can be kept as Markdown notes, cleaned up by Apple Intelligence where available. Not a full notes app. | 2026-12-07 |



## Open

| # | Question |
| --- | --- |
| O1 | Final name for the Text feature in the app. |
| O2 | Building in v1 (Phase 11), name still open. |

## To be settled by spikes (Phase 0)

| # | Question |
| --- | --- |
| S1 | **Resolved 2026-12-07.** Disabling applied without logout on macOS 27.0.1, restoring did not. Fallback chosen, see decision 10. |
| S2 | How reliable is element snapping across common apps? **Postponed 2026-12-07:** tested at the start of Phase 8. **Built in Phase 8 with fallback: no AX data means plain behaviour.** |
| S3 | Is scrolling capture good enough for v1? **Resolved 2026-12-07: yes, built in Phase 12.** The stitching engine (`KappeCapture/Scrolling/ScrollStitcher`) passed every synthetic case with exact height and pixels (largest channel difference ≤ 1), on repeated runs: offsets of 1 to 600 rows in small, single-pixel, large (230–250 rows, 50–70 rows of overlap) and mixed steps; a sticky header and footer, header only, footer only, and sticky bands with large offsets (each included once); a repeated stripe pattern, also under a header (not matched to the wrong stripe); frames without change (skipped); scrolling back up (adds nothing); a frame from another page, one without overlap and one of another size (rejected, the next good frame still matches); the 20,000 px limit (stops, `reachedLimit`); seam positions; a 1000 × 700 px page at Retina width over 40 moves (about 6,000 rows). Vision's translational registration alone missed large offsets on pages with repeated text lines, so its offset is one candidate next to row-hash votes over 8-row windows; every candidate must pass a row-difference check over the whole overlap (at most 2 % of rows differ, mean difference ≤ 2 of 255) and a frame failing it is rejected while the reference stays. About 50 ms per 1000 × 700 frame in a release build, inside the 125 ms frame interval. Not done: no auto-scroll (Scrolling.png has none); scrolling back up and new content above the start are not added. |
| S4 | Does the on-device model read images on an M1 with macOS 27, and how fast? **Resolved 2026-12-07 (in code):** yes, macOS 27.0 FoundationModels takes images: `Attachment<ImageAttachmentContent>(cgImage)` is `PromptRepresentable` and `SystemLanguageModel.capabilities` has `.vision` (and `.guidedGeneration`). The namer sends the image (768 px long edge) when `.vision` is reported, otherwise text only; same output either way. Speed not measured yet: the test Mac (M3 Pro, macOS 27.0.1) reports `modelNotReady`, so no generation could run. Each naming logs its time (`pro.kappe.Kappe`, category `intelligence`). No M1 was available. |
