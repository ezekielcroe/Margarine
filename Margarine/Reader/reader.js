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

  const S = {
    path: null,
    files: P.buildFileIndex([]),
    signals: {},
    settings: { theme: 'light', font: 'serif', size: 19, lineHeight: 1.55, measure: 66, justify: false, mode: 'scroll', spread: true },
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
    lastPosted: '',
    relayoutTimer: 0,
    holdPosition: false,
    suppressClick: false,
    selectionWasActive: false,
    fragmentMode: false,
    insets: { top: 0, bottom: 0, left: 0, right: 0, cutoutTop: 0, cutoutBottom: 0 },
  };

  // ------------------------------------------------------------------ bridge

  function post(type, body) {
    const msg = Object.assign({ type }, body || {});
    try {
      window.webkit.messageHandlers.margarine.postMessage(msg);
    } catch (e) {
      console.log('[margarine]', JSON.stringify(msg));
    }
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
    html.style.setProperty('--size', st.size + 'px');
    html.style.setProperty('--lh', String(st.lineHeight));
    html.style.setProperty('--measure', Math.round(st.measure * st.size * 0.5) + 'px');
    if (S.path) relayout(pos);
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
    for (const img of content.querySelectorAll('img')) {
      img.addEventListener('load', () => relayout(), { once: true });
      img.addEventListener('error', () => img.classList.add('mg-broken-img'), { once: true });
    }
    updateEndcard();
    layout();
    const unattached = paintAnnotations();
    if (p.fragment) goToFragment(p.fragment, false);
    else if (p.atEnd) goToEnd();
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
      unattached,
    });
    if (document.fonts && document.fonts.status !== 'loaded') document.fonts.ready.then(() => relayout());
  }

  function updateEndcard() {
    if (S.next && S.settings.mode === 'scroll') {
      endcard.hidden = false;
      endcard.dataset.label = S.next.title;
    } else endcard.hidden = true;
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
    const W = window.innerWidth;
    const H = window.innerHeight;
    const inset = insets();
    const measure = Math.round(st.measure * st.size * 0.5);

    if (paged()) {
      const spread = st.spread && W >= 640;
      const columns = spread ? 2 : 1;
      // Left and right margins can differ (e.g. the Duo cover screen's side strip). The gap between
      // columns is left + right, so one page turn is always exactly the viewport width.
      const base = W < 500 ? 22 : 36;
      let left = Math.max(base, inset.left);
      let right = Math.max(base, inset.right);
      // Each column is W / columns − (left + right) wide; widen both margins to cap line length.
      const colWidth = () => W / columns - (left + right);
      if (colWidth() > measure) {
        const extra = (colWidth() - measure) / 2;
        left += extra;
        right += extra;
      }
      // Pages start below (and end above) a camera cut-out, so text can run full width beside it.
      const top = Math.max(inset.top + 30, inset.cutoutTop + 10);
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
      S.columns = 1;
      S.pageCount = 1;
      S.page = 0;
    }
    S.leaves = computeLeaves();
    updateEndcard();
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
    content.style.transition = animate ? 'transform 260ms cubic-bezier(.2,.7,.2,1)' : 'none';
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
    if (paged()) {
      const r = el.getClientRects()[0] || el.getBoundingClientRect();
      goToPage(pageOfX(r.left), animate);
    } else {
      const r = el.getBoundingClientRect();
      window.scrollTo({ top: window.scrollY + r.top - readerTop() - 8, behavior: animate ? 'smooth' : 'auto' });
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
    if (paged()) goToPage(S.pageCount - 1, false, true);
    else window.scrollTo(0, document.documentElement.scrollHeight);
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
    };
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
    S.page = Math.max(0, Math.min(p, S.pageCount - 1));
    setTranslate(-S.page * S.stride, animate);
    if (!silent) {
      if (animate) setTimeout(updatePosition, 280);
      else updatePosition();
    }
  }

  function nextPage() {
    if (!paged()) return;
    if (S.page >= S.pageCount - 1) { setTranslate(-S.page * S.stride, true); post('edge', { dir: 'next' }); return; }
    goToPage(S.page + 1, true);
  }

  function prevPage() {
    if (!paged()) return;
    if (S.page <= 0) { setTranslate(0, true); post('edge', { dir: 'prev' }); return; }
    goToPage(S.page - 1, true);
  }

  let touch = null;
  pager.addEventListener('touchstart', (e) => {
    S.selectionWasActive = hasSelection();
    if (!paged() || e.touches.length !== 1) { touch = null; return; }
    const t = e.touches[0];
    touch = { x: t.clientX, y: t.clientY, time: Date.now(), dx: 0, active: false };
  }, { passive: true });

  pager.addEventListener('touchmove', (e) => {
    if (!touch || hasSelection()) return;
    const t = e.touches[0];
    const dx = t.clientX - touch.x;
    const dy = t.clientY - touch.y;
    if (!touch.active && Math.abs(dx) > 10 && Math.abs(dx) > Math.abs(dy) * 1.2) touch.active = true;
    if (!touch.active) return;
    e.preventDefault();
    touch.dx = dx;
    const atEdge = (dx > 0 && S.page === 0) || (dx < 0 && S.page === S.pageCount - 1);
    setTranslate(-S.page * S.stride + (atEdge ? dx * 0.35 : dx), false);
  }, { passive: false });

  pager.addEventListener('touchend', () => {
    if (!touch) return;
    const { dx, active, time } = touch;
    touch = null;
    if (!active) return;
    S.suppressClick = true;
    setTimeout(() => { S.suppressClick = false; }, 350);
    const fast = Date.now() - time < 300 && Math.abs(dx) > 25;
    if (dx < -60 || (fast && dx < 0)) nextPage();
    else if (dx > 60 || (fast && dx > 0)) prevPage();
    else setTranslate(-S.page * S.stride, true);
  });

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
    const walker = document.createTreeWalker(content, NodeFilter.SHOW_TEXT);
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
    for (const el of content.querySelectorAll('.mg-bookmarked')) el.classList.remove('mg-bookmarked');
    const unattached = [];
    const supported = highlightsSupported();
    if (supported) CSS.highlights.clear();
    const idx = textIndex();
    const groups = {};
    for (const a of S.annotations) {
      const r = anchor(a, idx);
      if (!r) { unattached.push(a.id); continue; }
      if (a.kind === 'bookmark') {
        // A bookmark marks its whole block: a ribbon in the margin beside it.
        const block = blockOf(r.startContainer);
        if (block) block.classList.add('mg-bookmarked');
        S.marks.set(a.id, { range: r, block });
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
    return unattached;
  }

  function setAnnotations(list) {
    S.annotations = list || [];
    const unattached = paintAnnotations();
    post('annotationsPainted', { unattached });
    reportPosition(true, false); // which bookmarks are on screen may have changed
  }

  // ---------------------------------------------------------------- bookmarks

  function liveRects(el) {
    return Array.from(el.getClientRects()).filter((r) => r.width > 0 || r.height > 0);
  }

  /** Bookmarks whose block is on the current page (paged) or in view (scroll). */
  function visibleMarks() {
    const out = [];
    if (!S.marks.size) return out;
    const W = window.innerWidth;
    const H = window.innerHeight;
    const inset = insets();
    for (const [id, m] of S.marks) {
      const rects = m.block ? liveRects(m.block) : Array.from(m.range.getClientRects());
      const on = rects.some((r) => paged()
        ? r.right > 1 && r.left < W - 1
        : r.bottom > inset.top + 8 && r.top < H - inset.bottom - 8);
      if (on) out.push(id);
    }
    return out;
  }

  /** Anchor for a bookmark at the reading position: the opening words of the first block there. */
  function captureBookmark() {
    const pos = currentPosition() || S.position;
    if (!pos || !S.leaves.length) return JSON.stringify(null);
    const idx = textIndex();
    for (let i = Math.max(0, S.leaves.indexOf(leafForLine(pos.line))); i < S.leaves.length; i++) {
      const el = S.leaves[i];
      if (!el.textContent.trim()) continue; // images, rules
      const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      let n = walker.nextNode();
      while (n && !n.data.trim()) n = walker.nextNode();
      const k = n ? idx.nodes.indexOf(n) : -1;
      if (k < 0) continue;
      const start = idx.starts[k] + (n.data.length - n.data.trimStart().length);
      const whole = document.createRange();
      whole.selectNodeContents(el);
      const blockEnd = offsetOf(whole.endContainer, whole.endOffset);
      let end = Math.min(blockEnd, start + 80);
      if (end < blockEnd) {
        const space = idx.text.lastIndexOf(' ', end); // don't cut a word in half
        if (space > start + 20) end = space;
      }
      while (end > start && /\s/.test(idx.text[end - 1])) end--;
      return JSON.stringify({
        quote: idx.text.slice(start, end),
        prefix: idx.text.slice(Math.max(0, start - 32), start),
        suffix: idx.text.slice(end, end + 32),
        line: Number(el.dataset.line),
      });
    }
    return JSON.stringify(null);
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
  const FIND_SKIP = '.katex-mathml, .mg-copy, script, style';

  function firstRect(range) {
    return Array.from(range.getClientRects()).find((r) => r.width > 0 || r.height > 0) || null;
  }

  function find(query) {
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
    // Start from where the reader is, not the top of the document.
    let index = -1;
    if (ranges.length) {
      index = ranges.findIndex((r) => {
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
        window.scrollTo({ top: window.scrollY + rect.top - H * 0.3, behavior: 'smooth' });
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
    const mark = S.marks.get(id);
    if (mark) { goToElement(mark.block || mark.range.startContainer.parentElement, true); return; }
    const r = S.ranges.get(id);
    if (!r) return;
    const rect = r.getClientRects()[0];
    if (!rect) return;
    if (paged()) goToPage(pageOfX(rect.left), true);
    else window.scrollTo({ top: window.scrollY + rect.top - window.innerHeight * 0.3, behavior: 'smooth' });
    setTimeout(updatePosition, 400);
  }

  // ------------------------------------------------------------------- taps

  document.addEventListener('click', (e) => {
    if (S.fragmentMode) return;
    if (S.suppressClick) return;
    if (S.selectionWasActive) { S.selectionWasActive = false; return; }

    const copy = e.target.closest('.mg-copy');
    if (copy) {
      const code = copy.parentElement.querySelector('code');
      post('copy', { text: code ? code.textContent : '' });
      copy.classList.add('mg-copied');
      setTimeout(() => copy.classList.remove('mg-copied'), 1200);
      return;
    }

    const link = e.target.closest('a');
    if (link) {
      e.preventDefault();
      if (link.dataset.path) post('open', { path: link.dataset.path, fragment: link.dataset.fragment || '' });
      else if (link.dataset.external) post('external', { url: link.dataset.external });
      else if (link.dataset.fragment !== undefined) post('open', { path: S.path, fragment: link.dataset.fragment });
      else if (link.dataset.missing) post('missingLink', { href: link.getAttribute('href') || '' });
      return;
    }

    const hit = annotationAt(e.clientX, e.clientY);
    if (hit) { post('annotation', { id: hit }); return; }

    const expandable = e.target.closest('.mg-card, .mg-table-wrap, pre.mg-code, img, .mg-math');
    if (expandable) { expand(expandable); return; }

    if (paged()) {
      const x = e.clientX / window.innerWidth;
      if (x < 0.28) { prevPage(); return; }
      if (x > 0.72) { nextPage(); return; }
    }
    post('tap');
  });

  endcard.addEventListener('click', (e) => {
    e.stopPropagation();
    post('edge', { dir: 'next' });
  });

  function expand(el) {
    const target = el.mgTarget || el;
    const kind = target.classList.contains('mg-table-wrap') ? 'table'
      : target.matches('pre') ? 'code'
      : target.matches('img') ? 'image' : 'math';
    const clone = target.cloneNode(true);
    clone.classList.remove('mg-collapsed');
    post('expand', { kind, html: clone.outerHTML, line: Number(target.dataset.line || lineOfNode(target)) });
  }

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
  }

  // ------------------------------------------------------------------- API

  window.margarine = {
    setFolder,
    setInsets,
    render,
    applySettings,
    setAnnotations,
    captureSelection,
    captureBookmark,
    clearSelection,
    find,
    findStep,
    clearFind,
    goToLine,
    goToFragment,
    goToAnnotation,
    goToPosition: (p) => restorePosition(p),
    nextPage,
    prevPage,
    showFragment,
    position: () => JSON.stringify(S.position),
  };

  post('ready');
})();
