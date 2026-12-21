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


def english_source(name):
    return f"doc/{name}-RU.md", f"doc/{name}.md"


def russian_source(name):
    return f"doc/{name}.md", f"doc/{name}-EN.md"


# Each route has a Russian and an English source. The two large bilingual
# files share a source so existing GitHub links continue to work.
PAGES = {
    "docs": russian_source("README"),
    "install": ("INSTALL.md", "INSTALL.md"),
    "building": ("BUILDING.md", "BUILDING.md"),
    "web": ("browser/README.md", "browser/README-EN.md"),
    "web-build": ("browser/BUILDING.md", "browser/BUILDING-EN.md"),
    "website": russian_source("WEBSITE"),
    "server": english_source("NODE-CONNECT-QR"),
    "node": english_source("NODE-SETUP"),
    "nginx": english_source("NODE-DEBIAN-NGINX"),
    "security": english_source("SECURITY-NOTES"),
    "chat-recovery": english_source("CHAT-RECOVERY"),
    "storage": english_source("STORAGE-MODES"),
    "architecture": english_source("ARCHITECTURE"),
    "profiles": english_source("REAL-MODE"),
    "time": english_source("PUBLICATION-TIME-OPERATIONS"),
    "daemon": english_source("HEADLESS-DAEMON"),
    "design": english_source("DESIGN"),
}
DESIGNS = {
    "identity": english_source("MULTI-IDENTITY-DESIGN"),
    "devices": english_source("MULTIDEVICE-DESIGN"),
    "preferences": english_source("DEVICE-PREFERENCE-LOGICAL-VERSIONS"),
    "nicknames": english_source("NICKNAMES-DESIGN"),
    "clock": english_source("CLOCK-SKEW-VERIFICATION-2026-12-09"),
    "mailbox": english_source("OFFLINE-DELIVERY-DESIGN"),
    "events": english_source("EVENT-LOG-SYNC-DESIGN"),
    "event-plan": english_source("EVENT-LOG-IMPL-PLAN"),
    "edits": english_source("MESSAGE-EDIT-DELETE-DESIGN"),
    "device-tests": russian_source("MULTIDEVICE-VERIFICATION-2026-09-30"),
    "spaces": russian_source("SPACES-OVER-VEIL-DESIGN"),
    "channels": english_source("SECRET-CHANNEL-DESIGN"),
    "group-sync": english_source("GROUP-XOR-SYNC"),
    "compaction": english_source("GROUP-LOG-COMPACTION-DESIGN"),
    "group-research": russian_source("GROUPS-DECENTRAL-RESEARCH"),
    "dht": russian_source("GROUPS-OVER-DHT-QA"),
    "content": english_source("CONTENT-LAYER-DESIGN"),
    "transfers": english_source("ANYSIZE-FILE-TRANSFER-PLAN"),
    "group-media": english_source("GROUPS-CONTENT-PATH"),
    "cloud-access": english_source("CLOUD-CAPABILITY-DESIGN"),
    "shared-docs": english_source("CLOUD-DOCUMENT-DESIGN"),
    "calls": english_source("CALLS-MEDIA-HANDOFF"),
    "audio-tests": english_source("GROUP-PROCESS-PREFLIGHT"),
}
PAGES.update(DESIGNS)
ROUTES = {source: route for route, pair in PAGES.items() for source in pair}
# Keep the original README anchors for the full technical reference.
PAGES["web-reference"] = PAGES["web"]
CUTOFF = {
    "doc/CALLS-MEDIA-HANDOFF.md": "Historical verification log",
    "doc/CLOCK-SKEW-VERIFICATION-2026-12-09.md": "Historical verification log",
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
    # The repository offers a language link directly below the title.
    # HTML has its own persistent switch with section-aware navigation.
    if route in DESIGNS:
        text = re.sub(r"(?m)^\[(?:Русский|English)\][(][^\n)]+[)]$", "", text, count=1)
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
    if route in ("docs", "design") and ROUTES[source] == "website":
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
    if len(toc) >= 4 and route not in ("docs", "design"):
        mobile = contents.replace("<details open>", '<details class="mobile-contents">')
        body = body.replace("</h1>", "</h1>" + mobile, 1)
    switch = "".join(
        f'<a lang="{code}" hreflang="{code}" href="{filename(route, code)}"'
        + (' aria-current="true"' if code == lang else '') + f'>{code.upper()}</a>'
        for code in LANGS
    )
    parent = filename("design", lang) if route in DESIGNS else docs
    parent_label = "Все инструкции" if ru else "All guides"
    if route in DESIGNS:
        parent_label = "Решения и протоколы" if ru else "Decisions and protocols"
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
  <aside><a href="{parent}">{parent_label}</a>{contents}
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
    for name, routes in (("docs", set(PAGES) - set(DESIGNS) - {"docs"}), ("design", set(DESIGNS))):
        for i, lang in enumerate(LANGS):
            targets = {
                link(PAGES[name][i], child.attrGet("href"), lang, ids).split("#")[0]
                for token in pages[name, lang] for child in token.children or []
                if child.type == "link_open"
            }
            missing = {filename(r, lang) for r in routes} - targets
            if missing:
                raise ValueError(f"{lang}: missing guides in {name}: {sorted(missing)}")
    output.mkdir(parents=True, exist_ok=True)
    for (route, lang), tokens in pages.items():
        html = render(route, lang, tokens, ids)
        (output / filename(route, lang)).write_text(html, encoding="utf-8")
    print(f"Rendered {len(pages)} pages in {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    build(parser.parse_args().output)
