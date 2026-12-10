#!/usr/bin/env python3
"""Builds the documentation website in Site/ from the Markdown pages in docs/Site/.

  Build/DocSite/venv/bin/python Tools/BuildSite.py     writes Site/: <Page>.html, and in Assets/ the search index and a
                                                        copy of docs/Site/Assets/ (the stylesheet and script)
  (make docSite creates that venv with the packages pinned in Tools/SiteRequirements.txt)

Content and layout are separate: each page is docs/Site/<Page>.md, and the page frame (top bar,
sidebar, table of contents, pager) is the layout below. A page starts with front matter:

  ---
  title: The PIO engine          heading and sidebar entry
  group: Hardware, top down      sidebar group (groups appear in the order of their first page)
  order: 7                       position in the sidebar and in the previous/next links
  ---

The body is CommonMark with pipe tables, plus:

  ## Heading {#anchorId}         an h2/h3 with that id (headings feed the table of contents and the search)
  {.lead}                        on the line before a block: CSS classes for it (mdit-py-plugins attrs_block)
  [link](Engine.md#anchor)       a link to another page; written as .md so it also works on GitHub
  raw HTML                       for what Markdown has no syntax for: the collapsible levels
                                 (<details class="detail" data-level="1">), call-out boxes, flow
                                 diagrams, figures. Markdown inside an HTML block needs blank lines
                                 around it, as in CommonMark.

and directives, each on a line of its own, that pull content from the repository, so the
documentation cannot drift from the code:

  <snip src="Fpga/Pio/PioFifo.sv" title="Full source"></snip>
  <snip src="Fpga/Pio/PioFifo.sv" from="^module" to="^\\);" title="Ports"></snip>

  src    file path relative to the repository root
  from   optional regular expression: first line that matches starts the snippet
  to     optional regular expression: first line at or after `from` that matches ends it (inclusive)
  until  optional regular expression: like `to` but the matching line is left out (exclusive)
  title  summary text of the collapsible
  open   (flag) start expanded

  <include src="docs/Site/Figures/UartTxTiming.html"></include>
      inserts a file as it is, path relative to the repository root: a timing diagram made from the
      simulation by Tools/PioTimingFigures.py (docs/Site/Figures/), or a drawn diagram (docs/Site/Diagrams/*.svg)
  {{uartRx.firstSample}}
      a number measured in that simulation (docs/Site/Figures/Facts.json); an unknown name stops the build
  {{info.project.clockMHz}}  {{info.pinout.uo[1]}}  {{config.CLOCK_PERIOD}}
      a Tiny Tapeout project setting from info.yaml (info.<path>, plus info.project.clockMHz, and
      info.pinoutTable: the named pins as an HTML table, for a raw HTML block) or a LibreLane
      setting from src/config.json (config.<KEY>), so the pages quote the values the chip is built with

A directive whose file or pattern is not found, or a link to a page or #anchor of the site that does not
exist, stops the build, so a renamed file or module is
noticed immediately. Everything is static: open Site/Index.html in a browser. Site/ is entirely
generated and not committed (.gitignore); the site workflow builds it on every push.
"""

import html
import json
import re
import shutil
import sys
from pathlib import Path

import yaml
from markdown_it import MarkdownIt
from mdit_py_plugins.attrs import attrs_block_plugin

root = Path(__file__).resolve().parent.parent
pageDir = root / "docs" / "Site"
outDir = root / "Site"

languages = {".sv": "sv", ".svh": "sv", ".v": "sv", ".rs": "rust", ".py": "py", ".pio": "pio",
             ".mk": "make", ".toml": "make", ".md": "md"}

snipPattern = re.compile(r"<snip\s+([^>]*?)\s*></snip>", re.DOTALL)
attrPattern = re.compile(r'(\w+)(?:="([^"]*)")?')
includePattern = re.compile(r'<include\s+src="([^"]+)"\s*></include>')
factPattern = re.compile(r"\{\{([\w.\[\]]+)\}\}")
directivePattern = re.compile(r"^[ \t]*(<(snip|include)\s[^>]*></\2>)[ \t]*$", re.MULTILINE)
placeholderPattern = re.compile(r'<div data-directive="(\d+)"></div>')
frontMatterPattern = re.compile(r"\A---\n(.*?)\n---\n", re.DOTALL)
headingIdPattern = re.compile(r"\s*\{#([\w-]+)\}\s*$")
factsPath = pageDir / "Figures" / "Facts.json"


def flatten(prefix, value, into):
    """{"a": {"b": 1}} -> {"<prefix>.a.b": 1}; lists become comma-separated text."""
    if isinstance(value, dict):
        for k, v in value.items():
            if k != "//":                                   # src/config.json's comment keys
                flatten(f"{prefix}.{k}", v, into)
    else:
        into[prefix] = ", ".join(map(str, value)) if isinstance(value, list) else value
    return into


def readFacts():
    """The values a page can quote with {{name}}: what the simulation measured (Facts.json), the Tiny Tapeout
    project settings (info.yaml -> info.*) and the LibreLane configuration (src/config.json -> config.*)."""
    found = json.loads(factsPath.read_text()) if factsPath.is_file() else {}
    info = yaml.safe_load((root / "info.yaml").read_text())
    flatten("info", info, found)
    flatten("config", json.loads((root / "src" / "config.json").read_text()), found)
    found["info.project.clockMHz"] = info["project"]["clock_hz"] / 1e6
    rows = "".join(f"<tr><td><code>{html.escape(pin)}</code></td><td>{html.escape(name)}</td></tr>"
                   for pin, name in info["pinout"].items() if name)
    found["info.pinoutTable"] = f"<table><tr><th>Pin</th><th>Signal (info.yaml)</th></tr>{rows}</table>"
    return found


facts = readFacts()


def readPages():
    """[(name, title, group, markdown body)] in sidebar order, from the front matter of docs/Site/*.md."""
    found = []
    for path in pageDir.glob("*.md"):
        text = path.read_text()
        match = frontMatterPattern.match(text)
        if not match:
            sys.exit(f"{path.relative_to(root)}: no front matter (--- title / group / order ---)")
        meta = dict(line.split(":", 1) for line in match.group(1).splitlines() if line.strip())
        meta = {k.strip(): v.strip() for k, v in meta.items()}
        missing = {"title", "group", "order"} - meta.keys()
        if missing:
            sys.exit(f"{path.relative_to(root)}: front matter lacks {', '.join(sorted(missing))}")
        found.append((int(meta["order"]), path.stem, meta["title"], meta["group"], text[match.end():]))
    orders = [f[0] for f in found]
    if len(set(orders)) != len(orders):
        sys.exit(f"docs/Site: two pages share an order number ({sorted(orders)})")
    return [f[1:] for f in sorted(found)]


def headingIds(md):
    """`## Title {#id}`: move the trailing {#id} of a heading into its id attribute."""
    def rule(state):
        tokens = state.tokens
        for i, token in enumerate(tokens):
            if token.type == "heading_open" and tokens[i + 1].type == "inline":
                inline = tokens[i + 1]
                match = headingIdPattern.search(inline.content)
                if match:
                    token.attrSet("id", match.group(1))
                    inline.content = inline.content[:match.start()]
                    last = inline.children[-1]
                    last.content = headingIdPattern.sub("", last.content)
    md.core.ruler.push("headingIds", rule)


markdown = MarkdownIt("commonmark", {"html": True}).enable("table").use(attrs_block_plugin).use(headingIds)


def renderMarkdown(text, pageNames):
    """Markdown to HTML. Directives are set aside first (their output must not be read as Markdown) and
    links to other pages' .md files become links to their .html."""
    directives = []

    def setAside(match):
        directives.append(match.group(1))
        return f'<div data-directive="{len(directives) - 1}"></div>'
    body = markdown.render(directivePattern.sub(setAside, text))
    body = placeholderPattern.sub(lambda m: directives[int(m.group(1))], body)
    return re.sub(r'href="(\w+)\.md(#[^"]*)?"',
                  lambda m: f'href="{m.group(1)}.html{m.group(2) or ""}"' if m.group(1) in pageNames else m.group(0), body)


def renderFact(match, pageName):
    key = match.group(1)
    if key not in facts:
        sys.exit(f"{pageName}: unknown fact {{{{{key}}}}} (see docs/Site/Figures/Facts.json, info.yaml, src/config.json)")
    return f"{facts[key]:g}" if isinstance(facts[key], float) else str(facts[key])


def renderInclude(match, pageName):
    path = root / match.group(1)
    if not path.is_file():
        hint = " (run Tools/PioTimingFigures.py)" if "Figures/" in match.group(1) else ""
        sys.exit(f"{pageName}: included file not found: {match.group(1)}{hint}")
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


def buildNav(pages, current):
    out, group = [], None
    for name, title, grp, _ in pages:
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


def checkLinks(fragments):
    """Every link to a page of the site (Name.html or Name.md, with or without #anchor) and every #anchor on the
    same page must point at a page and an id that exist; a broken one stops the build."""
    ids = {name: set(re.findall(r'\bid="([^"]+)"', fragment)) for name, fragment in fragments.items()}
    broken = []
    for name, fragment in fragments.items():
        for href in re.findall(r'\bhref="([^"]*)"', fragment):
            if re.match(r"[a-z]+:|/", href):                        # http:, mailto:, absolute paths: not ours
                continue
            match = re.fullmatch(r"(?:(\w+)\.(?:html|md))?(?:#(.*))?", href)
            if not match:
                continue                                            # a file of the repository, e.g. ../Fpga/...
            target = match.group(1) or name
            if target not in ids:
                broken.append(f"{name}: link to a page that does not exist: {href}")
            elif match.group(2) and match.group(2) not in ids[target]:
                broken.append(f"{name}: link to an anchor that does not exist: {href}")
    if broken:
        sys.exit("\n".join(broken))


def main():
    pages = readPages()
    pageNames = {p[0] for p in pages}
    fragments = {}
    for name, title, _, text in pages:
        fragment = renderMarkdown(text, pageNames)
        fragment = includePattern.sub(lambda m, name=name: renderInclude(m, name), fragment)
        fragment = factPattern.sub(lambda m, name=name: renderFact(m, name), fragment)     # before snippets: code may contain {{
        fragments[name] = snipPattern.sub(lambda m, name=name: renderSnippet(m, name), fragment)
    checkLinks(fragments)
    shutil.rmtree(outDir, ignore_errors=True)                         # nothing stale: a removed page goes away too
    shutil.copytree(pageDir / "Assets", outDir / "Assets")
    searchIndex = []
    for position, (name, title, _, _) in enumerate(pages):
        fragment = fragments[name]
        prev = nxt = ""
        if position > 0:
            p = pages[position - 1]
            prev = f'<a class="pagerPrev" href="{p[0]}.html"><small>Previous</small>{html.escape(p[1])}</a>'
        if position + 1 < len(pages):
            n = pages[position + 1]
            nxt = f'<a class="pagerNext" href="{n[0]}.html"><small>Next</small>{html.escape(n[1])}</a>'
        page = layout.format(title=html.escape(title), nav=buildNav(pages, name), body=fragment,
                             toc=buildToc(fragment), prev=prev, next=nxt)
        (outDir / f"{name}.html").write_text(page)
        searchIndex += buildSearchEntries(name, title, fragment)
        print(f"wrote Site/{name}.html")
    (outDir / "Assets" / "SearchIndex.js").write_text("window.searchIndex = " + json.dumps(searchIndex) + ";\n")


if __name__ == "__main__":
    main()
