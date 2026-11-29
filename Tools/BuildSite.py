#!/usr/bin/env python3
"""Builds the documentation website in Site/ from the page sources in Site/Src/.

  python3 Tools/BuildSite.py            writes Site/<Page>.html and Site/Assets/SearchIndex.js

A page source is an HTML fragment. Besides plain HTML it may contain snippet directives that
pull code straight from the repository, so the documentation cannot drift from the code:

  <snip src="Fpga/Pio/PioFifo.sv" title="Full source"></snip>
  <snip src="Fpga/Pio/PioFifo.sv" from="^module" to="^\\);" title="Ports"></snip>

  src    file path relative to the repository root
  from   optional regular expression: first line that matches starts the snippet
  to     optional regular expression: first line at or after `from` that matches ends it (inclusive)
  until  optional regular expression: like `to` but the matching line is left out (exclusive)
  title  summary text of the collapsible
  open   (flag) start expanded

  <include src="Figures/UartTxTiming.html"></include>
      inserts a generated fragment from Site/Src (the timing diagrams, made from the simulation
      by Tools/PioTimingFigures.py)
  {{uartRx.firstSample}}
      a number measured in that simulation (Site/Src/Figures/Facts.json); an unknown name stops the build

A directive whose file or pattern is not found stops the build, so a renamed file or module is
noticed immediately. Everything is static: open Site/Index.html in a browser.
"""

import html
import json
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
srcDir = root / "Site" / "Src"
outDir = root / "Site"

# (file name without extension, sidebar title, group)
pages = [
    ("Index", "Overview", "Start"),
    ("Design", "Design and reasoning", "Start"),
    ("PioPrograms", "PIO programs", "What runs"),
    ("BuildFlow", "Build flow", "What runs"),
    ("TopLevel", "Board top level", "Hardware, top down"),
    ("HostLink", "UART host link", "Hardware, top down"),
    ("Engine", "The PIO engine", "Hardware, top down"),
    ("Interfaces", "SystemVerilog interfaces", "Hardware, top down"),
    ("Demos", "Echo and HDMI demos", "Other designs"),
    ("HostTools", "Host tools (Python)", "Software"),
    ("PicoFirmware", "Pico firmware", "Software"),
    ("Testing", "Tests", "Verification"),
]

languages = {".sv": "sv", ".svh": "sv", ".v": "sv", ".rs": "rust", ".py": "py", ".pio": "pio",
             ".mk": "make", ".toml": "make", ".md": "md"}

snipPattern = re.compile(r"<snip\s+([^>]*?)\s*></snip>", re.DOTALL)
attrPattern = re.compile(r'(\w+)(?:="([^"]*)")?')
includePattern = re.compile(r'<include\s+src="([^"]+)"\s*></include>')
factPattern = re.compile(r"\{\{([\w.]+)\}\}")
factsPath = srcDir / "Figures" / "Facts.json"
facts = json.loads(factsPath.read_text()) if factsPath.is_file() else {}


def renderFact(match, pageName):
    key = match.group(1)
    if key not in facts:
        sys.exit(f"{pageName}: unknown fact {{{{{key}}}}} (see Site/Src/Figures/Facts.json, made by Tools/PioTimingFigures.py)")
    return f"{facts[key]:g}" if isinstance(facts[key], float) else str(facts[key])


def renderInclude(match, pageName):
    path = srcDir / match.group(1)
    if not path.is_file():
        sys.exit(f"{pageName}: included file not found: {match.group(1)} (run Tools/PioTimingFigures.py)")
    return path.read_text()


def renderSnippet(match, pageName):
    attrs = {k: v for k, v in attrPattern.findall(match.group(1))}
    path = root / attrs["src"]
    if not path.is_file():
        sys.exit(f"{pageName}: snippet file not found: {attrs['src']}")
    lines = path.read_text().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    first, last = 0, len(lines) - 1
    if attrs.get("from"):
        hits = [i for i, line in enumerate(lines) if re.search(attrs["from"], line)]
        if not hits:
            sys.exit(f"{pageName}: pattern /{attrs['from']}/ not found in {attrs['src']}")
        first = hits[0]
    if attrs.get("to"):
        hits = [i for i in range(first, len(lines)) if re.search(attrs["to"], lines[i])]
        if not hits:
            sys.exit(f"{pageName}: pattern /{attrs['to']}/ not found after line {first + 1} of {attrs['src']}")
        last = hits[0]
    if attrs.get("until"):
        hits = [i for i in range(first + 1, len(lines)) if re.search(attrs["until"], lines[i])]
        if not hits:
            sys.exit(f"{pageName}: pattern /{attrs['until']}/ not found after line {first + 1} of {attrs['src']}")
        last = hits[0] - 1
    body = "\n".join(lines[first:last + 1])
    count = last - first + 1
    lang = languages.get(path.suffix, "txt")
    title = html.escape(attrs.get("title", path.name))
    openAttr = " open" if "open" in attrs else ""
    return (f'<details class="snippet" data-level="2"{openAttr}>'
            f'<summary><span class="snipTitle">{title}</span>'
            f'<span class="snipMeta">{html.escape(attrs["src"])} &middot; lines {first + 1}-{last + 1} ({count})</span></summary>'
            f'<div class="codeWrap"><button class="copyButton" type="button">Copy</button>'
            f'<pre><code data-lang="{lang}" data-start="{first + 1}">{html.escape(body)}</code></pre></div></details>')


def stripTags(text):
    text = re.sub(r'<span class="tag">.*?</span>', " ", text)      # file-name chips are not part of a title
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", text))).strip()


def buildSearchEntries(pageName, pageTitle, fragment):
    entries = []
    parts = re.split(r'(<h[23] id="[^"]+"[^>]*>.*?</h[23]>)', re.sub(r"<pre>.*?</pre>|<svg.*?</svg>", " ", fragment, flags=re.DOTALL))
    for i in range(1, len(parts), 2):
        head = re.match(r'<h[23] id="([^"]+)"[^>]*>(.*?)</h[23]>', parts[i], re.DOTALL)
        body = stripTags(parts[i + 1]) if i + 1 < len(parts) else ""
        entries.append({"page": pageName, "pageTitle": pageTitle, "id": head.group(1),
                        "title": stripTags(head.group(2)), "text": body[:400]})
    return entries


def buildNav(current):
    out, group = [], None
    for name, title, grp in pages:
        if grp != group:
            if group is not None:
                out.append("</ul>")
            out.append(f'<div class="navGroup">{grp}</div><ul>')
            group = grp
        cls = ' class="current"' if name == current else ""
        out.append(f'<li><a href="{name}.html"{cls}>{html.escape(title)}</a></li>')
    out.append("</ul>")
    return "\n".join(out)


def buildToc(fragment):
    items = re.findall(r'<h([23]) id="([^"]+)"[^>]*>(.*?)</h[23]>', fragment, re.DOTALL)
    return "\n".join(f'<a class="toc{lvl}" href="#{ident}">{html.escape(stripTags(text))}</a>'
                     for lvl, ident, text in items)


layout = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title} - PIO on FPGA and Pico</title>
<link rel="stylesheet" href="Assets/Style.css">
<script>window.siteTheme = localStorage.getItem("siteTheme") || "";
if (window.siteTheme) document.documentElement.dataset.theme = window.siteTheme;</script>
</head>
<body>
<header class="topBar">
  <button id="navToggle" class="iconButton" type="button" aria-label="Toggle navigation">&#9776;</button>
  <a class="brand" href="Index.html">PIO on <span>FPGA</span> + Pico</a>
  <div class="searchBox"><input id="searchInput" type="search" placeholder="Search the docs ( / )" autocomplete="off"><div id="searchResults" hidden></div></div>
  <div class="levelControl" role="group" aria-label="Level of detail">
    <span class="levelLabel">Detail</span>
    <button type="button" data-level="0">Concepts</button>
    <button type="button" data-level="1">Walkthroughs</button>
    <button type="button" data-level="2">Source</button>
  </div>
  <button id="themeToggle" class="iconButton" type="button" aria-label="Toggle dark mode">&#9680;</button>
</header>
<div class="layout">
  <nav class="sideNav" id="sideNav">
{nav}
  </nav>
  <main class="content">
    <h1>{title}</h1>
{body}
    <div class="pager">{prev}{next}</div>
  </main>
  <aside class="tocPane"><div class="tocTitle">On this page</div>
{toc}
  </aside>
</div>
<script src="Assets/SearchIndex.js"></script>
<script src="Assets/App.js"></script>
</body>
</html>
"""


def main():
    searchIndex = []
    for position, (name, title, _) in enumerate(pages):
        source = srcDir / f"{name}.html"
        if not source.is_file():
            sys.exit(f"missing page source {source}")
        fragment = includePattern.sub(lambda m, name=name: renderInclude(m, name), source.read_text())
        fragment = factPattern.sub(lambda m, name=name: renderFact(m, name), fragment)     # before snippets: code may contain {{
        fragment = snipPattern.sub(lambda m, name=name: renderSnippet(m, name), fragment)
        prev = nxt = ""
        if position > 0:
            p = pages[position - 1]
            prev = f'<a class="pagerPrev" href="{p[0]}.html"><small>Previous</small>{html.escape(p[1])}</a>'
        if position + 1 < len(pages):
            n = pages[position + 1]
            nxt = f'<a class="pagerNext" href="{n[0]}.html"><small>Next</small>{html.escape(n[1])}</a>'
        page = layout.format(title=html.escape(title), nav=buildNav(name), body=fragment,
                             toc=buildToc(fragment), prev=prev, next=nxt)
        (outDir / f"{name}.html").write_text(page)
        searchIndex += buildSearchEntries(name, title, fragment)
        print(f"wrote Site/{name}.html")
    (outDir / "Assets" / "SearchIndex.js").write_text("window.searchIndex = " + json.dumps(searchIndex) + ";\n")


if __name__ == "__main__":
    main()
