/*
 * Margarine rendering pipeline: detect flavour → repair → render.
 *
 * Everything here is rules-based and never rewrites the source text: repairs are
 * implemented as parser rules so every rendered block keeps its original source
 * line (data-line), which reading positions and annotations rely on.
 *
 * Exposes globalThis.MargarinePlugins = { render, detectFlavour, buildFileIndex, slugify }.
 */
(function (root) {
  'use strict';

  const FLAVOURS = ['gfm', 'obsidian', 'chat', 'commonmark'];
  const FLAVOUR_NAMES = {
    gfm: 'GitHub Markdown',
    obsidian: 'Obsidian',
    chat: 'AI chat export',
    commonmark: 'CommonMark (strict)',
  };

  // ---------------------------------------------------------------- helpers

  function escapeHtml(s) {
    return String(s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function slugify(text) {
    return String(text)
      .trim()
      .toLowerCase()
      .replace(/<[^>]*>/g, '')
      .replace(/[^\p{L}\p{N}\s_-]/gu, '')
      .replace(/\s+/g, '-');
  }

  function lineText(state, line) {
    return state.src.slice(state.bMarks[line] + state.tShift[line], state.eMarks[line]);
  }

  function stripCode(src) {
    return src
      .replace(/^(`{3,}|~{3,})[^\n]*\n[\s\S]*?^\1[ \t]*$/gm, '')
      .replace(/`[^`\n]+`/g, '');
  }

  // ------------------------------------------------------------ file index

  const MD_EXT = /\.(md|markdown|mdown|mkd|mkdn)$/i;

  function buildFileIndex(paths) {
    const exact = new Set();
    const lower = new Map();
    const byName = new Map();
    for (const p of paths || []) {
      exact.add(p);
      const l = p.toLowerCase();
      if (!lower.has(l)) lower.set(l, p);
      const base = l.split('/').pop();
      for (const key of new Set([base, base.replace(MD_EXT, '')])) {
        const prev = byName.get(key);
        if (!prev || p.length < prev.length) byName.set(key, p);
      }
    }
    return { exact, lower, byName };
  }

  function resolveRelative(fromPath, target) {
    const parts = target.startsWith('/') ? [] : (fromPath || '').split('/').slice(0, -1);
    for (const seg of target.replace(/^\/+/, '').split('/')) {
      if (seg === '' || seg === '.') continue;
      if (seg === '..') {
        if (!parts.length) return null;
        parts.pop();
      } else parts.push(seg);
    }
    return parts.join('/');
  }

  /** Returns { path, fixed } where fixed = resolved only via case-insensitive match. */
  function lookupPath(index, path) {
    if (!index || path == null) return null;
    const candidates = MD_EXT.test(path) || /\.[a-z0-9]{2,5}$/i.test(path) ? [path] : [path, path + '.md'];
    for (const c of candidates) if (index.exact.has(c)) return { path: c, fixed: false };
    for (const c of candidates) {
      const hit = index.lower.get(c.toLowerCase());
      if (hit) return { path: hit, fixed: true };
    }
    return null;
  }

  function safeDecode(s) {
    try { return decodeURIComponent(s); } catch (e) { return s; }
  }

  function splitHref(href) {
    const i = href.indexOf('#');
    return i < 0 ? [href, ''] : [href.slice(0, i), href.slice(i + 1)];
  }

  // ------------------------------------------------------- flavour detection

  function detectFlavour(src, signals) {
    const s = stripCode(src);
    const count = (re, cap) => Math.min((s.match(re) || []).length, cap);
    const scores = { gfm: 0, obsidian: 0, chat: 0 };
    const reasons = { gfm: [], obsidian: [], chat: [] };

    if (signals && signals.obsidian) {
      scores.obsidian += 5;
      reasons.obsidian.push('The folder contains an .obsidian settings folder');
    }
    const wiki = count(/\[\[[^\]\n]+\]\]/g, 4);
    if (wiki) { scores.obsidian += wiki; reasons.obsidian.push(`[[wiki-links]] (${wiki}${wiki === 4 ? '+' : ''})`); }
    const mark = count(/(^|[^=])==[^=\s](?:[^=\n]*[^=\s])?==(?!=)/g, 2);
    if (mark) { scores.obsidian += mark; reasons.obsidian.push('==highlight== syntax'); }
    const cmt = count(/%%[\s\S]*?%%/g, 2);
    if (cmt) { scores.obsidian += cmt; reasons.obsidian.push('%%comments%%'); }
    if (/^---\r?\n[\s\S]*?^(aliases|cssclasses?):/m.test(src)) {
      scores.obsidian += 1; reasons.obsidian.push('Obsidian frontmatter keys');
    }

    const display = count(/^[ \t]*\\\[[ \t]*$|\\\[[^\n]+?\\\]/gm, 3);
    const inline = count(/\\\([^\n]*?(\\[a-zA-Z]+|[_^=])[^\n]*?\\\)/g, 3);
    if (display) { scores.chat += display * 2; reasons.chat.push('\\[ … \\] display maths'); }
    if (inline) { scores.chat += inline; reasons.chat.push('\\( … \\) inline maths'); }

    let flavour = 'gfm';
    let best = 1; // must reach 2 to beat the default
    for (const f of ['obsidian', 'chat']) if (scores[f] > best) { best = scores[f]; flavour = f; }
    const confidence = flavour === 'gfm' ? 'default' : best >= 5 ? 'strong' : 'likely';
    if (flavour === 'gfm') reasons.gfm.push('No flavour-specific syntax found, so standard GitHub Markdown is used');
    return { flavour, confidence, reasons: reasons[flavour], scores };
  }

  // ----------------------------------------------------------------- plugins

  const TAGGED = new Set(['paragraph_open', 'heading_open', 'blockquote_open', 'list_item_open', 'table_open', 'hr']);

  function dataLinesPlugin(md) {
    md.core.ruler.push('mg_data_lines', (state) => {
      for (const t of state.tokens) {
        if (t.map && !t.hidden && TAGGED.has(t.type)) t.attrSet('data-line', String(t.map[0]));
      }
    });
  }

  function headingIdsPlugin(md) {
    md.core.ruler.push('mg_heading_ids', (state) => {
      const seen = new Map();
      const headings = [];
      const tk = state.tokens;
      for (let i = 0; i < tk.length; i++) {
        if (tk[i].type !== 'heading_open') continue;
        const inline = tk[i + 1];
        const text = (inline.children || [])
          .filter((c) => c.type === 'text' || c.type === 'code_inline' || c.type === 'math_inline')
          .map((c) => c.content)
          .join('') || inline.content;
        let slug = slugify(text) || 'section';
        const n = seen.get(slug) || 0;
        seen.set(slug, n + 1);
        if (n) slug = `${slug}-${n}`;
        tk[i].attrSet('id', slug);
        headings.push({ level: Number(tk[i].tag.slice(1)), text, id: slug, line: tk[i].map ? tk[i].map[0] : 0 });
      }
      state.env.headings = headings;
    });
  }

  function frontMatterPlugin(md) {
    md.block.ruler.before('table', 'mg_front_matter', (state, startLine, endLine, silent) => {
      if (startLine !== 0 || state.blkIndent !== 0) return false;
      const fence = lineText(state, 0).trim();
      if (fence !== '---' && fence !== '+++') return false;
      let end = 1;
      for (; end < endLine; end++) {
        const t = lineText(state, end).trim();
        if (t === fence || (fence === '---' && t === '...')) break;
      }
      if (end >= endLine) return false;
      if (silent) return true;
      const token = state.push('front_matter', '', 0);
      token.hidden = true;
      token.block = true;
      token.map = [0, end + 1];
      token.content = state.getLines(1, end, 0, false);
      state.env.frontMatter = token.content;
      state.env.frontMatterFormat = fence === '+++' ? 'toml' : 'yaml';
      state.line = end + 1;
      return true;
    });
    md.renderer.rules.front_matter = () => '';
  }

  // ------------------------------------------------------------ front matter

  /*
   * A deliberately small YAML reader for front matter: plain and quoted scalars, flow lists and maps,
   * block lists (of scalars or maps), one level of nested maps, and | / > block text. No anchors,
   * tags or type coercion beyond true/false: everything else is text. Lines it can't place are left
   * out and flagged, so a broken block never stops the document; the raw text is always available.
   */
  function parseYAML(text) {
    const lines = String(text || '').replace(/\t/g, '  ').split(/\r?\n/);
    const fields = [];
    let partial = false;
    const indentOf = (l) => l.length - l.trimStart().length;
    const blank = (l) => !l.trim() || /^\s*#/.test(l);
    let i = 0;
    while (i < lines.length) {
      const line = lines[i];
      if (blank(line)) { i++; continue; }
      const m = indentOf(line) === 0 && /^("(?:[^"\\]|\\.)*"|'(?:[^']|'')*'|[^:#\s][^:]*?)\s*:(?:\s+(.*))?$/.exec(line);
      if (!m) { partial = true; i++; continue; }
      const key = unquote(m[1]);
      const rest = stripComment(m[2] || '');
      i++;
      // the indented lines that belong to this key
      const body = [];
      while (i < lines.length && (blank(lines[i]) || indentOf(lines[i]) > 0 || /^-(\s|$)/.test(lines[i]))) {
        if (/^-(\s|$)/.test(lines[i]) && rest && !/^[|>]/.test(rest)) break;
        body.push(lines[i]);
        i++;
      }
      let value;
      if (/^[|>][+-]?\d*$/.test(rest)) {
        const kept = body.filter((l, k) => l.trim() || k < body.length - 1);
        const ind = Math.min(...kept.filter((l) => l.trim()).map(indentOf), 1e9);
        const raw = kept.map((l) => l.slice(Math.min(ind, indentOf(l) || ind)));
        value = rest[0] === '|' ? raw.join('\n').trim() : raw.join('\n').replace(/([^\n])\n(?=[^\n])/g, '$1 ').trim();
      } else if (rest) {
        // a plain value may run on over indented lines
        // (a line that looks like a key or list item isn't part of it: flagged instead)
        const more = body.filter((l) => !blank(l)).map((l) => l.trim());
        const continues = more.length && !/^["'[{]/.test(rest) && !more.some((l) => /^[:?-](\s|$)|:(\s|$)/.test(l));
        if (more.length && !continues) partial = true;
        value = scalarOrFlow(continues ? [rest, ...more].join(' ') : rest);
      } else {
        const content = body.filter((l) => !blank(l));
        if (!content.length) value = '';
        else if (/^\s*-(\s|$)/.test(content[0])) value = blockList(content);
        else value = blockMap(content);
        if (value === undefined) { partial = true; value = content.map((l) => l.trim()).join(' '); }
      }
      fields.push({ key, value });
    }
    return { fields, partial };

    function blockList(content) {
      const base = indentOf(content[0]);
      const items = [];
      let cur = null;
      for (const l of content) {
        const ind = indentOf(l);
        const item = ind === base && /^\s*-(?:\s+(.*))?$/.exec(l);
        if (item) {
          const v = stripComment(item[1] || '');
          const kv = /^([^:#\s][^:]*?)\s*:\s+(.*)$/.exec(v) || /^([^:#\s][^:]*?)\s*:$/.exec(v);
          if (kv && !/^["'[{]/.test(v)) { cur = {}; cur[unquote(kv[1])] = kv[2] !== undefined ? scalarOrFlow(stripComment(kv[2])) : ''; items.push(cur); }
          else { cur = null; items.push(scalarOrFlow(v)); }
        } else if (cur && ind > base) {
          const kv = /^\s*([^:#\s][^:]*?)\s*:(?:\s+(.*))?$/.exec(l);
          if (!kv) return undefined;
          cur[unquote(kv[1])] = scalarOrFlow(stripComment(kv[2] || ''));
        } else return undefined;
      }
      return items;
    }

    function blockMap(content) {
      const base = indentOf(content[0]);
      const out = {};
      for (const l of content) {
        if (indentOf(l) !== base) return undefined;
        const kv = /^\s*([^:#\s][^:]*?)\s*:(?:\s+(.*))?$/.exec(l);
        if (!kv) return undefined;
        out[unquote(kv[1])] = scalarOrFlow(stripComment(kv[2] || ''));
      }
      return out;
    }
  }

  function stripComment(v) {
    v = String(v || '').trim();
    if (/^["']/.test(v)) return v;
    return v.replace(/\s+#.*$/, '').trim();
  }

  function unquote(v) {
    v = String(v).trim();
    if (v.length >= 2 && v[0] === '"' && v[v.length - 1] === '"') {
      return v.slice(1, -1).replace(/\\(["\\/nt])/g, (_, c) => ({ n: '\n', t: '\t' }[c] || c));
    }
    if (v.length >= 2 && v[0] === "'" && v[v.length - 1] === "'") return v.slice(1, -1).replace(/''/g, "'");
    return v;
  }

  function splitFlow(inner) {
    const parts = [];
    let depth = 0, quote = '', cur = '';
    for (const ch of inner) {
      if (quote) { cur += ch; if (ch === quote) quote = ''; continue; }
      if (ch === '"' || ch === "'") { quote = ch; cur += ch; continue; }
      if (ch === '[' || ch === '{') depth++;
      if (ch === ']' || ch === '}') depth--;
      if (ch === ',' && depth === 0) { parts.push(cur); cur = ''; continue; }
      cur += ch;
    }
    if (cur.trim()) parts.push(cur);
    return parts.map((x) => x.trim()).filter((x) => x !== '');
  }

  function scalarOrFlow(v) {
    v = String(v || '').trim();
    if (v[0] === '[' && v[v.length - 1] === ']') return splitFlow(v.slice(1, -1)).map(scalarOrFlow);
    if (v[0] === '{' && v[v.length - 1] === '}') {
      const out = {};
      for (const part of splitFlow(v.slice(1, -1))) {
        const kv = /^([^:]+?)\s*:\s*(.*)$/.exec(part);
        if (kv) out[unquote(kv[1])] = scalarOrFlow(kv[2]);
      }
      return out;
    }
    if (/^(true|yes)$/i.test(v)) return true;
    if (/^(false|no)$/i.test(v)) return false;
    if (/^(null|~)$/i.test(v)) return '';
    return unquote(v);
  }

  /** Hugo's TOML front matter, the common part: key = value pairs. Tables are skipped and flagged. */
  function parseTOML(text) {
    const fields = [];
    let partial = false;
    let table = '';
    for (const line of String(text || '').split(/\r?\n/)) {
      const t = line.trim();
      if (!t || t[0] === '#') continue;
      const tbl = /^\[+([^\]]+)\]+$/.exec(t);
      if (tbl) { table = tbl[1].trim(); partial = true; continue; }
      const kv = /^("[^"]*"|'[^']*'|[A-Za-z0-9_.-]+)\s*=\s*(.*)$/.exec(t);
      if (!kv || table) { partial = true; continue; }
      let v = kv[2].trim();
      if (!/^["']/.test(v)) v = v.replace(/\s+#.*$/, '');
      fields.push({ key: unquote(kv[1]), value: scalarOrFlow(v.replace(/^"""|"""$/g, '"')) });
    }
    return { fields, partial };
  }

  // Which keys mean what. Several keys can share a role (tags + categories); the page shows a role once.
  const META_ROLES = [
    ['title', ['title']],
    ['subtitle', ['subtitle']],
    ['byline', ['author', 'authors', 'creator', 'creators', 'by']],
    ['date', ['date', 'created', 'published', 'pubdate', 'publishdate', 'created_at', 'date_created', 'creation_date']],
    ['updated', ['updated', 'modified', 'lastmod', 'last_modified', 'updated_at', 'date_modified', 'last_updated']],
    ['description', ['description', 'summary', 'abstract', 'excerpt', 'tldr', 'lede', 'lead']],
    ['tags', ['tags', 'tag', 'keywords', 'categories', 'category', 'topics']],
    ['status', ['status', 'draft', 'state']],
    ['source', ['url', 'source', 'link', 'canonical', 'canonical_url', 'canonicalurl', 'original', 'source_url']],
    ['lang', ['lang', 'language', 'locale']],
    ['dir', ['dir', 'direction']],
    ['aliases', ['aliases', 'alias']],
  ];
  const ROLE_OF = new Map();
  for (const [role, keys] of META_ROLES) for (const k of keys) ROLE_OF.set(k, role);
  /** Shown on the page (and offered as a page option) only for these roles; the rest are info only. */
  const PAGE_ROLES = ['title', 'subtitle', 'byline', 'date', 'updated', 'description', 'tags', 'status', 'source'];

  function displayText(v) {
    if (v === true) return 'Yes';
    if (v === false) return 'No';
    if (Array.isArray(v)) return v.map(displayText).filter(Boolean).join(', ');
    if (v && typeof v === 'object') {
      const name = v.name || v.title || v.value || v.text;
      if (name) return displayText(name);
      return Object.entries(v).map(([k, x]) => `${k}: ${displayText(x)}`).join('; ');
    }
    return String(v == null ? '' : v);
  }

  function listOf(v) {
    if (Array.isArray(v)) return v.map(displayText).map((x) => x.trim()).filter(Boolean);
    const t = displayText(v).trim();
    return t ? [t] : [];
  }

  function labelFor(key) {
    const k = key.replace(/[_-]+/g, ' ').trim();
    return k.charAt(0).toUpperCase() + k.slice(1);
  }

  /**
   * Front matter → { format, raw, partial, fields: [{ key, id, role, label, text, page }], lang, dir }.
   * `id` is what a reader's show/hide choice is stored under: the role for known fields, so the choice
   * carries over to documents that spell it differently, else `field:<key>`.
   */
  function describeFrontMatter(raw, format) {
    if (raw == null) return null;
    const parsed = format === 'toml' ? parseTOML(raw) : parseYAML(raw);
    const fields = [];
    let lang = null, dir = null;
    for (const f of parsed.fields) {
      const lower = f.key.toLowerCase();
      const role = ROLE_OF.get(lower) || null;
      if (role === 'status' && lower === 'draft') {
        if (f.value !== true && !/^(true|yes)$/i.test(String(f.value))) {
          fields.push({ key: f.key, id: 'status', role: null, label: 'Draft', text: 'No', page: false });
          continue;
        }
      }
      const text = role === 'status' && lower === 'draft' ? 'Draft' : displayText(f.value);
      if (role === 'lang' && !lang && /^[A-Za-z]{2,3}([-_][A-Za-z0-9]{2,8})*$/.test(text)) lang = text.replace(/_/g, '-');
      if (role === 'dir' && !dir && /^(rtl|ltr|auto)$/i.test(text)) dir = text.toLowerCase();
      fields.push({
        key: f.key,
        id: role || 'field:' + lower,
        role,
        label: labelFor(f.key),
        text,
        items: role === 'byline' || role === 'tags' || role === 'aliases' ? splitItems(role, lower, f.value) : undefined,
        page: !role || PAGE_ROLES.includes(role),
      });
    }
    return { format, raw, partial: parsed.partial, fields, lang, dir };
  }

  function splitItems(role, key, v) {
    let items = listOf(v);
    if (!Array.isArray(v) && items.length === 1) {
      const t = items[0];
      if (role === 'tags') items = t.split(t.includes(',') ? /\s*,\s*/ : /\s+/);
      else if (role === 'byline' && /,|;|\s(and|&)\s/.test(t)) items = t.split(/\s*(?:,|;|\s+and\s+|\s+&\s+)\s*/);
    }
    if (role === 'tags') items = items.map((t) => t.replace(/^#/, ''));
    return items.filter(Boolean);
  }

  function mathPlugin(md, opts) {
    const katex = root.katex;
    const renderMath = (tex, display) => {
      if (!katex) return `<code class="mg-math-src">${escapeHtml(tex)}</code>`;
      try {
        return katex.renderToString(tex, { displayMode: display, throwOnError: false, output: 'html', strict: 'ignore' });
      } catch (e) {
        return `<code class="mg-math-src">${escapeHtml(tex)}</code>`;
      }
    };

    md.block.ruler.before('fence', 'mg_math_block', (state, startLine, endLine, silent) => {
      if (state.sCount[startLine] - state.blkIndent >= 4) return false;
      const line = lineText(state, startLine);
      let open, close;
      if (opts.dollars && line.startsWith('$$')) { open = '$$'; close = '$$'; }
      else if (opts.brackets && line.startsWith('\\[')) { open = '\\['; close = '\\]'; }
      else return false;

      const first = line.slice(open.length);
      let content = null;
      let last = startLine;
      if (first.trim().length > close.length - 1 && first.trim().endsWith(close)) {
        content = first.trim().slice(0, -close.length);
      } else {
        const lines = [first];
        for (let next = startLine + 1; next < endLine; next++) {
          const raw = lineText(state, next);
          if (raw.length && state.sCount[next] < state.blkIndent) break;
          if (raw.trim().endsWith(close)) {
            lines.push(raw.trim().slice(0, -close.length));
            content = lines.join('\n');
            last = next;
            break;
          }
          lines.push(raw);
        }
      }
      if (content === null) return false;
      if (silent) return true;
      const token = state.push('math_block', 'math', 0);
      token.block = true;
      token.content = content.trim();
      token.markup = open;
      token.map = [startLine, last + 1];
      state.line = last + 1;
      return true;
    }, { alt: ['paragraph', 'reference', 'blockquote', 'list'] });

    md.inline.ruler.before('escape', 'mg_math_inline', (state, silent) => {
      const src = state.src;
      const pos = state.pos;
      const max = state.posMax;
      if (opts.brackets && src.charCodeAt(pos) === 0x5c && (src[pos + 1] === '(' || src[pos + 1] === '[')) {
        const close = src[pos + 1] === '(' ? '\\)' : '\\]';
        const end = src.indexOf(close, pos + 2);
        if (end < 0 || end + 2 > max) return false;
        if (!silent) {
          const t = state.push('math_inline', 'math', 0);
          t.content = src.slice(pos + 2, end);
          t.markup = src[pos + 1] === '[' ? 'display' : 'inline';
        }
        state.pos = end + 2;
        return true;
      }
      if (!opts.dollars || src[pos] !== '$') return false;
      if (src[pos + 1] === '$') {
        const end = src.indexOf('$$', pos + 2);
        if (end < 0 || end + 2 > max || end === pos + 2) return false;
        if (!silent) {
          const t = state.push('math_inline', 'math', 0);
          t.content = src.slice(pos + 2, end);
          t.markup = 'display';
        }
        state.pos = end + 2;
        return true;
      }
      const next = src[pos + 1];
      if (!next || /\s/.test(next)) return false;
      let end = pos + 1;
      for (;;) {
        end = src.indexOf('$', end);
        if (end < 0 || end >= max) return false;
        if (src[end - 1] === '\\') { end++; continue; }
        break;
      }
      if (end === pos + 1 || /\s/.test(src[end - 1]) || /\d/.test(src[end + 1] || '')) return false;
      if (!silent) {
        const t = state.push('math_inline', 'math', 0);
        t.content = src.slice(pos + 1, end);
        t.markup = 'inline';
      }
      state.pos = end + 1;
      return true;
    });

    md.renderer.rules.math_block = (tokens, idx) => {
      const t = tokens[idx];
      return `<div class="mg-math" data-line="${t.map[0]}">${renderMath(t.content, true)}</div>\n`;
    };
    md.renderer.rules.math_inline = (tokens, idx) => {
      const t = tokens[idx];
      const display = t.markup === 'display';
      return `<span class="${display ? 'mg-math-display' : 'mg-math-inline'}">${renderMath(t.content, display)}</span>`;
    };
  }

  const CALLOUT_KIND = {
    note: 'note', info: 'note', todo: 'note', abstract: 'tip', summary: 'tip', tldr: 'tip',
    tip: 'tip', hint: 'tip', success: 'tip', check: 'tip', done: 'tip',
    important: 'important', question: 'important', help: 'important', faq: 'important', example: 'important',
    warning: 'warning', attention: 'warning', caution: 'caution', failure: 'caution', fail: 'caution',
    missing: 'caution', danger: 'caution', error: 'caution', bug: 'caution', quote: 'quote', cite: 'quote',
  };

  function calloutsPlugin(md) {
    md.core.ruler.after('block', 'mg_callouts', (state) => {
      const tk = state.tokens;
      for (let i = 0; i < tk.length; i++) {
        if (tk[i].type !== 'blockquote_open') continue;
        const p = tk[i + 1];
        const inline = tk[i + 2];
        if (!p || p.type !== 'paragraph_open' || !inline || inline.type !== 'inline') continue;
        const m = /^\[!([A-Za-z-]+)\]([+-]?)[ \t]*([^\n]*)(?:\n|$)/.exec(inline.content);
        if (!m) continue;
        const type = m[1].toLowerCase();
        let depth = 0;
        let j = i;
        for (; j < tk.length; j++) {
          if (tk[j].type === 'blockquote_open') depth++;
          else if (tk[j].type === 'blockquote_close' && --depth === 0) break;
        }
        const title = m[3].trim() || type.charAt(0).toUpperCase() + type.slice(1);
        tk[i].meta = { callout: type, kind: CALLOUT_KIND[type] || 'note', title, fold: m[2] };
        if (tk[j]) tk[j].meta = { callout: type, fold: m[2] };
        inline.content = inline.content.slice(m[0].length);
        if (!inline.content.trim()) {
          p.hidden = true;
          if (tk[i + 3]) tk[i + 3].hidden = true;
        }
      }
    });
    const defaultOpen = md.renderer.rules.blockquote_open || ((t, i, o, e, s) => s.renderToken(t, i, o));
    const defaultClose = md.renderer.rules.blockquote_close || ((t, i, o, e, s) => s.renderToken(t, i, o));
    md.renderer.rules.blockquote_open = (tokens, idx, options, env, self) => {
      const t = tokens[idx];
      if (!t.meta || !t.meta.callout) return defaultOpen(tokens, idx, options, env, self);
      const line = t.map ? ` data-line="${t.map[0]}"` : '';
      const cls = `mg-callout mg-callout-${t.meta.kind}`;
      const title = escapeHtml(t.meta.title);
      if (t.meta.fold) {
        return `<details class="${cls}"${line}${t.meta.fold === '+' ? ' open' : ''}><summary class="mg-callout-title">${title}</summary><div class="mg-callout-body">\n`;
      }
      return `<div class="${cls}"${line}><div class="mg-callout-title">${title}</div><div class="mg-callout-body">\n`;
    };
    md.renderer.rules.blockquote_close = (tokens, idx, options, env, self) => {
      const t = tokens[idx];
      if (!t.meta || !t.meta.callout) return defaultClose(tokens, idx, options, env, self);
      return t.meta.fold ? '</div></details>\n' : '</div></div>\n';
    };
  }

  function taskListPlugin(md) {
    md.core.ruler.push('mg_tasks', (state) => {
      const tk = state.tokens;
      for (let i = 2; i < tk.length; i++) {
        const t = tk[i];
        if (t.type !== 'inline' || tk[i - 1].type !== 'paragraph_open' || tk[i - 2].type !== 'list_item_open') continue;
        const m = /^\[([ xX])\][ \t]/.exec(t.content);
        if (!m || !t.children.length || t.children[0].type !== 'text') continue;
        t.children[0].content = t.children[0].content.replace(/^\[[ xX]\][ \t]/, '');
        const box = new state.Token('html_inline', '', 0);
        box.content = `<span class="mg-task${m[1] === ' ' ? '' : ' mg-task-done'}" aria-hidden="true"></span>`;
        t.children.unshift(box);
        tk[i - 2].attrJoin('class', 'mg-task-item');
      }
    });
  }

  function markPlugin(md) {
    md.inline.ruler.before('emphasis', 'mg_mark', (state, silent) => {
      const src = state.src;
      const start = state.pos;
      if (src.charCodeAt(start) !== 0x3d || src.charCodeAt(start + 1) !== 0x3d) return false;
      if (/\s|=/.test(src[start + 2] || ' ')) return false;
      const end = src.indexOf('==', start + 2);
      if (end < 0 || end + 2 > state.posMax || /\s/.test(src[end - 1])) return false;
      if (silent) return true;
      const oldMax = state.posMax;
      state.push('mark_open', 'mark', 1);
      state.pos = start + 2;
      state.posMax = end;
      state.md.inline.tokenize(state);
      state.push('mark_close', 'mark', -1);
      state.pos = end + 2;
      state.posMax = oldMax;
      return true;
    });
  }

  function commentsPlugin(md) {
    md.inline.ruler.before('text', 'mg_comment_inline', (state, silent) => {
      const src = state.src;
      if (!src.startsWith('%%', state.pos)) return false;
      const end = src.indexOf('%%', state.pos + 2);
      if (end < 0 || end + 2 > state.posMax) return false;
      state.pos = end + 2;
      return true;
    });
    md.block.ruler.before('paragraph', 'mg_comment_block', (state, startLine, endLine, silent) => {
      const first = lineText(state, startLine);
      if (!first.startsWith('%%')) return false;
      let last = -1;
      if (first.length > 2 && first.trimEnd().endsWith('%%') && first.trimEnd().length >= 4) last = startLine;
      else {
        for (let l = startLine + 1; l < endLine; l++) {
          if (lineText(state, l).trimEnd().endsWith('%%')) { last = l; break; }
        }
      }
      if (last < 0) return false;
      if (silent) return true;
      const t = state.push('mg_comment', '', 0);
      t.hidden = true;
      t.map = [startLine, last + 1];
      state.line = last + 1;
      return true;
    }, { alt: ['paragraph'] });
    md.renderer.rules.mg_comment = () => '';
  }

  const IMAGE_EXT = /\.(png|jpe?g|gif|webp|svg|heic|avif|bmp|tiff?)$/i;

  function wikiPlugin(md, ctx) {
    md.inline.ruler.before('link', 'mg_wiki', (state, silent) => {
      const src = state.src;
      let pos = state.pos;
      let embed = false;
      if (src[pos] === '!' && src.startsWith('[[', pos + 1)) { embed = true; pos++; }
      if (!src.startsWith('[[', pos)) return false;
      const end = src.indexOf(']]', pos + 2);
      if (end < 0 || end + 2 > state.posMax) return false;
      const inner = src.slice(pos + 2, end);
      if (!inner.trim() || /[\n[\]]/.test(inner)) return false;
      if (!silent) {
        const bar = inner.indexOf('|');
        const t = state.push(embed ? 'wiki_embed' : 'wiki_link', '', 0);
        t.meta = {
          target: (bar < 0 ? inner : inner.slice(0, bar)).trim(),
          alias: bar < 0 ? '' : inner.slice(bar + 1).trim(),
        };
      }
      state.pos = end + 2;
      return true;
    });

    const resolve = (target) => {
      const [name, fragment] = splitHref(target);
      const clean = name.trim();
      let hit = null;
      if (!clean) return { path: ctx.path, fragment };
      if (clean.includes('/')) hit = lookupPath(ctx.files, clean.replace(/^\/+/, ''));
      if (!hit && ctx.files) {
        const key = clean.toLowerCase();
        const p = ctx.files.byName.get(key) || ctx.files.byName.get(key + '.md');
        if (p) hit = { path: p };
      }
      return hit ? { path: hit.path, fragment } : null;
    };

    md.renderer.rules.wiki_link = (tokens, idx) => {
      const { target, alias } = tokens[idx].meta;
      const label = escapeHtml(alias || target.replace(/#\^?/, ' › '));
      const r = resolve(target);
      if (!r) return `<span class="mg-wiki mg-unresolved" title="Not found in this folder">${label}</span>`;
      const frag = r.fragment && !r.fragment.startsWith('^') ? slugify(r.fragment) : '';
      return `<a class="mg-wiki" href="#" data-path="${escapeHtml(r.path)}" data-fragment="${escapeHtml(frag)}">${label}</a>`;
    };
    md.renderer.rules.wiki_embed = (tokens, idx) => {
      const { target, alias } = tokens[idx].meta;
      const [name] = splitHref(target);
      if (IMAGE_EXT.test(name)) {
        const r = resolve(name);
        if (!r) return `<span class="mg-missing-img" data-label="Image not found: ${escapeHtml(name)}"></span>`;
        const width = /^\d+$/.test(alias) ? ` width="${alias}"` : '';
        return `<img src="${ctx.assetURL(r.path)}" alt="${escapeHtml(/^\d+$/.test(alias) ? name : alias || name)}"${width}>`;
      }
      const r = resolve(target);
      const label = escapeHtml(alias || target);
      if (!r) return `<span class="mg-embed mg-unresolved">${label}</span>`;
      return `<a class="mg-embed" href="#" data-path="${escapeHtml(r.path)}" data-fragment="${escapeHtml(r.fragment ? slugify(r.fragment) : '')}">${label}</a>`;
    };
  }

  // ----------------------------------------------------------------- repairs

  const HASH_COMMENT_LANGS = new Set([
    'python', 'py', 'bash', 'sh', 'shell', 'zsh', 'fish', 'console', 'ruby', 'rb', 'perl', 'pl', 'r',
    'yaml', 'yml', 'toml', 'make', 'makefile', 'dockerfile', 'powershell', 'ps1', 'conf', 'ini', 'nix',
    'elixir', 'ex', 'julia', 'jl', 'coffee', 'cmake', 'tcl', 'awk', 'sed', 'text', 'txt', 'plaintext',
    'markdown', 'md', 'nginx', 'properties', 'gitignore', 'diff',
  ]);

  function unclosedFenceRepair(md) {
    const rules = md.block.ruler.__rules__;
    const original = rules.find((r) => r.name === 'fence').fn;
    md.block.ruler.at('fence', (state, startLine, endLine, silent) => {
      const limit = fenceLimit(state, startLine, endLine);
      if (limit === endLine) return original(state, startLine, endLine, silent);
      const ok = original(state, startLine, limit, silent);
      if (ok && !silent) {
        // The blank lines between the code and the heading belong to the gap, not the code.
        const token = state.tokens[state.tokens.length - 1];
        if (token && token.type === 'fence') token.content = token.content.replace(/\n\s*$/, '\n');
        state.env.repairs.push({
          kind: 'unclosed-fence',
          line: startLine,
          detail: `This code block was never closed, so it now ends at the next heading (line ${limit + 1}) instead of swallowing the rest of the document.`,
        });
      }
      return ok;
    }, { alt: ['paragraph', 'reference', 'blockquote', 'list'] });
  }

  function fenceLimit(state, startLine, endLine) {
    if (state.sCount[startLine] - state.blkIndent >= 4) return endLine;
    const line = lineText(state, startLine);
    const m = /^(`{3,}|~{3,})(.*)$/.exec(line);
    if (!m) return endLine;
    const marker = m[1];
    const lang = m[2].trim().split(/\s+/)[0].toLowerCase();
    if (marker[0] === '`' && m[2].includes('`')) return endLine;
    const closeRe = new RegExp(`^${marker[0] === '`' ? '`' : '~'}{${marker.length},}[ \\t]*$`);
    let firstHeading = -1;
    for (let l = startLine + 1; l < endLine; l++) {
      const text = lineText(state, l);
      const empty = state.bMarks[l] + state.tShift[l] >= state.eMarks[l];
      if (!empty && state.sCount[l] < state.blkIndent) return endLine; // container ends the fence
      if (state.sCount[l] - state.blkIndent < 4 && closeRe.test(text)) return endLine; // properly closed
      if (firstHeading < 0 && /^#{1,6}[ \t]+\S/.test(text) && state.sCount[l] - state.blkIndent < 4) {
        const prevEmpty = state.bMarks[l - 1] + state.tShift[l - 1] >= state.eMarks[l - 1];
        if (prevEmpty) firstHeading = l;
      }
    }
    if (firstHeading < 0 || HASH_COMMENT_LANGS.has(lang)) return endLine; // ambiguous: leave alone
    return firstHeading;
  }

  function headingSpaceRepair(md) {
    md.block.ruler.before('heading', 'mg_heading_nospace', (state, startLine, endLine, silent) => {
      if (state.sCount[startLine] - state.blkIndent >= 4) return false;
      const line = lineText(state, startLine);
      const m = /^(#{1,6})(\p{Lu}[^\n]*)$/u.exec(line);
      if (!m) return false;
      if (silent) return true;
      const level = m[1].length;
      let t = state.push('heading_open', 'h' + level, 1);
      t.markup = m[1];
      t.map = [startLine, startLine + 1];
      t = state.push('inline', '', 0);
      t.content = m[2].replace(/[ \t]+#+[ \t]*$/, '').trim();
      t.map = [startLine, startLine + 1];
      t.children = [];
      t = state.push('heading_close', 'h' + level, -1);
      t.markup = m[1];
      state.line = startLine + 1;
      state.env.repairs.push({
        kind: 'heading-space',
        line: startLine,
        detail: `“${line.length > 40 ? line.slice(0, 40) + '…' : line}” is shown as a heading even though there’s no space after the #.`,
      });
      return true;
    }, { alt: ['paragraph', 'reference', 'blockquote'] });
  }

  // ----------------------------------------------------- links, images, code

  function linksAndMediaPlugin(md, ctx) {
    const defaultLinkOpen = md.renderer.rules.link_open || ((t, i, o, e, s) => s.renderToken(t, i, o));
    md.renderer.rules.link_open = (tokens, idx, options, env, self) => {
      const t = tokens[idx];
      const href = t.attrGet('href') || '';
      if (/^[a-z][a-z0-9+.-]*:/i.test(href)) {
        t.attrSet('data-external', href);
      } else if (href.startsWith('#')) {
        t.attrSet('data-fragment', safeDecode(href.slice(1)));
      } else {
        const [p, frag] = splitHref(href);
        const rel = resolveRelative(ctx.path, safeDecode(p));
        const hit = rel !== null ? lookupPath(ctx.files, rel) : null;
        if (hit) {
          t.attrSet('data-path', hit.path);
          if (frag) t.attrSet('data-fragment', safeDecode(frag));
          if (hit.fixed && ctx.repairs) {
            env.repairs.push({
              kind: 'link-case',
              line: findLine(tokens, idx),
              detail: `The link “${href}” was matched to “${hit.path}” despite different capitalisation.`,
            });
          }
        } else {
          t.attrSet('data-missing', '1');
          t.attrJoin('class', 'mg-broken');
        }
      }
      return defaultLinkOpen(tokens, idx, options, env, self);
    };

    md.renderer.rules.image = (tokens, idx, options, env, self) => {
      const t = tokens[idx];
      const src = t.attrGet('src') || '';
      const alt = self.renderInlineAsText(t.children, options, env);
      if (/^data:image\//i.test(src)) return `<img src="${escapeHtml(src)}" alt="${escapeHtml(alt)}">`;
      if (/^[a-z][a-z0-9+.-]*:/i.test(src)) {
        return `<a class="mg-remote-img" href="#" data-external="${escapeHtml(src)}" data-label="Online image (not loaded): ${escapeHtml(alt || src)}"></a>`;
      }
      const rel = resolveRelative(ctx.path, safeDecode(src.split('#')[0].split('?')[0]));
      const hit = rel !== null ? (lookupPath(ctx.files, rel) || { path: rel }) : null;
      if (!hit) return `<span class="mg-missing-img" data-label="Image not found: ${escapeHtml(src)}"></span>`;
      const title = t.attrGet('title');
      return `<img src="${ctx.assetURL(hit.path)}" alt="${escapeHtml(alt)}"${title ? ` title="${escapeHtml(title)}"` : ''}>`;
    };

    const tableOpen = (tokens, idx, options, env, self) => {
      const t = tokens[idx];
      const line = t.attrGet('data-line');
      return `<div class="mg-table-wrap"${line ? ` data-line="${line}"` : ''}><table>\n`;
    };
    md.renderer.rules.table_open = tableOpen;
    md.renderer.rules.table_close = () => '</table></div>\n';

    const fenceRenderer = (tokens, idx) => {
      const t = tokens[idx];
      const info = t.info ? md.utils.unescapeAll(t.info).trim() : '';
      const lang = info.split(/\s+/)[0] || '';
      let body = '';
      if (ctx.highlight) body = ctx.highlight(t.content, lang) || '';
      if (!body) body = escapeHtml(t.content);
      const line = t.map ? ` data-line="${t.map[0]}"` : '';
      return `<pre class="mg-code"${line}${lang ? ` data-lang="${escapeHtml(lang)}"` : ''}><button class="mg-copy" aria-label="Copy code"></button><code class="hljs${lang ? ' language-' + escapeHtml(lang) : ''}">${body}</code></pre>\n`;
    };
    md.renderer.rules.fence = fenceRenderer;
    md.renderer.rules.code_block = fenceRenderer;

    md.renderer.rules.html_block = (tokens, idx) => {
      const t = tokens[idx];
      return `<div class="mg-html"${t.map ? ` data-line="${t.map[0]}"` : ''}>${t.content}</div>\n`;
    };
  }

  function findLine(tokens) {
    return tokens.mgLine || 0;
  }

  // ----------------------------------------------------------------- render

  function createRenderer(flavour, ctx) {
    const md = root.markdownit(flavour === 'commonmark' ? 'commonmark' : 'default', {
      html: true,
      linkify: flavour !== 'commonmark',
      typographer: false,
    });
    const strict = flavour === 'commonmark';
    md.use(frontMatterPlugin);
    if (!strict) {
      if (root.markdownitFootnote) md.use(root.markdownitFootnote);
      md.use(mathPlugin, { dollars: true, brackets: flavour === 'chat' });
      md.use(calloutsPlugin);
      md.use(taskListPlugin);
      if (flavour === 'obsidian') {
        md.use(wikiPlugin, ctx);
        md.use(markPlugin);
        md.use(commentsPlugin);
      }
      if (ctx.repairs) {
        md.use(unclosedFenceRepair);
        if (flavour !== 'obsidian') md.use(headingSpaceRepair);
      }
    }
    md.use(linksAndMediaPlugin, ctx);
    md.use(dataLinesPlugin);
    md.use(headingIdsPlugin);
    return md;
  }

  /**
   * opts: { path, files (from buildFileIndex), signals, flavour ('auto' | id), repairs (bool),
   *         assetURL(path) -> string, highlight(code, lang) -> html }
   */
  function render(source, opts) {
    const src = String(source || '').replace(/^﻿/, '');
    const detected = detectFlavour(src, opts.signals);
    const choice = FLAVOURS.includes(opts.flavour) ? opts.flavour : 'auto';
    const flavour = choice === 'auto' ? detected.flavour : choice;
    const ctx = {
      path: opts.path || '',
      files: opts.files || null,
      repairs: opts.repairs !== false && flavour !== 'commonmark',
      assetURL: opts.assetURL || ((p) => encodeURI(p)),
      highlight: opts.highlight || null,
    };
    const md = createRenderer(flavour, ctx);
    const env = { repairs: [], headings: [] };
    const tokens = md.parse(src, env);
    // inline renderers only see an inline token's children; tag them with the block's source line
    for (const t of tokens) if (t.type === 'inline' && t.map && t.children) t.children.mgLine = t.map[0];
    const html = md.renderer.render(tokens, md.options, env);
    const firstH1 = env.headings.find((h) => h.level === 1);
    const meta = describeFrontMatter(env.frontMatter, env.frontMatterFormat);
    return {
      html,
      flavour,
      flavourName: FLAVOUR_NAMES[flavour],
      choice,
      detected: detected.flavour,
      confidence: detected.confidence,
      reasons: detected.reasons,
      repairs: env.repairs.sort((a, b) => a.line - b.line),
      headings: env.headings,
      title: metaTitle(meta) || (firstH1 ? firstH1.text : null),
      meta,
    };
  }

  function metaTitle(meta) {
    const f = meta && meta.fields.find((x) => x.role === 'title' && x.text.trim());
    return f ? f.text.trim() : null;
  }

  root.MargarinePlugins = { render, describeFrontMatter, detectFlavour, buildFileIndex, slugify, resolveRelative, lookupPath, FLAVOURS, FLAVOUR_NAMES };
})(typeof window !== 'undefined' ? window : globalThis);
