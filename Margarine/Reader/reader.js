/*
 * Margarine reader page. Hosted in a WKWebView; talks to Swift through
 * window.webkit.messageHandlers.margarine (JS → Swift) and window.margarine.* (Swift → JS).
 *
 * Reading position is always { line, frac }: the source line of a leaf block plus how far
 * into that block the reader is. Never pixels or page numbers, so it survives re-layout
 * (fold/unfold, font changes, scroll ↔ pages).
 */
(function () {
  'use strict';

  const P = window.MargarinePlugins;
  const html = document.documentElement;
  const pager = document.getElementById('pager');
  const content = document.getElementById('content');
  const endcard = document.getElementById('endcard');
  // The bookmark ribbon: hangs from the top edge in the right margin while the page is bookmarked.
  const ribbon = document.createElement('div');
  ribbon.id = 'mg-ribbon';
  ribbon.hidden = true;
  document.body.appendChild(ribbon);
  const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
  function scrollBehavior() { return reduceMotion.matches ? 'auto' : 'smooth'; }

  const S = {
    path: null,
    title: '',
    files: P.buildFileIndex([]),
    signals: {},
    settings: {
      theme: 'light', font: 'serif', size: 19, lineHeight: 1.55, measure: 66, justify: false, mode: 'scroll', spread: true,
      pageTurn: 'slide', paragraphNumbers: false, indents: false, contrast: false, lang: 'en', fontFace: null,
    },
    // A page turn being drawn (curl or fade, see beginTurn): { finishNow }. A new turn finishes it first.
    anim: null,
    page: 0,
    pageCount: 1,
    stride: 0,
    columns: 1,
    position: null,
    annotations: [],
    ranges: new Map(),
    marks: new Map(),
    find: null,
    leaves: [],
    text: null,
    next: null,
    book: null, // the book the open document is a chapter of: { title, last }
    // The documents either side, sent ahead by Swift (setNeighbours): { forPath, next, prev }.
    neighbours: null,
    // Messages for Swift held back during a drag into a neighbour document (see beginAdvance).
    deferred: null,
    // True while a document slide finishes (see endAdvance): page turns wait for it.
    busy: false,
    // The payload of the document on the page, to draw it again if such a drag is let go.
    payload: null,
    lastPosted: '',
    relayoutTimer: 0,
    holdPosition: false,
    suppressClick: false,
    cut: false, // set while a jump happens under a cross-fade (see crossFade)
    edgeTaps: [], // recent taps that turned the page from its edges (see the dblclick listener)
    selectionWasActive: false,
    fragmentMode: false,
    insets: { top: 0, bottom: 0, left: 0, right: 0, cutoutTop: 0, cutoutBottom: 0 },
    // Characters a line can hold at the current width before the line length setting narrows it,
    // as last told to Swift (the Format panel says so when the screen, not the setting, is the limit).
    fit: null,
    meta: null,
    // Which front-matter fields the title block shows: { show, visibility: { id: bool } }. Set by Swift;
    // global, so a choice carries over to the next document.
    metaPrefs: { show: true, visibility: {} },
    metaExpanded: false,
    // Paragraph addresses (see numberParagraphs): by source line, { heading, n, words, wordsBefore }.
    paras: new Map(),
    totalWords: 0,
    ragged: false,
  };

  // Page furniture made by the reader, not the document: never highlighted, found, or bookmarked.
  const FURNITURE = '.mg-endpage, .mg-titleblock';

  // ------------------------------------------------------------------ bridge

  function post(type, body) {
    const msg = Object.assign({ type }, body || {});
    // While a neighbour document is only being shown (a drag past the end, see beginAdvance), Swift
    // hears nothing until the turn is made. Errors are never held back.
    if (S.deferred && type !== 'log') { S.deferred.push(msg); return; }
    try {
      window.webkit.messageHandlers.margarine.postMessage(msg);
    } catch (e) {
      console.log('[margarine]', JSON.stringify(msg));
    }
  }

  /** Tells Swift a curl is under way, so the header and footer it draws over the page step aside. Sent
   *  at once: a turn being dragged holds other messages back. */
  let turning = false;
  function signalTurn(on) {
    if (on === turning) return;
    turning = on;
    try { window.webkit.messageHandlers.margarine.postMessage({ type: 'turning', on }); } catch (e) { /* no app */ }
  }

  window.onerror = (message, source, line) => post('log', { message: `${message} @${line}` });

  // --------------------------------------------------------------- settings

  function applySettings(next) {
    const pos = S.position;
    Object.assign(S.settings, next || {});
    const st = S.settings;
    html.dataset.theme = st.theme;
    html.dataset.font = st.font;
    html.dataset.justify = st.justify ? '1' : '0';
    html.dataset.pn = st.paragraphNumbers ? '1' : '0';
    html.dataset.indent = st.indents ? '1' : '0';
    html.dataset.contrast = st.contrast ? '1' : '0';
    // Hyphenation follows the language: the document's own (front matter), else the reader's.
    html.setAttribute('lang', st.lang || 'en');
    applyFontFace(st.fontFace);
    html.style.setProperty('--size', st.size + 'px');
    html.style.setProperty('--lh', String(st.lineHeight));
    html.style.setProperty('--measure', measurePx() + 'px');
    if (S.path) relayout(pos);
  }

  /** A font the reader added: its files are served from margarine://app/fonts/. */
  let fontFaceKey = '';
  function applyFontFace(face) {
    const key = face ? JSON.stringify(face) : '';
    if (key === fontFaceKey) return;
    fontFaceKey = key;
    let style = document.getElementById('mg-userfont');
    if (!face) {
      if (style) style.remove();
      html.style.removeProperty('--font');
      return;
    }
    if (!style) {
      style = document.createElement('style');
      style.id = 'mg-userfont';
      document.head.appendChild(style);
    }
    const family = 'mg-user-' + String(face.id).replace(/[^a-z0-9_-]/gi, '');
    style.textContent = face.files.map((f) =>
      `@font-face { font-family: '${family}'; src: url('fonts/${encodeURIComponent(f.file)}'); ` +
      `font-weight: ${Number(f.weight) || 400}; font-style: ${f.italic ? 'italic' : 'normal'}; }`).join('\n');
    html.style.setProperty('--font', `'${family}', ui-serif, Georgia, serif`);
    if (document.fonts) document.fonts.ready.then(() => { charWidths.clear(); if (S.path) relayout(); });
  }

  // Ordinary prose, spaces and punctuation included, so its average is what a line of text averages.
  const CHAR_SAMPLE = 'Reading is a quiet conversation with someone who isn’t in the room, and a good page gets out of the way.';
  const charWidths = new Map();

  /** The average width of a character of body text in the current font and size, measured. */
  function charWidth() {
    const st = S.settings;
    const key = st.font + '/' + fontFaceKey + '/' + st.size;
    if (charWidths.has(key)) return charWidths.get(key);
    const probe = document.createElement('span');
    probe.textContent = CHAR_SAMPLE;
    probe.style.cssText = 'position:absolute;left:-10000px;top:0;visibility:hidden;white-space:nowrap';
    document.body.appendChild(probe);
    const width = probe.getBoundingClientRect().width / CHAR_SAMPLE.length;
    probe.remove();
    if (!(width > 0)) return st.size * 0.5; // not laid out yet: estimate, and measure next time
    charWidths.set(key, width);
    return width;
  }

  /** The line length setting (characters) as a width. */
  function measurePx() { return Math.round(S.settings.measure * charWidth()); }

  /** Tells Swift how many characters fit on a line here before the setting narrows it. */
  function reportFit(width, columns) {
    const fit = { chars: Math.max(1, Math.floor(width / charWidth())), columns };
    if (S.fit && S.fit.chars === fit.chars && S.fit.columns === fit.columns) return;
    S.fit = fit;
    post('layout', { fit: fit.chars, columns, ragged: S.ragged });
  }

  // ----------------------------------------------------------------- render

  function highlight(code, lang) {
    if (!window.hljs || !lang) return '';
    try {
      if (hljs.getLanguage(lang)) return hljs.highlight(code, { language: lang, ignoreIllegals: true }).value;
    } catch (e) { /* fall through */ }
    return '';
  }

  function assetURL(path) {
    return 'margarine://folder/' + path.split('/').map(encodeURIComponent).join('/');
  }

  function setFolder(p) {
    S.files = P.buildFileIndex(p.files || []);
    S.signals = p.signals || {};
  }

  function render(p) {
    S.path = p.path;
    S.next = p.next || null;
    S.book = p.book || null;
    S.neighbours = null;
    S.payload = p;
    S.annotations = p.annotations || [];
    S.find = null;
    const res = P.render(p.markdown, {
      path: p.path,
      files: S.files,
      signals: S.signals,
      flavour: p.flavour || 'auto',
      repairs: p.repairs !== false,
      assetURL,
      highlight,
    });
    content.innerHTML = res.html + '<span id="mg-end"></span>';
    S.text = null;
    S.meta = res.meta || null;
    S.metaExpanded = false;
    applyDocumentLanguage();
    fitListMarkers();
    buildTitleBlock();
    markOpener();
    numberParagraphs();
    const h1 = (res.headings || []).find((h) => h.level === 1);
    S.title = res.title || (h1 && h1.text) || fileTitle(p.path);
    for (const img of content.querySelectorAll('img')) {
      img.addEventListener('load', () => relayout(), { once: true });
      img.addEventListener('error', () => img.classList.add('mg-broken-img'), { once: true });
    }
    updateEndcard();
    layout();
    const painted = paintAnnotations();
    if (p.fragment) goToFragment(p.fragment, false);
    else if (p.atEnd) goToEnd();
    else if (typeof p.progress === 'number') goToProgress(p.progress);
    else if (p.position && p.position.line >= 0) restorePosition(p.position);
    else goToStart();
    post('rendered', {
      flavour: res.flavour,
      flavourName: res.flavourName,
      choice: res.choice,
      detected: res.detected,
      confidence: res.confidence,
      reasons: res.reasons,
      repairs: res.repairs,
      headings: res.headings,
      title: res.title,
      meta: res.meta,
      unattached: painted.unattached,
      paras: painted.paras,
    });
    if (document.fonts && document.fonts.status !== 'loaded') document.fonts.ready.then(() => relayout());
  }

  // ------------------------------------------------------------ title block

  function applyDocumentLanguage() {
    const m = S.meta;
    if (m && m.lang) content.setAttribute('lang', m.lang); else content.removeAttribute('lang');
    if (m && m.dir) content.setAttribute('dir', m.dir); else content.removeAttribute('dir');
  }

  function metaShown(field) {
    if (!field.page) return false;
    const v = S.metaPrefs.visibility[field.id];
    return v === undefined ? field.role !== null : !!v;
  }

  function formatDate(text) {
    const m = /^(\d{4})-(\d{2})-(\d{2})(?:$|[T ])/.exec(String(text).trim());
    if (!m) return String(text);
    const d = new Date(+m[1], +m[2] - 1, +m[3]);
    if (isNaN(d)) return String(text);
    try { return new Intl.DateTimeFormat(undefined, { dateStyle: 'long' }).format(d); } catch (e) { return String(text); }
  }

  function joinNames(items) {
    try { return new Intl.ListFormat(undefined, { style: 'long', type: 'conjunction' }).format(items); }
    catch (e) { return items.join(', '); }
  }

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }

  /** A book-style title block from the front matter, at the top of the first page (below the
   *  document's own first heading when that already is the title). */
  function buildTitleBlock() {
    const old = content.querySelector('.mg-titleblock');
    if (old) old.remove();
    const m = S.meta;
    if (!m || !S.metaPrefs.show) return;
    const shown = m.fields.filter(metaShown);
    if (!shown.length) return;
    const first = (role) => shown.find((f) => f.role === role && f.text.trim());

    const firstEl = content.firstElementChild;
    const norm = (t) => String(t || '').toLowerCase().replace(/\s+/g, ' ').trim();
    const title = first('title');
    const headingIsTitle = title && firstEl && firstEl.matches('h1') && norm(firstEl.textContent) === norm(title.text);

    const block = el('header', 'mg-titleblock');
    const status = first('status');
    if (status) block.append(el('p', 'mg-tb-status', status.text));
    if (title && !headingIsTitle) block.append(el('h1', 'mg-tb-title', title.text));
    const subtitle = first('subtitle');
    if (subtitle) block.append(el('p', 'mg-tb-subtitle', subtitle.text));
    const byline = first('byline');
    if (byline && byline.items && byline.items.length) block.append(el('p', 'mg-tb-byline', 'By ' + joinNames(byline.items)));
    const date = first('date');
    const updated = first('updated');
    const dates = [];
    if (date) dates.push(formatDate(date.text));
    if (updated && (!date || updated.text !== date.text)) dates.push('Updated ' + formatDate(updated.text));
    if (dates.length) block.append(el('p', 'mg-tb-dates', dates.join(' · ')));
    const description = first('description');
    if (description) {
      const wrap = el('div', 'mg-tb-description');
      for (const para of description.text.split(/\n\s*\n/)) wrap.append(el('p', null, para.trim()));
      block.append(wrap);
      if (description.text.length > 320) {
        wrap.classList.toggle('mg-tb-clamped', !S.metaExpanded);
        const more = el('button', 'mg-tb-more', S.metaExpanded ? 'Show less' : 'Show more');
        more.type = 'button';
        block.append(more);
      }
    }
    const tags = [];
    for (const f of shown) if (f.role === 'tags') for (const t of f.items || []) if (!tags.includes(t)) tags.push(t);
    if (tags.length) {
      const list = el('ul', 'mg-tb-tags');
      list.setAttribute('aria-label', 'Tags');
      for (const t of tags) list.append(el('li', null, t));
      block.append(list);
    }
    const extras = shown.filter((f) => f.role === null);
    if (extras.length) {
      const dl = el('dl', 'mg-tb-extra');
      for (const f of extras) {
        const row = el('div');
        row.append(el('dt', null, f.label), el('dd', null, f.text));
        dl.append(row);
      }
      block.append(dl);
    }
    const source = first('source');
    if (source) {
      const p = el('p', 'mg-tb-source', 'Source: ');
      let host = null;
      try { const u = new URL(source.text.trim()); if (/^https?:$/.test(u.protocol)) host = u.hostname.replace(/^www\./, ''); } catch (e) { /* not a URL */ }
      if (host) {
        const a = el('a', null, host);
        a.href = source.text.trim();
        a.dataset.external = source.text.trim();
        p.append(a);
      } else p.append(document.createTextNode(source.text));
      block.append(p);
    }
    if (!block.childElementCount) return;
    if (headingIsTitle) firstEl.after(block); else content.prepend(block);
  }

  // ------------------------------------------------------ paragraph addresses

  // Reader furniture plus blocks that sit outside the text's own sequence.
  const UNNUMBERED = '.mg-endpage, .mg-titleblock, .mg-card';

  /**
   * Numbers the paragraphs under each heading, so a place has an address that no font size, margin or
   * screen changes: "Heading · ¶12". Rules: headings and rules are unnumbered; every other leaf block
   * (paragraph, list item, table, code block, equation, quote paragraph) is one unit; the numbering
   * restarts at every heading; footnotes are numbered on their own under "Notes".
   * Also counts words, for progress weighted by text rather than by pages.
   */
  function numberParagraphs() {
    S.paras = new Map();
    S.totalWords = 0;
    let heading = '';
    let headingLine = -1;
    let n = 0;
    let inNotes = false;
    for (const el of content.querySelectorAll('[data-line]')) {
      if (el.querySelector('[data-line]') || el.closest(UNNUMBERED)) continue;
      delete el.dataset.pn;
      const line = Number(el.dataset.line);
      const words = countWords(el.textContent);
      const entry = { line, heading, headingLine, n: 0, words, wordsBefore: S.totalWords };
      S.totalWords += words;
      if (!inNotes && el.closest('.footnotes')) {
        inNotes = true;
        heading = 'Notes';
        headingLine = line;
        n = 0;
        entry.heading = heading;
        entry.headingLine = headingLine;
      }
      if (/^H[1-6]$/.test(el.tagName)) {
        heading = el.textContent.replace(/\s+/g, ' ').trim();
        headingLine = line;
        n = 0;
        entry.heading = heading;
        entry.headingLine = line;
      } else if (el.tagName !== 'HR') {
        entry.n = ++n;
        el.dataset.pn = String(n);
      }
      if (!S.paras.has(line)) S.paras.set(line, entry);
    }
  }

  /** Numbered lists get as much indent as their longest number needs (see `--marker-digits`). */
  function fitListMarkers() {
    for (const ol of content.querySelectorAll('ol')) {
      let items = 0;
      for (const child of ol.children) if (child.tagName === 'LI') items++;
      const first = ol.start;
      const last = ol.reversed ? first - items + 1 : first + items - 1;
      const digits = Math.max(String(Math.abs(first)).length, String(Math.abs(last)).length);
      if (digits > 1) ol.style.setProperty('--marker-digits', String(digits));
    }
  }

  function countWords(text) {
    const m = String(text).match(/[^\s]+/g);
    return m ? m.length : 0;
  }

  /** The address of a reading position: { heading, para, wordsLeft, totalWords }. */
  function addressOf(pos) {
    if (!pos || !S.paras.size) return null;
    let entry = S.paras.get(pos.line);
    if (!entry) {
      for (const e of S.paras.values()) { if (e.line <= pos.line) entry = e; else break; }
    }
    if (!entry) return null;
    const done = entry.wordsBefore + Math.round(entry.words * (pos.frac || 0));
    return {
      heading: entry.heading,
      headingLine: entry.headingLine,
      para: entry.n,
      wordsLeft: Math.max(0, S.totalWords - done),
      totalWords: S.totalWords,
    };
  }

  /** The paragraph number of the block at a source line, for an annotation's address (0 = none). */
  function paraAt(line) {
    let entry = S.paras.get(line);
    if (!entry) for (const e of S.paras.values()) { if (e.line <= line) entry = e; else break; }
    return entry ? entry.n : 0;
  }

  /** Gutter numbers sit in the margin, beside a block's own indent (lists, quotes). */
  function placeGutterNumbers() {
    if (!S.settings.paragraphNumbers || S.fragmentMode) return;
    for (const el of content.querySelectorAll('[data-pn]')) {
      let shift = 0;
      for (let node = el; node && node !== content; node = node.parentElement) {
        const cs = getComputedStyle(node);
        shift += px(cs.marginLeft) + px(cs.paddingLeft) + px(cs.borderLeftWidth);
      }
      el.style.setProperty('--pn-shift', Math.round(shift) + 'px');
    }
  }

  function setMetaPrefs(p) {
    S.metaPrefs = { show: p.show !== false, visibility: p.visibility || {} };
    if (!S.path) return;
    buildTitleBlock();
    markOpener();
    S.text = null;
    relayout();
  }

  function fileTitle(path) {
    return String(path || '').split('/').pop().replace(/\.(md|markdown|mdown|mkd)$/i, '');
  }

  /** A document that starts with its heading opens like a chapter in a printed book: the heading
   *  set lower on the page, the first line of text after it in small caps (reader.css). Not under a
   *  title block, which is its own opening. */
  function markOpener() {
    for (const el of content.querySelectorAll('.mg-opener, .mg-opener-lead')) el.classList.remove('mg-opener', 'mg-opener-lead');
    const first = content.firstElementChild;
    if (!first || !first.matches('h1, h2')) return;
    first.classList.add('mg-opener');
    let lead = first.nextElementSibling;
    // A picture under the heading belongs to the opening: the text starts after it.
    while (lead && lead.querySelector('img') && !lead.textContent.trim()) lead = lead.nextElementSibling;
    if (lead && lead.matches('p')) lead.classList.add('mg-opener-lead');
  }

  /** This document ends its book, or the folder: going on past it brings Swift's closing screen. */
  function finishes() { return S.book ? S.book.last : !S.next; }

  /** Paged mode: a last page after a Markdown document, with the next one a tap away, unless the
   *  reader turned them off. A book's chapters run on into each other and have none. */
  function updateEndPage() {
    const old = content.querySelector('.mg-endpage');
    if (old) old.remove();
    if (!paged() || !S.path || S.book || !S.next || S.settings.endPages === false) return;
    const page = el('div', 'mg-endpage');
    page.append(el('p', 'mg-endpage-title', S.title ? `End of “${S.title}”` : 'End of document'));
    const button = el('button', 'mg-endpage-next');
    button.type = 'button';
    button.append(el('span', 'mg-endpage-label', 'Read next'), el('span', 'mg-endpage-doc', S.next.title));
    page.append(button);
    content.insertBefore(page, document.getElementById('mg-end'));
  }

  function updateEndcard() {
    endcard.hidden = S.settings.mode !== 'scroll' || !S.path;
    endcard.dataset.label = finishes() ? 'Finish' : `Read next  ›  ${S.next.title}`;
    endcard.setAttribute('aria-label', finishes() ? 'Finish' : `Read next: ${S.next.title}`);
  }

  // ----------------------------------------------------------------- layout

  function px(v) { return parseFloat(v) || 0; }

  /** Device safe areas (home indicator, cameras), sent by Swift. They exclude the navigation bar and,
   *  in the main reader, the status bar, so showing/hiding controls never reflows text.
   *  cutoutTop/cutoutBottom: how far a camera reaches in from that edge (the Duo cover screen). */
  function insets() { return S.insets; }

  function setInsets(i) {
    S.insets = {
      top: i.top || 0, bottom: i.bottom || 0, left: i.left || 0, right: i.right || 0,
      cutoutTop: i.cutoutTop || 0, cutoutBottom: i.cutoutBottom || 0,
    };
    for (const [k, v] of [['--sat', 'top'], ['--sab', 'bottom'], ['--sal', 'left'], ['--sar', 'right'],
                          ['--cut-top', 'cutoutTop'], ['--cut-bottom', 'cutoutBottom']]) {
      html.style.setProperty(k, S.insets[v] + 'px');
    }
    if (S.path) relayout(S.position);
  }

  function paged() { return S.settings.mode === 'paged' && !S.fragmentMode; }

  function layout() {
    const st = S.settings;
    html.dataset.mode = paged() ? 'paged' : 'scroll';
    uncollapseBlocks();
    updateEndPage();
    const W = window.innerWidth;
    const H = window.innerHeight;
    const inset = insets();
    const measure = measurePx();

    if (paged()) {
      const spread = st.spread && W >= 640;
      const columns = spread ? 2 : 1;
      // Left and right margins can differ (e.g. the Duo cover screen's side strip). The gap between
      // columns is left + right, so one page turn is always exactly the viewport width.
      // Gutter numbers need a little more room in the margin.
      const base = Math.max(W < 500 ? 22 : 36, st.paragraphNumbers ? 34 : 0);
      let left = Math.max(base, inset.left);
      let right = Math.max(base, inset.right);
      // Each column is W / columns − (left + right) wide; widen both margins to cap line length.
      const colWidth = () => W / columns - (left + right);
      reportFit(colWidth(), columns);
      setRagged(Math.min(colWidth(), measure));
      if (colWidth() > measure) {
        const extra = (colWidth() - measure) / 2;
        left += extra;
        right += extra;
      }
      // Pages start below (and end above) a camera cut-out, so text can run full width beside it.
      const top = Math.max(inset.top + 38, inset.cutoutTop + 10);
      const bottom = Math.max(inset.bottom + 40, inset.cutoutBottom + 10);
      const height = H - top - bottom;
      Object.assign(content.style, {
        left: left + 'px',
        top: top + 'px',
        width: W - left - right + 'px',
        height: height + 'px',
        columnCount: String(columns),
        columnGap: left + right + 'px',
      });
      html.style.setProperty('--col-h', height + 'px');
      S.columns = columns;
      S.stride = W;
      collapseOversized(colWidth(), height);
      S.pageCount = countPages();
      S.page = Math.min(S.page, S.pageCount - 1);
      setTranslate(-S.page * S.stride, false);
    } else {
      for (const k of ['left', 'top', 'width', 'height', 'columnCount', 'columnGap', 'transform', 'transition']) content.style[k] = '';
      // Matches the side padding in reader.css (scroll mode).
      if (!S.fragmentMode) {
        const room = W - Math.max(st.paragraphNumbers ? 40 : 24, inset.left) - Math.max(24, inset.right);
        reportFit(room, 1);
        setRagged(Math.min(room, measure));
      }
      S.columns = 1;
      S.pageCount = 1;
      S.page = 0;
    }
    S.leaves = computeLeaves();
    placeGutterNumbers();
    updateEndcard();
  }

  /** Justified text needs long lines: below about 45 characters word gaps grow and line up into
   *  rivers, so a short line is set ragged-right instead, whatever the Justify setting says. */
  const RAGGED_BELOW = 45;
  function setRagged(lineWidth) {
    const ragged = lineWidth / charWidth() < RAGGED_BELOW;
    html.dataset.ragged = ragged ? '1' : '0';
    if (ragged !== S.ragged) {
      S.ragged = ragged;
      post('layout', { fit: S.fit ? S.fit.chars : 0, columns: S.fit ? S.fit.columns : 1, ragged });
    }
  }

  function computeLeaves() {
    const all = Array.from(content.querySelectorAll('[data-line]'));
    return all.filter((el) => !el.querySelector('[data-line]') && el.getClientRects().length > 0);
  }

  function countPages() {
    const end = document.getElementById('mg-end');
    if (!end) return 1;
    const base = content.getBoundingClientRect().left;
    const x = end.getBoundingClientRect().left - base;
    return Math.max(1, Math.floor((x + 1) / S.stride) + 1);
  }

  function setTranslate(x, animate) {
    content.style.clipPath = ''; // a page turn during a document slide (see slideIn) shows every page again
    content.style.transition = animate && !reduceMotion.matches ? 'transform 300ms cubic-bezier(.2,.7,.2,1)' : 'none';
    content.style.transform = `translate3d(${x}px,0,0)`;
  }

  /** In paged mode, tables/code/maths that can't fit a page become a tap-to-expand card. */
  function collapseOversized(colWidth, colHeight) {
    const blocks = content.querySelectorAll('.mg-table-wrap, pre.mg-code, .mg-math');
    for (const el of blocks) {
      const tooTall = el.offsetHeight > colHeight * 0.9;
      const tooWide = el.classList.contains('mg-table-wrap') && el.scrollWidth > colWidth + 2;
      if (!tooTall && !tooWide) continue;
      const card = document.createElement('button');
      card.className = 'mg-card';
      if (el.dataset.line) card.dataset.line = el.dataset.line;
      card.dataset.label = describeBlock(el);
      card.mgTarget = el;
      el.classList.add('mg-collapsed');
      el.after(card);
    }
  }

  function uncollapseBlocks() {
    for (const c of content.querySelectorAll('.mg-card')) c.remove();
    for (const el of content.querySelectorAll('.mg-collapsed')) el.classList.remove('mg-collapsed');
  }

  function describeBlock(el) {
    if (el.classList.contains('mg-table-wrap')) {
      const rows = el.querySelectorAll('tbody tr').length;
      const cols = el.querySelector('tr') ? el.querySelector('tr').children.length : 0;
      return `Table · ${rows} row${rows === 1 ? '' : 's'} × ${cols} column${cols === 1 ? '' : 's'}`;
    }
    if (el.matches('pre')) {
      const lines = (el.textContent.match(/\n/g) || []).length + 1;
      return `${el.dataset.lang ? el.dataset.lang + ' code' : 'Code'} · ${lines} lines`;
    }
    return 'Equation';
  }

  function relayout(pos) {
    const keep = pos || S.position || currentPosition();
    S.holdPosition = true;
    layout();
    paintAnnotations();
    if (keep) restorePosition(keep);
    clearTimeout(S.relayoutTimer);
    S.relayoutTimer = setTimeout(() => { S.holdPosition = false; }, 250);
  }

  let resizeTimer = 0;
  let resizeStartPos = null;
  window.addEventListener('resize', () => {
    if (!S.path) return;
    if (!resizeStartPos) resizeStartPos = S.position;
    S.holdPosition = true;
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(() => {
      const pos = resizeStartPos;
      resizeStartPos = null;
      relayout(pos);
    }, 60);
  });

  // --------------------------------------------------------------- position

  function readerTop() { return insets().top + 8; }

  function currentPosition() {
    const leaves = S.leaves;
    if (!leaves.length) return null;
    if (paged()) {
      const W = window.innerWidth;
      for (const el of leaves) {
        const rects = Array.from(el.getClientRects()).filter((r) => r.width > 0 && r.height > 0);
        const onPage = rects.findIndex((r) => r.right > 1 && r.left < W - 1);
        if (onPage < 0) continue;
        if (rects[onPage].left >= W - 1) continue;
        const total = rects.reduce((s, r) => s + r.height, 0) || 1;
        const before = rects.slice(0, onPage).reduce((s, r) => s + r.height, 0);
        return { line: Number(el.dataset.line), frac: before / total };
      }
      return null;
    }
    const top = readerTop();
    for (const el of leaves) {
      const r = el.getBoundingClientRect();
      if (r.bottom > top + 1) {
        const frac = r.height ? Math.min(Math.max((top - r.top) / r.height, 0), 1) : 0;
        return { line: Number(el.dataset.line), frac };
      }
    }
    return null;
  }

  function leafForLine(line) {
    let best = null;
    for (const el of S.leaves) {
      const l = Number(el.dataset.line);
      if (l === line) return el;
      if (l < line) best = el;
      else break;
    }
    return best || S.leaves[0] || null;
  }

  function restorePosition(pos) {
    const el = leafForLine(pos.line);
    if (!el) return goToStart();
    if (paged()) {
      const rects = Array.from(el.getClientRects()).filter((r) => r.height > 0);
      const total = rects.reduce((s, r) => s + r.height, 0);
      let target = rects[0];
      let acc = 0;
      for (const r of rects) {
        if (acc + r.height > pos.frac * total + 1) { target = r; break; }
        acc += r.height;
      }
      goToPage(pageOfX(target ? target.left : 0), false, true);
    } else {
      const r = el.getBoundingClientRect();
      window.scrollTo(0, window.scrollY + r.top + pos.frac * r.height - readerTop());
    }
    S.position = { line: Number(el.dataset.line), frac: pos.frac };
    reportPosition(true, false);
  }

  function pageOfX(clientX) {
    const base = content.getBoundingClientRect().left;
    return Math.max(0, Math.floor((clientX - base + 1) / S.stride));
  }

  function goToElement(el, animate) {
    if (!el) return;
    animate = animate && !S.cut;
    if (paged()) {
      const r = el.getClientRects()[0] || el.getBoundingClientRect();
      goToPage(pageOfX(r.left), animate);
    } else {
      const r = el.getBoundingClientRect();
      window.scrollTo({ top: window.scrollY + r.top - readerTop() - 8, behavior: animate ? scrollBehavior() : 'auto' });
      setTimeout(() => updatePosition(), animate ? 400 : 0);
    }
  }

  function settlePosition() {
    const p = currentPosition();
    if (p) S.position = p;
    reportPosition(true, false);
  }

  function goToStart() {
    if (paged()) goToPage(0, false, true);
    else window.scrollTo(0, 0);
    settlePosition();
  }

  function goToEnd() {
    if (paged()) {
      // The last page with text on it (the end page comes after it).
      const last = S.leaves[S.leaves.length - 1];
      const rects = last ? liveRects(last) : [];
      goToPage(rects.length ? pageOfX(rects[rects.length - 1].left) : S.pageCount - 1, false, true);
    }
    else window.scrollTo(0, document.documentElement.scrollHeight);
    settlePosition();
  }

  /** How far through the document, 0...1: the slider's places. Undoes `progress()`. */
  function goToProgress(f) {
    f = Math.max(0, Math.min(1, f));
    if (paged()) goToPage(Math.round(f * (S.pageCount - 1)), false, true);
    else window.scrollTo(0, f * (document.documentElement.scrollHeight - window.innerHeight));
    settlePosition();
  }

  function goToLine(line) {
    const el = leafForLine(line);
    goToElement(el, true);
  }

  function goToFragment(fragment, animate) {
    const f = String(fragment || '');
    const el = document.getElementById(f) || document.getElementById(P.slugify(f));
    if (el) goToElement(el, animate !== false);
    else goToStart();
  }

  /** Called after the reader scrolls or turns a page themselves. */
  function updatePosition() {
    if (S.holdPosition) return;
    const p = currentPosition();
    if (p) S.position = p;
    reportPosition(false, true);
  }

  function progress() {
    if (paged()) return S.pageCount > 1 ? S.page / (S.pageCount - 1) : 1;
    const max = document.documentElement.scrollHeight - window.innerHeight;
    return max > 0 ? Math.min(window.scrollY / max, 1) : 1;
  }

  /** A chapter's opening page and an end page say where they are themselves: no running header. */
  function barePage() {
    if (!paged() || S.page === 0) return true;
    const end = content.querySelector('.mg-endpage');
    return !!end && pageOfX(end.getBoundingClientRect().left) === S.page;
  }

  function reportPosition(force, byUser) {
    if (!S.position) return;
    const body = {
      line: S.position.line,
      frac: Math.round(S.position.frac * 1000) / 1000,
      progress: Math.round(progress() * 1000) / 1000,
      page: S.page,
      pageCount: S.pageCount,
      paged: paged(),
      marks: visibleMarks(),
      address: addressOf(S.position),
      bare: barePage(),
    };
    updateRibbon(body.marks.length > 0);
    const key = JSON.stringify(body);
    if (!force && key === S.lastPosted) return;
    S.lastPosted = key;
    body.user = !!byUser;
    post('position', body);
  }

  let scrollTimer = 0;
  window.addEventListener('scroll', () => {
    if (paged() || S.fragmentMode) return;
    clearTimeout(scrollTimer);
    scrollTimer = setTimeout(updatePosition, 150);
  }, { passive: true });

  // ----------------------------------------------------------------- paging

  function goToPage(p, animate, silent) {
    if (!paged()) return;
    if (p !== S.page) closePopover();
    S.page = Math.max(0, Math.min(p, S.pageCount - 1));
    setTranslate(-S.page * S.stride, animate);
    if (!silent) {
      if (animate) setTimeout(updatePosition, 280);
      else updatePosition();
    }
  }

  /** `y` is where a tap landed, so a curl lifts from that height; keys curl from the lower corner. */
  function nextPage(y) {
    if (!paged()) return;
    if (S.anim) S.anim.finishNow(); // turning quickly: the turn under way completes at once
    if (S.busy) return;
    if (S.page >= S.pageCount - 1) {
      if (advance(1, y)) return;
      setTranslate(-S.page * S.stride, true);
      post('edge', { dir: 'next' });
      return;
    }
    turnWithin(1, y);
  }

  function prevPage(y) {
    if (!paged()) return;
    if (S.anim) S.anim.finishNow();
    if (S.busy) return;
    if (S.page <= 0) {
      if (advance(-1, y)) return;
      setTranslate(0, true);
      post('edge', { dir: 'prev' });
      return;
    }
    turnWithin(-1, y);
  }

  /** One page on within the document, in the page-turn style chosen. */
  function turnWithin(dir, y) {
    if (turnStyle() === 'slide' || turnStyle() === 'none') { goToPage(S.page + dir, true); return; }
    endTurn(beginTurn(dir, y), true, true);
  }

  // ------------------------------------------------------ neighbour documents

  function setNeighbours(n) {
    S.neighbours = n && n.forPath === S.path ? n : null;
  }

  function neighbour(dir) {
    if (dir > 0 && finishes()) return null;
    return S.neighbours ? (dir > 0 ? S.neighbours.next : S.neighbours.prev) || null : null;
  }

  /** Goes on to the next (dir > 0) or previous document from the copy Swift sent ahead, without
   *  waiting for the file. In page mode the new document slides in joined to the page leaving, as
   *  one more page turn. Returns false when there is no copy (Swift then opens it after 'edge'). */
  function advance(dir, y) {
    const peek = beginAdvance(dir, y);
    if (!peek) return false;
    endAdvance(peek, true, 0, true);
    return true;
  }

  /** Puts the neighbour document on the page, ready to slide in, while a copy of the page being
   *  left lies over it. Nothing is told to Swift yet (its messages wait in S.deferred): a drag can
   *  still be let go short of the turn, and then the old document comes back as if nothing happened. */
  function beginAdvance(dir, y) {
    const n = neighbour(dir);
    if (!n) return null;
    closePopover();
    const animate = paged() && !reduceMotion.matches;
    const style = animate ? turnStyle() : 'none';
    const peek = {
      dir,
      path: n.path,
      animate,
      style,
      oldPayload: S.payload,
      oldAnnotations: S.annotations,
      oldNeighbours: S.neighbours,
      oldPage: S.page,
      leaving: animate ? copyVisiblePage() : null,
    };
    S.deferred = [];
    render(n);
    if (animate) {
      const { leaving } = peek;
      paintRanges(leaving.ranges);
      // A curl or a fade lays the leaving page over the new one; only a slide moves them apart.
      if (style === 'curl') { peek.curl = startCurl(leaving, dir, y); return peek; }
      if (style === 'fade') { startFade(leaving); return peek; }
      // Each layer shows only its own page: otherwise the pages beside it (the new document's end
      // page, say) show through the other layer as the two pass.
      leaving.el.style.clipPath = pageClip(leaving.page);
      content.style.clipPath = pageClip(S.page);
      followAdvance(peek, 0);
    }
    return peek;
  }

  /** Both layers follow the finger: the new page sits one page-width beyond the leaving one, on the
   *  side it comes from, so they meet edge to edge. `dx` is how far the page is pulled (only the way
   *  of the turn counts: pulling back past the start just shows the old page). */
  function followAdvance(peek, dx, ms) {
    if (!peek.animate) return;
    const W = S.stride;
    const pull = peek.dir > 0 ? Math.min(dx, 0) : Math.max(dx, 0);
    const base = -peek.leaving.page * W;
    const ease = ms ? `transform ${ms}ms cubic-bezier(.2,.7,.2,1)` : 'none';
    peek.leaving.el.style.transition = ease;
    peek.leaving.el.style.transform = `translate3d(${base + pull}px,0,0)`;
    content.style.transition = ease;
    content.style.transform = `translate3d(${-S.page * W + peek.dir * W + pull}px,0,0)`;
  }

  /** Finishes the turn (commit) or puts the old document back. `dx` is where the finger left it. */
  /** `tapped`: the whole turn is played (a tap or key), not finished from where a finger left it. */
  function endAdvance(peek, commit, dx, tapped) {
    const W = S.stride;
    const pulled = Math.abs(peek.dir > 0 ? Math.min(dx, 0) : Math.max(dx, 0));
    // The part of a turn the finger already did is not done again: a long pull finishes faster.
    const ms = Math.round(Math.max(160, 300 * (commit ? W - pulled : pulled) / W));
    const sliding = peek.style === 'slide';
    S.busy = peek.animate;
    if (commit) {
      // Swift catches up first (current document, highlights), then hears what the render said.
      const deferred = S.deferred || [];
      S.deferred = null;
      post('advanced', { path: peek.path, dir: peek.dir > 0 ? 'next' : 'prev' });
      deferred.forEach((msg) => post(msg.type, msg));
      if (!peek.animate) return;
      if (sliding) {
        followAdvance(peek, -peek.dir * W, ms);
        setTimeout(() => finishLayers(peek), ms + 40);
      } else {
        finishTurn(peek, true, tapped, () => { releaseLayers(peek); S.busy = false; });
      }
      return;
    }
    const restore = () => {
      // Back to the old document, drawn again under its copy so the swap can't be seen.
      S.deferred = [];
      render(Object.assign({}, peek.oldPayload, {
        annotations: peek.oldAnnotations, position: null, atEnd: false, fragment: null,
      }));
      goToPage(peek.oldPage, false, true);
      S.deferred = null;
      S.neighbours = peek.oldNeighbours;
      if (peek.animate) { if (sliding) finishLayers(peek); else releaseLayers(peek); }
      S.busy = false;
    };
    if (!peek.animate) { setTimeout(restore, 0); return; }
    if (sliding) {
      followAdvance(peek, 0, ms);
      setTimeout(restore, ms + 20);
    } else {
      finishTurn(peek, false, false, restore);
    }
  }

  function finishLayers(peek) {
    S.busy = false;
    content.style.clipPath = '';
    content.style.transition = 'none';
    content.style.transform = `translate3d(${-S.page * S.stride}px,0,0)`;
    peek.leaving.el.remove();
    unpaintRanges(peek.leaving.ranges);
  }

  /** Highlights drawn on a copy of the page (its ranges are its own, mapped from #content). */
  function paintRanges(ranges) {
    for (const { name, range } of ranges) {
      let h = CSS.highlights.get(name);
      if (!h) { h = new Highlight(); CSS.highlights.set(name, h); }
      h.add(range);
    }
  }

  function unpaintRanges(ranges) {
    for (const { name, range } of ranges) {
      const h = CSS.highlights.get(name);
      if (h) h.delete(range);
    }
  }

  // ------------------------------------------------------------ page turns

  /** 'curl', 'slide' or 'fade', as chosen; 'none' with Reduce Motion. */
  function turnStyle() {
    if (reduceMotion.matches) return 'none';
    return S.settings.pageTurn || 'slide';
  }

  // The curl's own layers, inside the pager. Paper lies under the turning page wherever it still lies
  // flat (pages are text on a clear background); the flap is the turned-over part, showing the back
  // of the paper; the shade is the shadow it casts on the page beneath. In a spread the back of the
  // page is the next left-hand page: its text (a copy of that spread, see startCurl) lies on the
  // flap, and the gloss shades the flap over it.
  const turnPaper = document.createElement('div');
  turnPaper.className = 'mg-turn-paper';
  const curlShade = document.createElement('div');
  curlShade.className = 'mg-curl-shade';
  const curlFlap = document.createElement('div');
  curlFlap.className = 'mg-curl-flap';
  const curlGloss = document.createElement('div');
  curlGloss.className = 'mg-curl-gloss';
  const curlLayers = [turnPaper, curlShade, curlFlap, curlGloss];
  for (const el of curlLayers) {
    el.hidden = true;
    el.setAttribute('aria-hidden', 'true');
    pager.append(el);
  }

  /** A page on within the document, curled or faded: a copy of the page being left lies over the
   *  page coming, and the turn is drawn between the two. Finished with endTurn. */
  function beginTurn(dir, y) {
    closePopover();
    const style = turnStyle();
    const turn = { dir, style, oldPage: S.page, leaving: copyVisiblePage() };
    paintRanges(turn.leaving.ranges);
    goToPage(S.page + dir, false, true);
    if (style === 'curl') turn.curl = startCurl(turn.leaving, dir, y);
    else startFade(turn.leaving);
    return turn;
  }

  /** Completes a turn within the document (commit), or lays the old page back (a drag let go short). */
  function endTurn(turn, commit, tapped) {
    S.busy = true;
    finishTurn(turn, commit, tapped, () => {
      if (!commit) goToPage(turn.oldPage, false, true);
      releaseLayers(turn);
      S.busy = false;
      updatePosition();
    });
  }

  /** Plays the rest of a turn, then `done`. A tap or key plays all of it, lifting the corner on the way;
   *  after a drag it carries on from where the finger let go. */
  function finishTurn(turn, commit, tapped, done) {
    if (turn.style === 'fade') {
      if (!commit) { done(); return; }
      const { el } = turn.leaving;
      let timer = 0;
      const end = () => {
        if (!S.anim || S.anim.turn !== turn) return;
        S.anim = null;
        clearTimeout(timer);
        done();
      };
      S.anim = { turn, finishNow: end };
      el.style.transition = turnPaper.style.transition = 'opacity 200ms ease-out';
      el.style.opacity = turnPaper.style.opacity = '0';
      timer = setTimeout(end, 230);
      return;
    }
    const c = turn.curl;
    const to = (c.dir > 0) === commit ? c.turned : c.flat;
    const distance = Math.hypot(to.x - c.P.x, to.y - c.P.y);
    const ms = tapped ? (c.spread ? 540 : 460) : Math.round(Math.max(170, 420 * distance / (2 * c.pw)));
    // Lifted towards the middle of the page, so a tap turns the corner over rather than sliding it.
    const lift = tapped ? (c.cy > c.H / 2 ? 1 : -1) * c.H * 0.16 : 0;
    playCurl(c, to, ms, lift, tapped, done);
  }

  function playCurl(c, to, ms, lift, easeBoth, done) {
    const from = c.P;
    const t0 = performance.now();
    let raf = 0;
    const end = () => {
      if (!S.anim || S.anim.curl !== c) return;
      S.anim = null;
      cancelAnimationFrame(raf);
      drawCurl(c, to);
      done();
    };
    S.anim = { curl: c, finishNow: end };
    const step = (now) => {
      const t = Math.min(1, (now - t0) / ms);
      const e = easeBoth ? 0.5 - Math.cos(Math.PI * t) / 2 : 1 - Math.pow(1 - t, 3);
      const rise = Math.sin(Math.PI * e) * lift;
      drawCurl(c, { x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e - rise });
      if (t < 1) raf = requestAnimationFrame(step);
      else end();
    };
    raf = requestAnimationFrame(step);
  }

  /** Sets a curl up. The sheet is the page that moves: forward, the copy of the page being left,
  *  curling away from its right edge; back, the page coming (#content), curling in over the page
  *  being left. `y` is the height of the corner that is lifted.
  *
  *  In a spread only the right-hand page turns, about the spine in the middle of the screen. The
  *  sheet is then the spread whose right page turns (the one being left, going forward), shown
  *  whole on the left and where its right page still lies flat; beneath it, only the right page
  *  of the other spread shows. The back of the turning page is the other spread's left page: a copy
  *  of that spread, mirrored about the spine and then across the fold, lies on the flap, and lands
  *  exactly on the left page when the turn is done. */
  function startCurl(leaving, dir, y) {
    signalTurn(true);
    const W = window.innerWidth;
    const H = window.innerHeight;
    const spread = S.columns > 1;
    const sheet = dir > 0 ? leaving.el : content;
    const under = dir > 0 ? content : leaving.el;
    const x0 = spread ? W / 2 : 0; // the spine: the turning page's left edge
    const pw = W - x0; // the turning page's width
    sheet.style.clipPath = '';
    under.style.clipPath = spread ? polygon(toLocal(placement(under), rect(x0, W, H))) : '';
    under.style.zIndex = '1';
    turnPaper.style.zIndex = '2';
    sheet.style.zIndex = '3';
    const cy = Math.max(0, Math.min(H, y == null ? H * 0.9 : y));
    const c = Object.assign(placement(sheet), {
      dir, W, H, cy, x0, pw, spread, sheet, under,
      flat: { x: W, y: cy }, // the corner where it lies
      turned: { x: x0 - pw, y: cy }, // all the way over: the fold is at the spine
      back: spread ? copyLayer(under, dir > 0 ? contentRanges() : leaving.ranges) : null,
      P: null,
    });
    if (c.back) {
      Object.assign(c.back.el.style, { zIndex: '6', transformOrigin: '0 0' });
      paintRanges(c.back.ranges);
    }
    curlFlap.classList.toggle('mg-spread', spread);
    turnPaper.hidden = curlShade.hidden = curlFlap.hidden = false;
    curlGloss.hidden = !spread;
    drawCurl(c, dir > 0 ? c.flat : c.turned);
    return c;
  }

  /** Where an element is drawn: its box in the pager, and how far its pages are slid along. */
  function placement(el) {
    const t = getComputedStyle(el).transform;
    return { left: el.offsetLeft, top: el.offsetTop, tx: t && t !== 'none' ? new DOMMatrixReadOnly(t).m41 : 0 };
  }

  /** Screen points in an element's own coordinates (where its clip-path is drawn). */
  function toLocal(at, points) {
    return points.map(([x, y]) => [x - at.left - at.tx, y - at.top]);
  }

  function rect(x0, x1, H) {
    return [[x0, 0], [x1, 0], [x1, H], [x0, H]];
  }

  /** Where the corner is during a drag: forward it follows the finger; back, the page comes in from
   *  its turned-over place, which for a single page is beyond the left edge, so it moves twice as fast
   *  there and a drag across the screen lays it flat. */
  function curlPoint(c, dx, dy) {
    // Pulled back the other way, the page only lies flat (or stays turned): it can't go past either.
    if (c.dir > 0) return { x: c.flat.x + Math.min(dx, 0), y: c.cy + dy };
    return { x: c.turned.x + (2 * c.pw / c.W) * Math.max(dx, 0), y: c.cy + dy };
  }

  /** Draws the page with its corner at P. The fold is the line halfway between where the corner
   *  lies and P, at right angles to the line joining them. In a frame on the fold (a: across it,
   *  towards the corner; b: along it), the page beyond the fold is mirrored onto the near side. */
  function drawCurl(c, P0) {
    const { W, H, cy, x0, pw } = c;
    // The page is held at the spine: its corner can't be pulled farther from the spine than the page is wide.
    let px = P0.x;
    let py = P0.y;
    const reachFromSpine = Math.hypot(px - x0, py - cy);
    if (reachFromSpine > pw) {
      px = x0 + (px - x0) * pw / reachFromSpine;
      py = cy + (py - cy) * pw / reachFromSpine;
    }
    c.P = { x: px, y: py };
    let ux = W - px;
    let uy = cy - py;
    const len = Math.hypot(ux, uy);
    if (len < 1) {
      c.sheet.style.clipPath = '';
      turnPaper.style.clipPath = '';
      curlShade.style.visibility = curlFlap.style.visibility = curlGloss.style.visibility = 'hidden';
      if (c.back) c.back.el.style.visibility = 'hidden';
      return;
    }
    curlShade.style.visibility = curlFlap.style.visibility = curlGloss.style.visibility = '';
    ux /= len;
    uy /= len;
    const mx = (W + px) / 2;
    const my = (cy + py) / 2;
    const toFrame = ([x, y]) => [(x - mx) * ux + (y - my) * uy, (y - my) * ux - (x - mx) * uy];
    const toScreen = ([a, b]) => [mx + a * ux - b * uy, my + a * uy + b * ux];
    const page = rect(x0, W, H).map(toFrame);
    const lying = clipHalf(page, false).map(toScreen);
    const folded = clipHalf(page, true);

    turnPaper.style.clipPath = polygon(lying);
    // In a spread the sheet's left page stays where it is, beside what is left of its right page.
    c.sheet.style.clipPath = c.spread
      ? shapes([rect(0, x0, H), lying].map((points) => toLocal(c, points)))
      : polygon(toLocal(c, lying));

    let reach = 0;
    for (const [a] of folded) reach = Math.max(reach, a);
    const span = W + H; // along the fold, enough to cross the screen either way
    // The flap reaches a hair past the fold: edges meeting exactly on it leave a seam that shows the
    // text beneath, a dotted line along the fold.
    const SEAM = 1.5;
    const flapClip = polygon(folded.map(([a, b]) => [reach - a + (a < 0.01 ? SEAM : 0), b + span]));
    placeOnFold(curlFlap, ux, uy, mx, my, -reach, -span, reach + SEAM, 2 * span);
    curlFlap.style.clipPath = flapClip;
    const shade = Math.min(90, Math.max(10, reach * 0.55));
    placeOnFold(curlShade, ux, uy, mx, my, 0, -span, shade, 2 * span);
    curlShade.style.clipPath = polygon(folded.map(([a, b]) => [a, b + span]));
    // A sliver of a fold casts almost no shadow.
    curlShade.style.opacity = String(Math.min(1, reach / 60));

    if (c.back) {
      placeOnFold(curlGloss, ux, uy, mx, my, -reach, -span, reach + SEAM, 2 * span);
      curlGloss.style.clipPath = flapClip;
      // The shading goes as the page lands, so the new left page arrives plain.
      const fromTurned = Math.hypot(px - c.turned.x, py - cy);
      curlGloss.style.opacity = String(Math.min(1, fromTurned / (0.6 * pw)));
      drawBack(c, ux, uy, mx, my, folded.map(toScreen));
    }
  }

  /** The back of the turning page in a spread: the other spread's left page, carried by the fold.
   *  A point X on the flap shows that spread at M(R(X)), M the mirror about the spine and R the
   *  mirror across the fold; so the copy is drawn through R∘M (two mirrors: a turn, no reversal)
   *  and clipped, in its own coordinates, to M of the folded part of the page. */
  function drawBack(c, ux, uy, mx, my, foldedOnScreen) {
    const b = c.back;
    const X = 2 * c.x0; // M(x, y) = (X - x, y)
    b.el.style.visibility = '';
    b.el.style.clipPath = polygon(toLocal(b, foldedOnScreen.map(([x, y]) => [X - x, y])));
    // R∘M(p) = A p + t, with A a turn through twice the fold's angle.
    const cos2 = 2 * ux * ux - 1;
    const sin2 = 2 * ux * uy;
    const d = mx * ux + my * uy; // the fold's distance from the origin, along u
    const tX = X * (1 - 2 * ux * ux) + 2 * d * ux;
    const tY = -2 * X * ux * uy + 2 * d * uy;
    // The copy's box turns about its own top-left (transform-origin 0 0), where its pages start at
    // (left + tx, top) on screen; so the offset is A·(left + tx, top) + t − (left, top).
    const ox = b.left + b.tx;
    const oy = b.top;
    const eX = cos2 * ox - sin2 * oy + tX - b.left;
    const eY = sin2 * ox + cos2 * oy + tY - b.top;
    b.el.style.transform = `matrix(${cos2},${sin2},${-sin2},${cos2},${eX},${eY})`;
  }

  /** Puts a box on the fold's frame: its top-left at (a0, b0), `w` across the fold and `h` along it. */
  function placeOnFold(el, ux, uy, mx, my, a0, b0, w, h) {
    el.style.width = w + 'px';
    el.style.height = h + 'px';
    el.style.transform = `matrix(${ux},${uy},${-uy},${ux},${mx + a0 * ux - b0 * uy},${my + a0 * uy + b0 * ux})`;
  }

  /** The part of a polygon (in fold coordinates) on one side of the fold. */
  function clipHalf(points, beyond) {
    const out = [];
    const inside = (p) => (beyond ? p[0] >= 0 : p[0] <= 0);
    for (let i = 0; i < points.length; i++) {
      const p = points[i];
      const q = points[(i + 1) % points.length];
      if (inside(p)) out.push(p);
      if (inside(p) !== inside(q)) {
        const t = p[0] / (p[0] - q[0]);
        out.push([0, p[1] + t * (q[1] - p[1])]);
      }
    }
    return out;
  }

  /** Several polygons as one clip-path (their union: none overlap, all wind the same way). */
  function shapes(list) {
    const parts = list.filter((p) => p.length >= 3)
      .map((p) => 'M' + p.map(([x, y]) => `${x.toFixed(1)} ${y.toFixed(1)}`).join('L') + 'Z');
    return parts.length ? `path('${parts.join(' ')}')` : 'polygon(0 0, 0 0, 0 0)';
  }

  function polygon(points) {
    if (points.length < 3) return 'polygon(0 0, 0 0, 0 0)';
    return `polygon(${points.map(([x, y]) => `${x.toFixed(1)}px ${y.toFixed(1)}px`).join(',')})`;
  }

  /** A jump to somewhere else (Contents, a highlight, a link, Back) fades from the page as it was:
   *  `go` puts the new place on screen under a copy of the old one, which then fades away. With
   *  Reduce Motion, or while a turn is being dragged, the page just changes. */
  function crossFade(go) {
    if (!S.path || reduceMotion.matches || S.deferred || S.busy) return go();
    if (S.anim) S.anim.finishNow();
    const cover = coverScreen();
    S.cut = true; // the fade is the movement: jumps under it go straight there
    let out;
    try { out = go(); } finally { S.cut = false; }
    requestAnimationFrame(() => requestAnimationFrame(() => {
      cover.el.style.transition = 'opacity 220ms ease-out';
      cover.el.style.opacity = '0';
      setTimeout(() => { cover.el.remove(); unpaintRanges(cover.ranges); }, 260);
    }));
    return out;
  }

  /** The screen as it is, on paper, fixed over everything: a copy of #content where it is drawn. */
  function coverScreen() {
    const cover = document.createElement('div');
    cover.className = 'mg-cover';
    cover.setAttribute('aria-hidden', 'true');
    const rect = content.getBoundingClientRect();
    const layer = copyLayer(content, contentRanges());
    if (!paged()) {
      // In scroll mode #content sits in the page's flow: the copy is pinned where it shows now.
      Object.assign(layer.el.style, {
        position: 'absolute', left: rect.left + 'px', top: rect.top + 'px', width: rect.width + 'px',
        margin: '0', boxSizing: 'border-box', transform: 'none',
      });
    }
    cover.append(layer.el);
    document.body.append(cover);
    paintRanges(layer.ranges);
    return { el: cover, ranges: layer.ranges };
  }

  /** A fade: the copy of the page being left, on paper, over the page coming; finishTurn fades both. */
  function startFade(leaving) {
    leaving.el.style.zIndex = '3';
    content.style.zIndex = '1';
    turnPaper.style.zIndex = '2';
    turnPaper.style.clipPath = '';
    turnPaper.style.transition = leaving.el.style.transition = 'none';
    turnPaper.style.opacity = leaving.el.style.opacity = '1';
    turnPaper.hidden = false;
  }

  /** The turn is over: its layers go, and the copy of the old page with its highlights. */
  function releaseLayers(turn) {
    signalTurn(false);
    for (const el of curlLayers) {
      el.hidden = true;
      el.style.clipPath = '';
      el.style.opacity = '';
      el.style.transition = '';
    }
    content.style.clipPath = '';
    content.style.zIndex = '';
    turn.leaving.el.remove();
    unpaintRanges(turn.leaving.ranges);
    const back = turn.curl && turn.curl.back;
    if (back) {
      back.el.remove();
      unpaintRanges(back.ranges);
    }
    curlFlap.classList.remove('mg-spread');
  }


  /** A copy of the page on screen, laid over it, to leave while the next document comes in. It keeps
   *  the id so the reader styles apply; it comes after #content, so getElementById still finds the
   *  original. Its highlights are copied too (they are ranges in the original, not marks in the text). */
  function copyVisiblePage() {
    const { el, ranges } = copyLayer(content, contentRanges());
    return { el, page: S.page, ranges };
  }

  /** The highlights on #content, as copyLayer takes them. */
  function contentRanges() {
    const out = [];
    if (!highlightsSupported()) return out;
    for (const a of S.annotations) {
      const range = S.ranges.get(a.id);
      if (!range) continue;
      out.push({ name: 'mg-' + (a.color || 'yellow'), range });
      if (a.note) out.push({ name: 'mg-note', range });
    }
    return out;
  }

  /** A copy of `src` (#content or a copy of it), drawn where it is, with its highlights' ranges
   *  mapped into the copy (painted by whoever shows it, see paintRanges). */
  function copyLayer(src, ranges) {
    const at = placement(src);
    const copy = src.cloneNode(true);
    copy.setAttribute('aria-hidden', 'true');
    copy.style.pointerEvents = 'none';
    copy.style.transition = 'none';
    copy.style.clipPath = '';
    copy.style.transform = `translate3d(${at.tx}px,0,0)`;
    const mapped = [];
    for (const { name, range } of ranges) {
      const r = mapRange(range, src, copy);
      if (r) mapped.push({ name, range: r });
    }
    src.after(copy);
    return Object.assign(at, { el: copy, ranges: mapped });
  }

  function mapRange(range, from, to) {
    const start = mapNode(range.startContainer, from, to);
    const end = mapNode(range.endContainer, from, to);
    if (!start || !end) return null;
    const r = document.createRange();
    try {
      r.setStart(start, range.startOffset);
      r.setEnd(end, range.endOffset);
    } catch (e) { return null; }
    return r;
  }

  /** The node in `to` at the same place as `node` in `from` (a clone has the same tree). */
  function mapNode(node, from, to) {
    const path = [];
    for (let n = node; n !== from; n = n.parentNode) {
      if (!n || !n.parentNode) return null;
      path.push(Array.prototype.indexOf.call(n.parentNode.childNodes, n));
    }
    let out = to;
    for (let i = path.length - 1; i >= 0; i--) {
      out = out.childNodes[path[i]];
      if (!out) return null;
    }
    return out;
  }

  /** A clip-path for #content (or its copy) that shows page `page` (one viewport-wide spread) only. */
  function pageClip(page) {
    const x = page * S.stride - content.offsetLeft;
    const top = -content.offsetTop;
    const bottom = window.innerHeight - content.offsetTop;
    return `polygon(${x}px ${top}px, ${x + S.stride}px ${top}px, ${x + S.stride}px ${bottom}px, ${x}px ${bottom}px)`;
  }

  /** A page forward (dir > 0) or back, from a hardware keyboard. Scroll mode moves a screenful; past
   *  either end of the document it goes on to the next or previous one, as turning a page does. */
  function turnPage(dir) {
    if (S.fragmentMode) return;
    if (paged()) { if (dir > 0) nextPage(); else prevPage(); return; }
    const max = document.documentElement.scrollHeight - window.innerHeight;
    if (dir > 0 && window.scrollY >= max - 2) { if (!advance(1)) post('edge', { dir: 'next' }); return; }
    if (dir < 0 && window.scrollY <= 2) { if (!advance(-1)) post('edge', { dir: 'prev' }); return; }
    const step = Math.max(80, window.innerHeight - readerTop() - insets().bottom - 48);
    window.scrollBy({ top: dir * step, behavior: scrollBehavior() });
  }

  // With the page focused (after a tap), keys arrive here rather than at the app's own shortcuts.
  document.addEventListener('keydown', (e) => {
    if (S.fragmentMode || e.metaKey || e.ctrlKey || e.altKey || e.isComposing) return;
    const key = e.key;
    let dir = 0;
    if (key === 'ArrowRight' || key === 'ArrowDown' || key === 'PageDown') dir = 1;
    else if (key === 'ArrowLeft' || key === 'ArrowUp' || key === 'PageUp') dir = -1;
    else if (key === ' ') dir = e.shiftKey ? -1 : 1;
    if (!dir || (e.shiftKey && key !== ' ')) return; // Shift-arrows extend a selection
    e.preventDefault();
    turnPage(dir);
  });

  // The rest of a touch is heard on the element it started on, not on the pager: a drag into a
  // neighbour document replaces the page under the finger, and WebKit then sends the touch's moves
  // and its end only to that (now detached) element.
  let touch = null;
  pager.addEventListener('touchstart', (e) => {
    S.selectionWasActive = hasSelection();
    if (touch) endTouchListeners(touch);
    touch = null;
    if (!paged() || e.touches.length !== 1) return;
    // A new touch completes the turn still playing. That can take the element under the finger
    // away, and WebKit then sends no click, so onTouchEnd handles such a tap itself.
    const interrupted = !!S.anim;
    if (S.anim) S.anim.finishNow();
    if (S.busy) return;
    const t = e.touches[0];
    touch = { x: t.clientX, y: t.clientY, time: Date.now(), dx: 0, dy: 0, active: false, target: e.target, interrupted };
    e.target.addEventListener('touchmove', onTouchMove, { passive: false });
    e.target.addEventListener('touchend', onTouchEnd);
    e.target.addEventListener('touchcancel', onTouchCancel);
  }, { passive: true });

  function endTouchListeners(t) {
    t.target.removeEventListener('touchmove', onTouchMove, { passive: false });
    t.target.removeEventListener('touchend', onTouchEnd);
    t.target.removeEventListener('touchcancel', onTouchCancel);
  }

  function onTouchMove(e) {
    if (!touch || hasSelection()) return;
    const t = e.touches[0];
    const dx = t.clientX - touch.x;
    const dy = t.clientY - touch.y;
    if (!touch.active && Math.abs(dx) > 10 && Math.abs(dx) > Math.abs(dy) * 1.2) touch.active = true;
    if (!touch.active) return;
    e.preventDefault();
    touch.dx = dx;
    touch.dy = dy;
    const style = turnStyle();
    if (style === 'curl' || style === 'fade') { dragTurn(touch, dx, dy, style); return; }
    if (touch.peek) { followAdvance(touch.peek, dx); return; }
    // Pulling past either end brings the neighbour document in under the finger, if there is one.
    const dir = dx < 0 && S.page === S.pageCount - 1 ? 1 : dx > 0 && S.page === 0 ? -1 : 0;
    if (dir && neighbour(dir) && paged() && !reduceMotion.matches) {
      touch.peek = beginAdvance(dir);
      followAdvance(touch.peek, dx);
      return;
    }
    // Past either end the page only gives a little, unless a neighbour document follows it.
    const atEdge = (dx > 0 && S.page === 0 && !neighbour(-1)) || (dx < 0 && S.page === S.pageCount - 1 && !neighbour(1));
    setTranslate(-S.page * S.stride + (atEdge ? dx * 0.35 : dx), false);
  }

  /** A curl follows the finger from the first move; a fade waits for the finger to let go. The page
   *  turning is chosen by the first direction of the drag: left turns forward, right turns back. */
  function dragTurn(t, dx, dy, style) {
    if (style === 'fade') return;
    if (!t.turn && !t.peek && !t.stuck) {
      const dir = dx < 0 ? 1 : -1;
      const inside = dir > 0 ? S.page < S.pageCount - 1 : S.page > 0;
      if (inside) t.turn = beginTurn(dir, t.y);
      else if (neighbour(dir)) t.peek = beginAdvance(dir, t.y);
      else t.stuck = true; // nothing that way: the page stays, and letting go asks Swift (see onTouchEnd)
    }
    const c = (t.turn || t.peek || {}).curl;
    if (c) drawCurl(c, curlPoint(c, dx, dy));
  }

  function onTouchEnd() {
    if (!touch) return;
    const { x, dx, active, time, peek, turn, stuck, y, interrupted } = touch;
    endTouchListeners(touch);
    touch = null;
    if (!active) {
      if (interrupted) tapAfterTurn(x, y);
      return;
    }
    S.suppressClick = true;
    setTimeout(() => { S.suppressClick = false; }, 350);
    const fast = Date.now() - time < 300 && Math.abs(dx) > 25;
    if (turn || peek) {
      const pull = (turn || peek).dir > 0 ? -dx : dx;
      const commit = pull > 60 || (fast && pull > 0);
      if (turn) endTurn(turn, commit, false);
      else endAdvance(peek, commit, dx);
      return;
    }
    if (stuck || turnStyle() === 'fade') {
      if (dx < -60 || (fast && dx < 0)) nextPage(y);
      else if (dx > 60 || (fast && dx > 0)) prevPage(y);
      return;
    }
    if (dx < -60 || (fast && dx < 0)) nextPage();
    else if (dx > 60 || (fast && dx > 0)) prevPage();
    else setTranslate(-S.page * S.stride, true);
  }

  /** A tap that landed while a turn was playing: the edges turn on at once, as they would have
   *  done with the click WebKit drops, and a click that does arrive is ignored. */
  function tapAfterTurn(x, y) {
    S.suppressClick = true;
    setTimeout(() => { S.suppressClick = false; }, 350);
    S.edgeTaps = []; // this tap has turned already: a dblclick after it adds nothing
    const at = x / window.innerWidth;
    if (at < 0.28) prevPage(y);
    else if (at > 0.72) nextPage(y);
  }

  // The system can take a touch over (an edge gesture, say): the page goes back to where it was.
  function onTouchCancel() {
    if (!touch) return;
    endTouchListeners(touch);
    if (touch.turn) endTurn(touch.turn, false, false);
    else if (touch.peek) endAdvance(touch.peek, false, touch.dx);
    else if (touch.active && turnStyle() !== 'curl' && turnStyle() !== 'fade') setTranslate(-S.page * S.stride, true);
    touch = null;
  }

  // ------------------------------------------------------------- annotations

  function hasSelection() {
    const sel = window.getSelection();
    return !!sel && !sel.isCollapsed && sel.rangeCount > 0 && content.contains(sel.anchorNode);
  }

  let selTimer = 0;
  let lastSel = false;
  document.addEventListener('selectionchange', () => {
    clearTimeout(selTimer);
    selTimer = setTimeout(() => {
      const active = hasSelection();
      if (active !== lastSel) { lastSel = active; post('selection', { active }); }
    }, 120);
  });

  function textIndex() {
    if (S.text) return S.text;
    const nodes = [];
    const starts = [];
    let text = '';
    const walker = document.createTreeWalker(content, NodeFilter.SHOW_TEXT, {
      acceptNode: (n) => (n.parentElement && n.parentElement.closest(FURNITURE) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT),
    });
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      nodes.push(n);
      starts.push(text.length);
      text += n.data;
    }
    S.text = { nodes, starts, text };
    return S.text;
  }

  function offsetOf(container, offset) {
    const r = document.createRange();
    r.setStart(content, 0);
    r.setEnd(container, offset);
    return r.toString().length;
  }

  function pointAt(offset, idx, preferNext) {
    const { nodes, starts } = idx;
    let lo = 0;
    let hi = nodes.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= offset) lo = mid;
      else hi = mid - 1;
    }
    let i = lo;
    if (preferNext) while (i + 1 < nodes.length && starts[i + 1] === offset && nodes[i].data.length + starts[i] === offset) i++;
    return { node: nodes[i], offset: Math.min(offset - starts[i], nodes[i].data.length) };
  }

  function rangeFromOffsets(start, end, idx) {
    if (!idx.nodes.length) return null;
    const a = pointAt(start, idx, true);
    const b = pointAt(end, idx, false);
    const r = document.createRange();
    r.setStart(a.node, a.offset);
    r.setEnd(b.node, b.offset);
    return r;
  }

  function lineOfNode(node) {
    const el = (node.nodeType === 1 ? node : node.parentElement);
    const block = el && el.closest('[data-line]');
    return block ? Number(block.dataset.line) : 0;
  }

  function captureSelection() {
    if (!hasSelection()) return JSON.stringify(null);
    const range = window.getSelection().getRangeAt(0);
    const idx = textIndex();
    const start = offsetOf(range.startContainer, range.startOffset);
    const end = offsetOf(range.endContainer, range.endOffset);
    const quote = idx.text.slice(start, end);
    if (!quote.trim()) return JSON.stringify(null);
    return JSON.stringify({
      quote,
      prefix: idx.text.slice(Math.max(0, start - 32), start),
      suffix: idx.text.slice(end, end + 32),
      line: lineOfNode(range.startContainer),
    });
  }

  function clearSelection() {
    const sel = window.getSelection();
    if (sel) sel.removeAllRanges();
  }

  function commonSuffix(a, b) {
    let n = 0;
    while (n < a.length && n < b.length && a[a.length - 1 - n] === b[b.length - 1 - n]) n++;
    return n;
  }

  function commonPrefix(a, b) {
    let n = 0;
    while (n < a.length && n < b.length && a[n] === b[n]) n++;
    return n;
  }

  function anchor(a, idx) {
    const { text } = idx;
    if (!a.quote) return null;
    let best = -1;
    let bestScore = -Infinity;
    let from = 0;
    for (let guard = 0; guard < 500; guard++) {
      const i = text.indexOf(a.quote, from);
      if (i < 0) break;
      from = i + 1;
      const pre = text.slice(Math.max(0, i - (a.prefix || '').length), i);
      const suf = text.slice(i + a.quote.length, i + a.quote.length + (a.suffix || '').length);
      let score = commonSuffix(pre, a.prefix || '') + commonPrefix(suf, a.suffix || '');
      const line = lineOfNode(pointAt(i, idx, true).node);
      score -= Math.min(Math.abs(line - (a.line || 0)), 200) / 100;
      if (score > bestScore) { bestScore = score; best = i; }
    }
    return best < 0 ? null : rangeFromOffsets(best, best + a.quote.length, idx);
  }

  function highlightsSupported() { return !!(window.CSS && CSS.highlights && window.Highlight); }

  /** WebKit doesn't fully repaint a removed highlight on the composited page layer and leaves its
   *  edges behind; toggling visibility (with a forced style flush) invalidates it all. */
  function repaint() {
    content.style.visibility = 'hidden';
    void content.offsetHeight;
    content.style.visibility = '';
  }

  function blockOf(node) {
    const el = node && (node.nodeType === 1 ? node : node.parentElement);
    return el ? el.closest('[data-line]') : null;
  }

  function paintAnnotations() {
    S.ranges.clear();
    S.marks.clear();
    const unattached = [];
    const paras = {};
    const supported = highlightsSupported();
    if (supported) CSS.highlights.clear();
    const idx = textIndex();
    const groups = {};
    for (const a of S.annotations) {
      const r = anchor(a, idx);
      if (!r) { unattached.push(a.id); continue; }
      paras[a.id] = paraAt(lineOfNode(r.startContainer));
      if (a.kind === 'bookmark') {
        // A bookmark marks the page that starts with its words (see captureBookmark).
        S.marks.set(a.id, { range: r });
        continue;
      }
      S.ranges.set(a.id, r);
      (groups['mg-' + (a.color || 'yellow')] = groups['mg-' + (a.color || 'yellow')] || []).push(r);
      if (a.note) (groups['mg-note'] = groups['mg-note'] || []).push(r);
    }
    if (supported) {
      for (const name of Object.keys(groups)) CSS.highlights.set(name, new Highlight(...groups[name]));
      paintFind();
    }
    repaint();
    return { unattached, paras };
  }

  function setAnnotations(list) {
    S.annotations = list || [];
    const painted = paintAnnotations();
    post('annotationsPainted', painted);
    reportPosition(true, false); // which bookmarks are on screen may have changed
  }

  // ---------------------------------------------------------------- bookmarks

  function liveRects(el) {
    return Array.from(el.getClientRects()).filter((r) => r.width > 0 || r.height > 0);
  }

  /** Bookmarks whose opening words are on the current page (paged) or screen (scroll). */
  function visibleMarks() {
    const out = [];
    if (!S.marks.size) return out;
    const W = window.innerWidth;
    const H = window.innerHeight;
    const inset = insets();
    for (const [id, m] of S.marks) {
      const r = firstRect(m.range);
      if (!r) continue;
      const on = paged()
        ? r.left >= -1 && r.left < W - 1
        : r.bottom > inset.top && r.top < H - inset.bottom;
      if (on) out.push(id);
    }
    return out;
  }

  function updateRibbon(on) {
    if (!on || S.fragmentMode) { ribbon.hidden = true; return; }
    let textRight;
    let height;
    if (paged()) {
      textRight = px(content.style.left) + px(content.style.width);
      height = Math.min(44, Math.max(26, Math.round(px(content.style.top) * 0.55)));
    } else {
      const r = content.getBoundingClientRect();
      textRight = r.right - px(getComputedStyle(content).paddingRight);
      height = insets().top + 36;
    }
    ribbon.style.left = Math.round(textRight + 6) + 'px';
    ribbon.style.height = height + 'px';
    ribbon.hidden = false;
  }

  /** Where the page (paged) or screen (scroll) starts: the text offset of its first word. */
  function pageStartOffset(idx) {
    let x;
    let top;
    if (paged()) {
      x = px(content.style.left) + 2;
      top = px(content.style.top);
    } else {
      const r = content.getBoundingClientRect();
      x = r.left + px(getComputedStyle(content).paddingLeft) + 2;
      top = readerTop();
    }
    const W = window.innerWidth;
    if (document.caretRangeFromPoint) {
      for (let dy = 4; dy < 260; dy += 6) {
        const caret = document.caretRangeFromPoint(x, top + dy);
        if (!caret || caret.startContainer.nodeType !== 3 || !content.contains(caret.startContainer)) continue;
        const parent = caret.startContainer.parentElement;
        if (parent && parent.closest(FIND_SKIP)) continue;
        const k = idx.nodes.indexOf(caret.startContainer);
        if (k < 0) continue;
        let off = idx.starts[k] + caret.startOffset;
        while (off > 0 && !/\s/.test(idx.text[off - 1])) off--; // back to the start of the word
        while (off < idx.text.length && /\s/.test(idx.text[off])) off++;
        if (off >= idx.text.length) continue;
        const probe = rangeFromOffsets(off, off + 1, idx);
        const rect = probe && firstRect(probe);
        if (!rect || rect.top < top - 4) continue; // a line cut off above the page
        if (paged() && (rect.left < -1 || rect.left >= W - 1)) continue;
        return off;
      }
    }
    // Fallback: the first text in the first block on the page.
    const pos = currentPosition() || S.position;
    if (!pos) return -1;
    for (let i = Math.max(0, S.leaves.indexOf(leafForLine(pos.line))); i < S.leaves.length; i++) {
      const walker = document.createTreeWalker(S.leaves[i], NodeFilter.SHOW_TEXT);
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        const k = n.data.trim() ? idx.nodes.indexOf(n) : -1;
        if (k >= 0) return idx.starts[k] + (n.data.length - n.data.trimStart().length);
      }
    }
    return -1;
  }

  /** Anchor for the words starting at a text offset, kept within their block. */
  function anchorAt(start, idx) {
    const block = blockOf(pointAt(start, idx, true).node);
    let blockEnd = idx.text.length;
    if (block) {
      const whole = document.createRange();
      whole.selectNodeContents(block);
      blockEnd = offsetOf(whole.endContainer, whole.endOffset);
    }
    let end = Math.min(blockEnd, start + 64);
    if (end < blockEnd) {
      const space = idx.text.lastIndexOf(' ', end); // don't cut a word in half
      if (space > start + 16) end = space;
    }
    while (end > start && /\s/.test(idx.text[end - 1])) end--;
    if (end <= start) return null;
    return {
      quote: idx.text.slice(start, end),
      prefix: idx.text.slice(Math.max(0, start - 32), start),
      suffix: idx.text.slice(end, end + 32),
      line: block ? Number(block.dataset.line) : 0,
    };
  }

  /** A bookmark marks the page: it is anchored to the first words at the top of the page or screen. */
  function captureBookmark() {
    const idx = textIndex();
    if (!idx.nodes.length) return JSON.stringify(null);
    const start = pageStartOffset(idx);
    return JSON.stringify(start < 0 ? null : anchorAt(start, idx));
  }

  // ------------------------------------------------------------ find in page

  // Case-, accent- and quote-insensitive matching. Each character folds to exactly one character, so
  // offsets in the folded text are offsets in the page text.
  const foldCache = new Map();
  function foldChar(c) {
    let f = foldCache.get(c);
    if (f === undefined) {
      f = c.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
      if (f.length !== 1) { const lower = c.toLowerCase(); f = lower.length === 1 ? lower : c; }
      if (f === '\u2018' || f === '\u2019' || f === '\u02bc') f = "'";
      else if (f === '\u201c' || f === '\u201d') f = '"';
      else if (f === '\u2013' || f === '\u2014') f = '-';
      else if (/\s/.test(f)) f = ' ';
      foldCache.set(c, f);
    }
    return f;
  }

  function foldText(text) {
    let out = '';
    for (let i = 0; i < text.length; i++) out += foldChar(text[i]);
    return out;
  }

  const FIND_LIMIT = 1000;
  // Text that is on the page but isn't reading text: KaTeX's hidden MathML, the code Copy button.
  const FIND_SKIP = '.katex-mathml, .mg-copy, script, style, ' + FURNITURE;

  function firstRect(range) {
    return Array.from(range.getClientRects()).find((r) => r.width > 0 || r.height > 0) || null;
  }

  /** Find, starting from the first match at or after a source line (a search result's line). */
  function findAt(p) { find(p.query, p.line); }

  function find(query, fromLine) {
    const q = foldText(String(query || '').replace(/\s+/g, ' ').trim());
    S.find = null;
    if (!q || !S.path) {
      paintFind();
      repaint();
      post('find', { count: 0, index: -1, more: false });
      return;
    }
    const idx = textIndex();
    if (idx.folded === undefined) idx.folded = foldText(idx.text);
    const ranges = [];
    let more = false;
    for (let from = 0; ;) {
      const i = idx.folded.indexOf(q, from);
      if (i < 0) break;
      from = i + q.length;
      const start = pointAt(i, idx, true).node.parentElement;
      if (start && start.closest(FIND_SKIP)) continue;
      if (ranges.length >= FIND_LIMIT) { more = true; break; }
      const r = rangeFromOffsets(i, i + q.length, idx);
      if (r) ranges.push(r);
    }
    // Start from where the reader is (or the line asked for), not the top of the document.
    let index = -1;
    if (ranges.length) {
      // A match on a paragraph's third source line is in the block that starts on its first.
      let target = fromLine;
      if (typeof fromLine === 'number') {
        let best = -1;
        for (const block of content.querySelectorAll('[data-line]')) {
          const l = Number(block.dataset.line);
          if (l <= fromLine && l > best) best = l;
        }
        if (best >= 0) target = best;
      }
      index = typeof fromLine === 'number'
        ? ranges.findIndex((r) => lineOfNode(r.startContainer) >= target)
        : ranges.findIndex((r) => {
          const rect = firstRect(r);
          return rect && (paged() ? rect.right > 1 : rect.bottom > readerTop());
        });
      if (index < 0) index = 0;
    }
    S.find = { ranges, index, more };
    paintFind();
    repaint();
    if (index >= 0) showMatch();
    post('find', { count: ranges.length, index, more });
  }

  function findStep(dir) {
    const f = S.find;
    if (!f || !f.ranges.length) return;
    f.index = (f.index + (dir < 0 ? -1 : 1) + f.ranges.length) % f.ranges.length;
    paintFind();
    showMatch();
    post('find', { count: f.ranges.length, index: f.index, more: f.more });
  }

  function clearFind() {
    S.find = null;
    paintFind();
    repaint();
  }

  function paintFind() {
    if (!highlightsSupported()) return;
    CSS.highlights.delete('mg-find');
    CSS.highlights.delete('mg-find-current');
    const f = S.find;
    if (!f || !f.ranges.length) return;
    const all = new Highlight(...f.ranges);
    all.priority = 1;
    const current = new Highlight(f.ranges[f.index]);
    current.priority = 2;
    CSS.highlights.set('mg-find', all);
    CSS.highlights.set('mg-find-current', current);
  }

  function showMatch() {
    const f = S.find;
    if (!f || f.index < 0) return;
    const r = f.ranges[f.index];
    const rect = firstRect(r);
    if (!rect) {
      // Inside a table or code block shown as a tap-to-expand card in paged mode: go to the card.
      const hidden = r.startContainer.parentElement && r.startContainer.parentElement.closest('.mg-collapsed');
      const card = hidden && hidden.nextElementSibling;
      if (card && card.classList.contains('mg-card')) goToElement(card, true);
      return;
    }
    if (paged()) {
      const page = pageOfX(rect.left);
      if (page !== S.page) goToPage(page, true);
    } else {
      // Keep the match in the upper part of the screen: the keyboard may cover the lower half.
      const H = window.innerHeight;
      if (rect.top < readerTop() + 24 || rect.bottom > H * 0.55) {
        window.scrollTo({ top: window.scrollY + rect.top - H * 0.3, behavior: scrollBehavior() });
        setTimeout(updatePosition, 400);
      }
    }
  }

  function annotationAt(x, y) {
    if (!S.ranges.size || !document.caretRangeFromPoint) return null;
    const caret = document.caretRangeFromPoint(x, y);
    if (!caret) return null;
    for (const [id, r] of S.ranges) {
      try {
        if (r.comparePoint(caret.startContainer, caret.startOffset) === 0) {
          // make sure the tap is really on the highlighted text, not just past the line end
          for (const rect of r.getClientRects()) {
            if (x >= rect.left - 2 && x <= rect.right + 2 && y >= rect.top - 2 && y <= rect.bottom + 2) return id;
          }
        }
      } catch (e) { /* range detached */ }
    }
    return null;
  }

  function goToAnnotation(id) {
    const animate = !S.cut;
    const behavior = animate ? scrollBehavior() : 'auto';
    const mark = S.marks.get(id);
    if (mark) {
      const rect = firstRect(mark.range);
      if (!rect) return;
      if (paged()) goToPage(pageOfX(rect.left), animate);
      else {
        window.scrollTo({ top: window.scrollY + rect.top - readerTop() - 4, behavior });
        setTimeout(updatePosition, animate ? 400 : 0);
      }
      return;
    }
    const r = S.ranges.get(id);
    if (!r) return;
    const rect = r.getClientRects()[0];
    if (!rect) return;
    if (paged()) goToPage(pageOfX(rect.left), animate);
    else window.scrollTo({ top: window.scrollY + rect.top - window.innerHeight * 0.3, behavior });
    setTimeout(updatePosition, animate ? 400 : 0);
  }

  // ------------------------------------------------------------------- taps

  document.addEventListener('click', (e) => {
    if (S.fragmentMode) return;
    if (S.suppressClick) return;
    if (S.selectionWasActive) { S.selectionWasActive = false; return; }

    // A footnote open: taps inside it work as usual; a tap anywhere else only closes it.
    if (!popover.hidden) {
      if (!popover.contains(e.target)) { closePopover(); return; }
      if (e.target.closest('.mg-popover-go')) {
        const id = popover.dataset.target;
        closePopover();
        post('open', { path: S.path, fragment: id, footnote: true });
        return;
      }
    }

    const copy = e.target.closest('.mg-copy');
    if (copy) {
      const code = copy.parentElement.querySelector('code');
      post('copy', { text: code ? code.textContent : '' });
      copy.classList.add('mg-copied');
      setTimeout(() => copy.classList.remove('mg-copied'), 1200);
      return;
    }

    if (e.target.closest('.mg-endpage-next')) { if (!advance(1)) post('edge', { dir: 'next' }); return; }

    if (e.target.closest('.mg-tb-more')) {
      S.metaExpanded = !S.metaExpanded;
      buildTitleBlock();
      relayout();
      return;
    }

    const link = e.target.closest('a');
    if (link) {
      e.preventDefault();
      const href = link.getAttribute('href') || '';
      if (link.closest('.footnote-ref') && href.startsWith('#')) { openFootnote(link, href.slice(1)); return; }
      // The ↩ at the end of a footnote: back to where the reader came from.
      if (link.classList.contains('footnote-backref') && href.startsWith('#')) {
        post('footnoteBack', { fragment: href.slice(1) });
        return;
      }
      if (link.dataset.path) post('open', { path: link.dataset.path, fragment: link.dataset.fragment || '' });
      else if (link.dataset.external) post('external', { url: link.dataset.external });
      else if (link.dataset.fragment !== undefined) post('open', { path: S.path, fragment: link.dataset.fragment });
      else if (link.dataset.missing) post('missingLink', { href });
      else if (href.startsWith('#') && href.length > 1) post('open', { path: S.path, fragment: href.slice(1) });
      return;
    }

    const hit = annotationAt(e.clientX, e.clientY);
    if (hit) { post('annotation', { id: hit }); return; }

    if (popover.contains(e.target)) return;

    const expandable = e.target.closest('.mg-card, .mg-table-wrap, pre.mg-code, img, .mg-math');
    if (expandable) { expand(expandable); return; }

    if (paged()) {
      const x = e.clientX / window.innerWidth;
      const dir = x < 0.28 ? -1 : x > 0.72 ? 1 : 0;
      if (dir) {
        S.edgeTaps = S.edgeTaps.filter((t) => e.timeStamp - t.at < 600).concat({ at: e.timeStamp, dir });
        if (dir > 0) nextPage(e.clientY); else prevPage(e.clientY);
        return;
      }
    }
    // Tapping the title block opens Document info (where its fields are shown or hidden).
    if (e.target.closest('.mg-titleblock')) { post('meta'); return; }
    post('tap');
  });

  // Two quick taps reach the page as one click and a dblclick: the first tap's click never comes.
  // The dblclick turns the page that click would have turned, unless both clicks did arrive.
  document.addEventListener('dblclick', (e) => {
    const recent = S.edgeTaps.filter((t) => e.timeStamp - t.at < 600);
    S.edgeTaps = [];
    if (recent.length !== 1) return;
    if (recent[0].dir > 0) nextPage(e.clientY); else prevPage(e.clientY);
  });

  endcard.addEventListener('click', (e) => {
    e.stopPropagation();
    if (!crossFade(() => advance(1))) post('edge', { dir: 'next' });
  });

  function expand(el) {
    const target = el.mgTarget || el;
    const kind = target.classList.contains('mg-table-wrap') ? 'table'
      : target.matches('pre') ? 'code'
      : target.matches('img') ? 'image' : 'math';
    const clone = target.cloneNode(true);
    clone.classList.remove('mg-collapsed');
    // Where it is on screen, for the viewer to grow out of.
    const r = target.getBoundingClientRect();
    const x = Math.max(0, r.left);
    const y = Math.max(0, r.top);
    post('expand', {
      kind, html: clone.outerHTML, line: Number(target.dataset.line || lineOfNode(target)),
      x, y, width: Math.min(window.innerWidth, r.right) - x, height: Math.min(window.innerHeight, r.bottom) - y,
      screen: window.innerWidth,
    });
  }

  // -------------------------------------------------------- footnote popover

  const popover = document.createElement('div');
  popover.className = 'mg-popover';
  popover.hidden = true;
  popover.setAttribute('role', 'dialog');
  popover.tabIndex = -1;
  document.body.appendChild(popover);

  /** Shows a footnote over the page beside its number, instead of jumping to the end. */
  function openFootnote(link, id) {
    const note = document.getElementById(id);
    if (!note) return;
    const body = el('div', 'mg-popover-body');
    for (const child of note.childNodes) body.append(child.cloneNode(true));
    for (const back of body.querySelectorAll('.footnote-backref')) back.remove();
    for (const marked of body.querySelectorAll('[id]')) marked.removeAttribute('id');
    for (const line of body.querySelectorAll('[data-line]')) line.removeAttribute('data-line');
    const number = link.textContent.replace(/[\[\]]/g, '').trim();
    popover.replaceChildren(el('p', 'mg-popover-label', number ? `Note ${number}` : 'Note'), body);
    const actions = el('div', 'mg-popover-actions');
    const go = el('button', 'mg-popover-go', 'Go to note');
    go.type = 'button';
    actions.append(go);
    popover.append(actions);
    popover.setAttribute('aria-label', number ? `Footnote ${number}` : 'Footnote');
    popover.dataset.target = id;
    popover.hidden = false;
    positionPopover(link);
    popover.focus({ preventScroll: true });
    post('popover', { open: true });
  }

  function positionPopover(anchorEl) {
    const W = window.innerWidth;
    const H = window.innerHeight;
    const inset = insets();
    const margin = 12;
    const width = Math.min(W - margin * 2 - inset.left - inset.right, 440);
    popover.style.width = width + 'px';
    const r = (anchorEl.getClientRects()[0] || anchorEl.getBoundingClientRect());
    let left = Math.min(Math.max(r.left + r.width / 2 - width / 2, margin + inset.left), W - margin - inset.right - width);
    popover.style.left = left + 'px';
    popover.style.top = '0px';
    const h = popover.offsetHeight;
    const below = r.bottom + 8;
    const top = below + h <= H - inset.bottom - margin ? below : Math.max(inset.top + margin, r.top - 8 - h);
    popover.style.top = top + 'px';
  }

  function closePopover() {
    if (popover.hidden) return;
    popover.hidden = true;
    popover.replaceChildren();
    post('popover', { open: false });
  }

  window.addEventListener('scroll', () => { if (!popover.hidden && !S.fragmentMode) closePopover(); }, { passive: true });
  window.addEventListener('resize', closePopover);
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape') closePopover(); });

  // --------------------------------------------------------- fragment mode

  /** Used by the expanded (full-screen) view of a single table / code block / image. */
  function showFragment(p) {
    S.fragmentMode = true;
    applySettings(p.settings);
    html.dataset.mode = 'fragment';
    html.dataset.kind = p.kind || '';
    document.getElementById('vp').setAttribute('content',
      'width=device-width, initial-scale=1, minimum-scale=0.5, maximum-scale=4, user-scalable=yes, viewport-fit=cover');
    content.innerHTML = p.html;
    endcard.hidden = true;
    setFit(!!p.fit);
    // Maths fonts and images change the block's width once they load.
    if (document.fonts) document.fonts.ready.then(fitFragment);
    for (const img of content.querySelectorAll('img')) img.addEventListener('load', fitFragment, { once: true });
  }

  /** Fit to width (expanded view): cells and code lines wrap to the screen (see reader.css), and
   *  a block that still can't fit, such as an equation or a table with many columns, is scaled down. */
  function setFit(on) {
    html.dataset.fit = on ? '1' : '0';
    fitFragment();
    window.scrollTo(0, window.scrollY);
  }

  function fitFragment() {
    const block = content.firstElementChild;
    if (!S.fragmentMode || !block) return;
    block.style.zoom = '';
    if (html.dataset.fit !== '1') return;
    const cs = getComputedStyle(content);
    const room = content.clientWidth - px(cs.paddingLeft) - px(cs.paddingRight);
    const wide = block.scrollWidth;
    if (room > 0 && wide > room + 1) block.style.zoom = String(Math.max(0.25, room / wide));
  }

  window.addEventListener('resize', () => { if (S.fragmentMode) fitFragment(); });

  // ------------------------------------------------------------------- API

  window.margarine = {
    setFolder,
    setNeighbours,
    setInsets,
    render: (p) => crossFade(() => render(p)),
    applySettings,
    setAnnotations,
    captureSelection,
    captureBookmark,
    clearSelection,
    closePopover,
    setMetaPrefs,
    find,
    findAt,
    findStep,
    clearFind,
    goToLine: (line) => crossFade(() => goToLine(line)),
    goToStart: () => crossFade(() => goToStart()),
    goToFragment: (id) => crossFade(() => goToFragment(id)),
    goToAnnotation: (id) => crossFade(() => goToAnnotation(id)),
    goToProgress: (f) => crossFade(() => goToProgress(f)),
    goToPosition: (p) => crossFade(() => restorePosition(p)),
    turnPage,
    showFragment,
    setFit,
    position: () => JSON.stringify(S.position),
  };

  post('ready');
})();
