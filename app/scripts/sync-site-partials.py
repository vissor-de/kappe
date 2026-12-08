#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Vissor

"""Copies the shared parts of kappe.pro (header, footer, call to action) into every page.

    app/scripts/sync-site-partials.py

site/partials/header.html, footer.html and cta.html are the originals. Each page in site/ holds a copy between
<!-- partial:header --> and <!-- /partial:header --> (and the same for footer and, where a page has one, the
"Take your first screenshot" cta); this script replaces those copies and marks the page's own nav link with
aria-current="page". The site itself has no build step:
the pages in site/ are what Cloudflare Pages serves.
"""

import pathlib
import re
import sys

SITE = pathlib.Path(__file__).resolve().parents[2] / "site"
PARTIALS = ("header", "footer", "cta")
REQUIRED = ("header", "footer")


def page_path(page: pathlib.Path) -> str:
    """The URL a page's links use: index.html is "/", features/index.html is "/features/".

    Pages live in folders and every internal link ends in a slash, so Cloudflare Pages serves them without a redirect.
    """
    rel = page.relative_to(SITE).with_suffix("")
    parts = [p for p in rel.parts if p != "index"]
    return "/" + "".join(p + "/" for p in parts)


def mark_current(html: str, path: str) -> str:
    if path == "/":
        return html
    return re.sub(rf'<a href="{re.escape(path)}">', f'<a href="{path}" aria-current="page">', html)


def main() -> int:
    partials = {name: (SITE / "partials" / f"{name}.html").read_text() for name in PARTIALS}
    changed = 0
    for page in sorted(SITE.rglob("*.html")):
        if "partials" in page.relative_to(SITE).parts:
            continue
        text = page.read_text()
        new = text
        for name, body in partials.items():
            pattern = re.compile(rf"(<!-- partial:{name} -->\n).*?(<!-- /partial:{name} -->)", re.S)
            if not pattern.search(new):
                if name not in REQUIRED:
                    continue
                print(f"warning: {page.relative_to(SITE)} has no {name} markers", file=sys.stderr)
                continue
            new = pattern.sub(lambda m: m.group(1) + mark_current(body, page_path(page)) + m.group(2), new)
        if new != text:
            page.write_text(new)
            changed += 1
            print(f"updated {page.relative_to(SITE)}")
    print(f"{changed} page(s) updated")
    return 0


if __name__ == "__main__":
    sys.exit(main())
