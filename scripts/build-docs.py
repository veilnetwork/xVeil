"""Render only the public guide. Run from the repository root."""
from __future__ import annotations

import argparse
from html import escape
from pathlib import Path
import posixpath
import re
from urllib.parse import unquote, urlsplit

from markdown_it import MarkdownIt

REPO = "https://github.com/veilnetwork/xVeil"
# Source, output filename, language, first section kept only in the repository.
PAGES = {
    "doc/README.md": ("docs.html", "ru", None),
    "INSTALL.md": ("install.html", "ru", None),
    "BUILDING.md": ("building.html", "ru", None),
    "browser/README.md": ("web.html", "ru", "Настройки сети"),
    "doc/NODE-CONNECT-QR-RU.md": ("server.html", "ru", None),
    "doc/SECURITY-NOTES.md": ("security.html", "en", None),
    "doc/STORAGE-MODES.md": ("storage.html", "en", "Validation history"),
    "doc/ARCHITECTURE.md": ("architecture.html", "en", "Historical test and implementation log"),
    "doc/REAL-MODE.md": ("profiles.html", "en", None),
    "doc/PUBLICATION-TIME-OPERATIONS.md": ("time.html", "en", None),
}
MD = MarkdownIt("commonmark", {"html": False}).enable("table")


def parse(source):
    text = Path(source).read_text(encoding="utf-8")
    cutoff = PAGES[source][2]
    if cutoff:
        marker = f"\n## {cutoff}\n"
        if text.count(marker) != 1:
            raise ValueError(f"{source}: expected one section named {cutoff}")
        text = text.split(marker)[0]
    tokens = MD.parse(text)
    headings = {}
    for i, token in enumerate(tokens):
        if token.type != "heading_open":
            continue
        label = tokens[i + 1].content
        base = re.sub(r"[^\w -]", "", label.lower()).replace(" ", "-")
        slug = base
        n = 0
        while slug in headings:
            n += 1
            slug = f"{base}-{n}"
        headings[slug] = i
        token.attrSet("id", slug)
    # Keep GitHub anchors (including duplicated platform names) when moving Russian first.
    if source in ("INSTALL.md", "BUILDING.md"):
        en, ru = headings["english"], headings["русский"]
        if tokens[ru - 1].type != "hr":
            raise ValueError(f"{source}: missing language separator")
        tokens = tokens[:en] + tokens[ru:] + [tokens[ru - 1]] + tokens[en:ru - 1]
    return tokens, headings


def link(source, href, pages):
    url = urlsplit(href)
    if url.scheme or url.netloc:
        return href
    path = unquote(url.path)
    target = posixpath.normpath(posixpath.join(posixpath.dirname(source), path)) if path else source
    if target not in PAGES:
        kind = "tree" if path.endswith("/") else "blob"
        return f"{REPO}/{kind}/main/{target}" + (f"#{url.fragment}" if url.fragment else "")
    if url.fragment and unquote(url.fragment) not in pages[target][1]:
        raise ValueError(f"{source}: missing heading in {href}")
    return url._replace(path=PAGES[target][0] if path else "").geturl()


def render(source, pages):
    tokens, _ = pages[source]
    filename, lang, _ = PAGES[source]
    toc = []
    for i, token in enumerate(tokens):
        for child in token.children or []:
            if child.type == "link_open":
                child.attrSet("href", link(source, child.attrGet("href"), pages))
        if token.type == "heading_open" and token.tag in ("h2", "h3"):
            slug = escape(token.attrGet("id"))
            label = escape(tokens[i + 1].content)
            toc.append(f'<a class="{token.tag}" href="#{slug}">{label}</a>')
    title = escape(tokens[1].content)
    body = MD.renderer.render(tokens, MD.options, {})
    if source in ("INSTALL.md", "BUILDING.md"):
        body = body.replace('<h2 id="english">', '<section lang="en"><h2 id="english">') + "</section>"
    contents = f'<details open><summary>На странице</summary>{"".join(toc)}</details>' if toc else ""
    return f"""<!doctype html>
<html lang="ru">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title} · xVeil</title>
<link rel="icon" href="icon.png">
<link rel="stylesheet" href="site.css">
<link rel="stylesheet" href="guide.css">
<header>
  <a class="brand" href="./"><img src="icon.png" alt="" width="42" height="42">xVeil</a>
  <nav><a href="docs.html">Документация</a><a href="install.html">Установка</a><a href="app/">Открыть Web ↗</a></nav>
</header>
<main>
  <aside><a href="docs.html">Все инструкции</a>{contents}
    <a href="{REPO}/blob/main/{source}">Оригинал на GitHub ↗</a>
  </aside>
  <article class="{Path(filename).stem}" lang="{lang}">{body}</article>
</main>
<footer><a href="docs.html">Документация</a><a href="#">Наверх ↑</a></footer>
</html>
"""


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    pages = {source: parse(source) for source in PAGES}
    for source, (name, _, _) in PAGES.items():
        (output / name).write_text(render(source, pages), encoding="utf-8")
    print(f"Rendered {len(pages)} pages in {output}")
