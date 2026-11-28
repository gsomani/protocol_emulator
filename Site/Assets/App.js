// Site behaviour: collapsible levels, code highlighting, search, theme, table of contents.
(function () {
  "use strict";

  // ---------------------------------------------------------------- syntax highlighting
  const keywordSets = {
    sv: "module endmodule interface endinterface modport input output inout logic wire reg parameter localparam typedef enum " +
        "always_ff always_comb always initial begin end if else case endcase default for generate endgenerate genvar assign " +
        "function endfunction automatic task endtask posedge negedge int integer real void return import include define " +
        "default_nettype timescale ifdef endif else_if forever while repeat fork join",
    rust: "fn let mut pub use mod struct impl for in if else match loop while return const static async await self Self " +
          "where trait type as ref move unsafe crate enum break continue dyn",
    py: "def class return if elif else for while in not and or import from as with try except raise pass None True False " +
        "lambda yield assert global is break continue finally",
    pio: "jmp wait in out push pull mov irq set nop pins pin gpio x y isr osr null exec status pc pindirs block noblock iffull ifempty " +
         "side rel clear wait .program .side_set .wrap .wrap_target .origin public opt x-- y-- !x !y !osre",
    make: "ifeq ifneq else endif include define endef export override",
  };
  const typeSets = {
    sv: /\b(?:[A-Z][A-Za-z0-9]*(?:If|State)?|state_t)\b/,
    rust: /\b(?:u8|u16|u32|u64|i32|usize|bool|str|String|Option|Result|Vec)\b/,
    py: /\b(?:int|str|bytes|list|dict|float|bool)\b/,
  };

  function esc(text) {
    return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  }

  function highlightLine(line, lang) {
    const comment = lang === "py" || lang === "make" ? "#" : lang === "pio" ? ";" : "//";
    const kw = new Set((keywordSets[lang] || "").split(" "));
    const tokens = new RegExp(
      "(" + comment.replace(/[/]/g, "\\/") + ".*$)" +            // 1 comment
      "|(\"(?:[^\"\\\\]|\\\\.)*\"|'(?:[^'\\\\]|\\\\.)*')" +        // 2 string
      "|(\\d+'[sS]?[bBdDhHoO][0-9a-fA-FxXzZ_]+|0[xX][0-9a-fA-F_]+|\\b\\d[\\d_]*\\b)" + // 3 number
      "|(`[a-z_]+|\\.[a-z_]+|#\\[[^\\]]*\\]|\\$[a-z_]+)" +      // 4 directive, system task
      "|([A-Za-z_!][A-Za-z0-9_!-]*)",                            // 5 word
      "g");
    let out = "", last = 0, m;
    while ((m = tokens.exec(line)) !== null) {
      out += esc(line.slice(last, m.index));
      last = tokens.lastIndex;
      const text = m[0];
      if (m[1]) out += '<span class="tkCm">' + esc(text) + "</span>";
      else if (m[2]) out += '<span class="tkSt">' + esc(text) + "</span>";
      else if (m[3]) out += '<span class="tkNu">' + esc(text) + "</span>";
      else if (m[4]) out += kw.has(text) ? '<span class="tkKw">' + esc(text) + "</span>" : '<span class="tkPp">' + esc(text) + "</span>";
      else if (kw.has(text)) out += '<span class="tkKw">' + esc(text) + "</span>";
      else if (typeSets[lang] && typeSets[lang].test(text) && /^[A-Za-z_]/.test(text) && lang !== "sv") out += '<span class="tkTy">' + esc(text) + "</span>";
      else if (lang === "sv" && /^[A-Z][A-Za-z0-9]*(If)?$/.test(text) && !/^[A-Z0-9_]+$/.test(text)) out += '<span class="tkTy">' + esc(text) + "</span>";
      else out += esc(text);
    }
    return out + esc(line.slice(last));
  }

  function highlightAll() {
    document.querySelectorAll("pre code[data-lang]").forEach(function (block) {
      const lang = block.dataset.lang;
      const lines = block.textContent.split("\n");
      block.dataset.raw = block.textContent;
      block.style.setProperty("--start", String(Number(block.dataset.start || 1) - 1));
      block.innerHTML = lines.map(function (line) {
        return '<span class="line">' + (highlightLine(line, lang) || " ") + "</span>";
      }).join("");
    });
  }

  // ---------------------------------------------------------------- level of detail
  // 0 = concepts only, 1 = walkthroughs open, 2 = walkthroughs and source open
  const levelButtons = document.querySelectorAll(".levelControl button");
  function applyLevel(level) {
    document.querySelectorAll("details[data-level]").forEach(function (d) {
      d.open = Number(d.dataset.level) <= level && level > 0;
    });
    levelButtons.forEach(function (b) { b.classList.toggle("on", Number(b.dataset.level) === level); });
    localStorage.setItem("siteLevel", String(level));
  }
  levelButtons.forEach(function (b) {
    b.addEventListener("click", function () { applyLevel(Number(b.dataset.level)); });
  });

  // ---------------------------------------------------------------- copy buttons
  document.querySelectorAll(".copyButton").forEach(function (button) {
    button.addEventListener("click", function () {
      const code = button.parentElement.querySelector("code");
      navigator.clipboard.writeText(code.dataset.raw || code.textContent).then(function () {
        button.textContent = "Copied";
        setTimeout(function () { button.textContent = "Copy"; }, 1200);
      });
    });
  });

  // ---------------------------------------------------------------- theme and nav
  document.getElementById("themeToggle").addEventListener("click", function () {
    const dark = document.documentElement.dataset.theme === "dark" ||
      (!document.documentElement.dataset.theme && matchMedia("(prefers-color-scheme: dark)").matches);
    const next = dark ? "light" : "dark";
    document.documentElement.dataset.theme = next;
    localStorage.setItem("siteTheme", next);
  });
  document.getElementById("navToggle").addEventListener("click", function () {
    document.getElementById("sideNav").classList.toggle("open");
  });

  // ---------------------------------------------------------------- table of contents scroll spy
  const tocLinks = Array.prototype.slice.call(document.querySelectorAll(".tocPane a"));
  const headings = tocLinks.map(function (a) { return document.getElementById(a.getAttribute("href").slice(1)); });
  function spy() {
    let current = 0;
    headings.forEach(function (h, i) { if (h && h.getBoundingClientRect().top < 120) current = i; });
    tocLinks.forEach(function (a, i) { a.classList.toggle("active", i === current); });
  }
  window.addEventListener("scroll", spy, { passive: true });

  // open a collapsed section when linked to from the TOC or search
  function revealHash() {
    if (!location.hash) return;
    const target = document.getElementById(location.hash.slice(1));
    if (!target) return;
    let el = target;
    while (el) { if (el.tagName === "DETAILS") el.open = true; el = el.parentElement; }
  }
  window.addEventListener("hashchange", revealHash);

  // ---------------------------------------------------------------- search
  const input = document.getElementById("searchInput");
  const results = document.getElementById("searchResults");
  function search(query) {
    const words = query.toLowerCase().split(/\s+/).filter(Boolean);
    if (!words.length || !window.searchIndex) return [];
    const scored = [];
    window.searchIndex.forEach(function (entry) {
      const title = entry.title.toLowerCase(), text = entry.text.toLowerCase();
      let score = 0;
      for (const w of words) {
        if (title.indexOf(w) >= 0) score += 10; else if (text.indexOf(w) >= 0) score += 1; else return;
      }
      scored.push({ entry: entry, score: score });
    });
    scored.sort(function (a, b) { return b.score - a.score; });
    return scored.slice(0, 10).map(function (s) { return s.entry; });
  }
  function showResults() {
    const found = search(input.value);
    results.hidden = !input.value.trim();
    results.innerHTML = found.length ? found.map(function (e) {
      return '<a href="' + e.page + ".html#" + e.id + '"><b>' + esc(e.title) + "</b><small>" + esc(e.pageTitle) + "</small></a>";
    }).join("") : '<a><small>No matches</small></a>';
  }
  input.addEventListener("input", showResults);
  input.addEventListener("keydown", function (e) {
    if (e.key === "Enter") { const first = results.querySelector("a[href]"); if (first) location.href = first.href; }
    if (e.key === "Escape") { results.hidden = true; input.blur(); }
  });
  document.addEventListener("click", function (e) { if (!e.target.closest(".searchBox")) results.hidden = true; });
  document.addEventListener("keydown", function (e) {
    if (e.key === "/" && document.activeElement !== input && !/INPUT|TEXTAREA/.test(document.activeElement.tagName)) {
      e.preventDefault(); input.focus();
    }
  });

  // ---------------------------------------------------------------- start
  highlightAll();
  const saved = localStorage.getItem("siteLevel");
  applyLevel(saved === null ? 0 : Number(saved));
  revealHash();
  spy();
})();
