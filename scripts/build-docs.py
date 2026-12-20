"""Render both languages of the public xVeil guides from the repository root."""
from __future__ import annotations

import argparse
from html import escape
from pathlib import Path
import posixpath
import re
from urllib.parse import unquote, urlsplit

from markdown_it import MarkdownIt

REPO = "https://github.com/veilnetwork/xVeil"
LANGS = ("ru", "en")
# Each route has a Russian and an English source. The two large bilingual
# files share a source so existing GitHub links continue to work.
PAGES = {
    "docs": ("doc/README.md", "doc/README-EN.md"),
    "install": ("INSTALL.md", "INSTALL.md"),
    "building": ("BUILDING.md", "BUILDING.md"),
    "web": ("browser/README.md", "browser/README-EN.md"),
    "web-build": ("browser/BUILDING.md", "browser/BUILDING-EN.md"),
    "website": ("doc/WEBSITE.md", "doc/WEBSITE-EN.md"),
}
for route, name in {
    "server": "NODE-CONNECT-QR", "node": "NODE-SETUP", "nginx": "NODE-DEBIAN-NGINX",
    "security": "SECURITY-NOTES", "storage": "STORAGE-MODES", "architecture": "ARCHITECTURE",
    "profiles": "REAL-MODE", "time": "PUBLICATION-TIME-OPERATIONS", "daemon": "HEADLESS-DAEMON",
}.items():
    PAGES[route] = (f"doc/{name}-RU.md", f"doc/{name}.md")
ROUTES = {source: route for route, pair in PAGES.items() for source in pair}
# Keep the original README anchors for the full technical reference.
PAGES["web-reference"] = PAGES["web"]
CUTOFF = {
    "browser/README.md": "Настройки сети",
    "browser/README-EN.md": "Network settings",
    "doc/STORAGE-MODES.md": "Validation history",
    "doc/ARCHITECTURE.md": "Historical test and implementation log",
}
MD = MarkdownIt("commonmark", {"html": False}).enable("table")


def filename(route, lang):
    return route + (".en" if lang == "en" else "") + ".html"


def parse(source, lang, route):
    text = Path(source).read_text(encoding="utf-8")
    if source in CUTOFF:
        marker = f"\n## {CUTOFF[source]}\n"
        if text.count(marker) != 1:
            raise ValueError(f"{source}: missing or repeated cutoff {marker}")
        intro, details = text.split(marker)
        if route == "web-reference":
            title = "Технический справочник Web" if lang == "ru" else "Web technical reference"
            text = f"# {title}\n{marker}{details}"
        else:
            text = intro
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
    # Assign IDs before splitting so e.g. #macos-1 still points at Russian.
    if source in ("INSTALL.md", "BUILDING.md"):
        en, ru = headings["english"], headings["русский"]
        if tokens[ru - 1].type != "hr":
            raise ValueError(f"{source}: missing language separator")
        title = tokens[1].content.split(" / ")[int(lang == "ru")]
        body = tokens[ru+3:] if lang == "ru" else tokens[en+3:ru-1]
        for token in body:
            if token.type in ("heading_open", "heading_close"):
                token.tag = f"h{int(token.tag[1]) - 1}"
        tokens = MD.parse("# " + title) + body
        tokens[0].attrSet("id", "русский" if lang == "ru" else "english")
    if not tokens or tokens[0].type != "heading_open" or tokens[0].tag != "h1":
        raise ValueError(f"{source}: expected an opening title")
    return tokens


def link(source, href, lang, ids):
    url = urlsplit(href)
    if url.scheme or url.netloc:
        return href
    path = unquote(url.path)
    target = posixpath.normpath(posixpath.join(posixpath.dirname(source), path)) if path else source
    if target not in ROUTES:
        kind = "tree" if path.endswith("/") else "blob"
        return url._replace(path=f"{REPO}/{kind}/main/{target}").geturl()
    route = ROUTES[target]
    if route == "docs" and ROUTES[source] == "website":
        lang = LANGS[PAGES[route].index(target)]
    anchor = unquote(url.fragment)
    if route == "web" and anchor in ids["web-reference", lang]:
        route = "web-reference"
    if anchor and anchor not in ids[route, lang]:
        other = "en" if lang == "ru" else "ru"
        if anchor not in ids[route, other]:
            raise ValueError(f"{source}: missing heading in {href}")
        anchor = ids[route, lang][ids[route, other].index(anchor)]
    return url._replace(path=filename(route, lang) if path else "", fragment=anchor).geturl()


def render(route, lang, tokens, ids):
    ru = lang == "ru"
    other = "en" if ru else "ru"
    source = PAGES[route][LANGS.index(lang)]
    toc = []
    sections = iter(ids[route, other])
    for i, token in enumerate(tokens):
        for child in token.children or []:
            if child.type == "link_open":
                child.attrSet("href", link(source, child.attrGet("href"), lang, ids))
        if token.type == "heading_open":
            token.attrSet("data-alt", next(sections))
            if token.tag in ("h2", "h3"):
                slug = escape(token.attrGet("id"))
                label = escape("".join(c.content for c in tokens[i + 1].children))
                toc.append(f'<a class="{token.tag}" href="#{slug}">{label}</a>')
    title = escape(tokens[1].content)
    body = MD.renderer.render(tokens, MD.options, {})
    summary = "На странице" if ru else "On this page"
    contents = f'<details open><summary>{summary}</summary>{"".join(toc)}</details>' if toc else ""
    docs = filename("docs", lang)
    guide = "Документация" if ru else "Documentation"
    switch = "".join(
        f'<a lang="{code}" hreflang="{code}" href="{filename(route, code)}"'
        + (' aria-current="true"' if code == lang else '') + f'>{code.upper()}</a>'
        for code in LANGS
    )
    return f"""<!doctype html>
<html lang="{lang}">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title} · xVeil</title>
<link rel="alternate" hreflang="{other}" href="{filename(route, other)}">
<link rel="icon" href="icon.png">
<link rel="stylesheet" href="site.css">
<link rel="stylesheet" href="guide.css">
<header>
  <a class="brand" href="{filename('index', lang)}"><img src="icon.png" alt="" width="42" height="42">xVeil</a>
  <nav><a href="{docs}">{guide}</a><a href="{filename('install', lang)}">{"Установка" if ru else "Install"}</a>
  <a href="app/?lang={lang}">{"Открыть Web" if ru else "Open Web"} ↗</a></nav>
  <nav class="languages" aria-label="{"Язык" if ru else "Language"}">{switch}</nav>
</header>
<main>
  <aside><a href="{docs}">{"Все инструкции" if ru else "All guides"}</a>{contents}
    <a href="{REPO}/blob/main/{source}">{"Оригинал на GitHub" if ru else "Source on GitHub"} ↗</a>
  </aside>
  <article class="{route}">{body}</article>
</main>
<footer><a href="{docs}">{guide}</a><a href="#">{"Наверх" if ru else "Back to top"} ↑</a></footer>
<script src="language.js"></script>
</html>
"""


def structure(tokens):
    return [(t.type, t.tag) for t in tokens if t.type in ("heading_open", "fence", "table_open")]


def build(output):
    pages, ids = {}, {}
    for route, sources in PAGES.items():
        for lang, source in zip(LANGS, sources):
            tokens = pages[route, lang] = parse(source, lang, route)
            ids[route, lang] = [t.attrGet("id") for t in tokens if t.type == "heading_open"]
        if structure(pages[route, "ru"]) != structure(pages[route, "en"]):
            raise ValueError(f"{route}: section structure differs between languages")
    for lang in LANGS:
        index = pages["docs", lang]
        targets = {link(PAGES["docs"][LANGS.index(lang)], c.attrGet("href"), lang, ids).split("#")[0]
                   for t in index for c in t.children or [] if c.type == "link_open"}
        missing = {filename(r, lang) for r in PAGES if r != "docs"} - targets
        if missing:
            raise ValueError(f"{lang}: missing guides in index: {sorted(missing)}")
    output.mkdir(parents=True, exist_ok=True)
    for (route, lang), tokens in pages.items():
        html = render(route, lang, tokens, ids)
        (output / filename(route, lang)).write_text(html, encoding="utf-8")
    print(f"Rendered {len(pages)} pages in {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    build(parser.parse_args().output)
