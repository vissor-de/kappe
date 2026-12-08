# Kappe: Website Plan (kappe.pro)

## The problem with the current design

The product shots are drawn by hand. They hint at the app but never show it, so the site cannot carry what makes Kappe special: the moment a capture lands on the Shelf, names hidden with one click, a search that finds a word inside an image.

## The idea

Show the real app, never a drawing of it. Every product image on kappe.pro comes from Kappe itself, rendered from its real windows and views, filled with invented content. The site tells the story through a few real moments instead of feature lists.

## 1. Real visuals: a showcase export built into Kappe

A Debug-only showcase mode in the app (never in Release) that:

- Seeds an invented library: about 40 captures of fictional apps and sites (Fieldnote, Ledgerly, Fennick and others). Their screens are built as HTML pages in `site/showcase/sources/`, rendered to PNG, and imported as real captures with invented titles, notes, stars and recognised text.
- Renders the real app surfaces offscreen at 2x, light and dark, to `site/assets/shots/`: Shelf, menu panel, Library (grid, search, Ask, Text view), editor (main, redaction review before and after, crop, cutout), capture overlay (region, window, element snap, scrolling), tools (colour, measure, pin, grab text), Settings tabs, the Claude tab.
- Exports layers, not only flat images, for the animated moments: the frozen screen, the selection, the toast, the Shelf tile, the blur boxes, each as its own transparent PNG with its position in a JSON file.
- Runs again for every release, so the site always shows the current app.

Invented content only: no real brands, places or people.

## 2. Moments, not feature lists

Each section shows one real moment, animated from the real layers with CSS when it scrolls into view. Native scrolling only, no scroll hijacking, no smooth-scroll libraries. Animations respect "reduce motion" (they show the final state instead).

1. **Hero: the capture.** A MacBook with your wallpaper. A selection draws over a fictional page, the toast appears, the tile slides onto the Shelf and gets its automatic name with the sparkle. Headline and download next to it.
2. **Your library.** Type a word, the grid filters live to the captures that contain it, the match highlighted inside an image.
3. **Hide what's private.** The redaction review: names, an email and a key found, then one click and they blur. The moment that makes people say "wow".
4. **Ask your library.** A question, an answer, the captures it came from.
5. **Text.** A screenshot of a table becomes a clean note.
6. **Ready for Claude.** A real Claude answer reading a Kappe capture, as it really worked on 8 December.
7. **Precision.** Colour, measure, pin, snap to element, in a calm grid of real shots.
8. **Free, open, private.** Short facts with the real Pictures / Kappe folder.
9. **Download.** DMG, requirements, the Open Anyway step shown with a real System Settings shot.

Subpages stay (Features, Intelligence, Text, Claude, Open source, Changelog, FAQ, Download, 404) and use the same real shots. Light and dark, desktop and mobile.

## 3. Process

1. **Showcase export** (Claude Code, Debug build). Output reviewed by Visar as images.
2. **Design** on the Kappe design canvas with the real exported images and layers: home first, then subpages, desktop and mobile, light and dark. Visar approves.
3. **Build** the site as plain static HTML, CSS and a little JavaScript (no framework needed), using Geist and Tabler, from the approved design.
4. **Deploy** to Cloudflare Pages (free, static, no home server needed), domain kappe.pro through Cloudflare DNS. Also serves `/appcast.xml` and `/download/Kappe-<version>.dmg` so Sparkle updates work from 1.0.1 on.

## 4. Open items for Visar

- Legal pages: the footer links to Vissor's existing pages, Legal notice https://vissor.de/legal-notice (DE: https://vissor.de/de/impressum) and Privacy https://vissor.de/privacy. kappe.pro has no own Impressum. The Vissor privacy page must mention kappe.pro and its hosting (Cloudflare Pages, no cookies, no analytics); check that before launch.
- Approve the moments above, or change their order before the design starts.
