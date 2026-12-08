# Kappe

A free, open-source macOS app for screenshots. Screenshots only, no screen recording, no server, no accounts, no payments.

Domain: kappe.pro (website comes later). Published by Vissor. Free software under GPL-3.0-or-later. Repository: github.com/vissor-de/kappe, made public once v1 is ready.

Folders: `docs/` holds these documents, `design/` holds the app icon, design tokens and screen designs.

## Documents

| File | What it covers |
| --- | --- |
| 01-product-brief.md | The product: problem, principles, the full experience, v1 scope, defaults, what is out |
| 02-architecture.md | How it is built: stack, app shape, storage, every subsystem, permissions, distribution |
| 03-build-plan.md | Build order in phases, each phase small enough for focused Claude Code prompts |
| 04-decisions.md | Every locked decision and every open question, in one place |

Claude Code reads these files during development. When a decision changes, the change goes into these files first, then into code.
