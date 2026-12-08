# Kappe design tokens

Source of truth: `tokens.json`. The visual design lives on the Kappe design canvas: https://claude.ai/artifact/GcXV6YeCzx6tDrEoo7v4SG (Foundation page and App page).

## Rules

- Typeface: Geist only (Google Fonts). No Geist Mono.
- Icons: Tabler outline, 16 px, stroke 1.75.
- Glow (Blush, Peach, Sun) appears only in the symbol, the app icon and the capture selection frame. Never on buttons, toggles, cards or backgrounds.
- Dark mode uses lifted macOS greys, never near-black backgrounds.
- Controls are solid neutrals. Primary button: Ink with white text in light, warm white with Ink text in dark.
- Apple Intelligence features are marked with the Tabler `sparkles` icon. Sparkles is used for nothing else.
- Menu bar icon is a single-colour template image so macOS tints it.
- No drop shadows, no coloured accent stripes, no tracked uppercase labels.
- Filled items never touch: keep a gap between stacked rows and cards.
- Same outer margin on every window edge. Text on cards keeps full card padding.
- Nested boxes: equal inset on the edges they hug, radius = outer radius minus inset.
- No line under the last row of a bordered list.
- Every window has a minimum size (see `window` in tokens.json).
- Mock and sample data is always invented. Never real companies, people, products or addresses.

## Colour

| Token | Key | Light | Dark |
| --- | --- | --- | --- |
| Window | `win` | #FFFFFF | #1F1F21 |
| Background | `bg` | #FAF8F7 | #262628 |
| Surface | `s1` | #F4F1F0 | #2C2C2E |
| Surface 2 | `s2` | #ECE8E7 | #3A3A3C |
| Line | `line` | #E6E1DF | #3A3A3C |
| Ink | `ink` | #0B0B0B | #F5F5F7 |
| Ink 2 | `ink2` | #5E595C | #AEAEB2 |
| Ink 3 | `ink3` | #736E71 | #8E8E93 |
| Primary (solid) | `acc` | #0B0B0B | #F5F5F7 |
| On primary | `accInk` | #FFFFFF | #1C1C1E |
| Selection ring | `ring` | #0B0B0B | #F2C1DD |
| Hover | `hov` | #F1EEED | #323234 |
| Danger | `danger` | #D93A3F | #FF6961 |

Glow: top #FCF5F8, Blush #F2C1DD, Peach #F6C4AE, Sun #FCCB45, base #F3C7CF. Spread as four soft radial lights over the base (see `glowCSS`). The capture frame uses a conic sweep (see `captureFrameCSS`).

Annotation colours (editor): Rose #F43F72 (default), Sun #FCCB45, Blue #3B82F6, Green #22C55E, Ink #0B0B0B, White #FFFFFF.

## Type

| Style | Size / line | Weight |
| --- | --- | --- |
| Display | 28 / 34 | Semibold |
| Title | 20 / 26 | Semibold |
| Headline | 15 / 20 | Semibold |
| Body | 13 / 18 | Regular |
| Callout | 12 / 16 | Medium |
| Caption | 11 / 14 | Medium |
| Micro | 10.5 / 14 | Regular |

## Space and radius

Spacing on a 4 px base: 4, 8, 12, 16, 20, 24, 32, 48.

Radius: segments 6, controls 8, thumbnails 10, cards and windows 12, panels and the Shelf 16. App icon body 185 on the 1024 grid.

## Symbol and app icon

Files in `app-icon/`:

- `kappe-app-icon.svg`: 1024 macOS icon, body 824 inset 100, radius 185, near-black body, glow symbol at 680 (scale 3.4) with the centre of its ring at the centre of the body; the dot is ignored for positioning.
- `kappe-app-icon-1024.png`: rendered from the SVG with `app/scripts/make-app-icon.swift`, which also renders every size of the app's AppIcon set.
- `kappe-symbol-glow.svg`, `kappe-symbol-ink.svg`, `kappe-symbol-white.svg`: the ring and dot.
- `kappe-menubar-template.svg`: single-colour menu bar template, 18 pt.
