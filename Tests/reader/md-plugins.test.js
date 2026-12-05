// Tests for Reader/md-plugins.js (Markdown rendering, flavour detection, repairs, front matter).
// Runs in Node against the exact library copies the app bundles: node Tests/reader/md-plugins.test.js
const path = require('path');
const R = path.join(__dirname, '..', '..', 'Margarine', 'Reader');
globalThis.markdownit = require(path.join(R, 'markdown-it.umd.min.js'));
globalThis.markdownitFootnote = require(path.join(R, 'markdown-it-footnote.min.js'));
globalThis.katex = require(path.join(R, 'katex.min.js'));
require(path.join(R, 'md-plugins.js'));
const P = globalThis.MargarinePlugins;
const files = P.buildFileIndex(['Notes/Linked Note.md', 'Notes/sub/Setup.md', 'img/cat.png', 'README.md']);
const opts = (extra) => Object.assign({ path: 'Notes/a.md', files, signals: {}, flavour: 'auto', repairs: true, assetURL: p => 'margarine://folder/' + encodeURI(p) }, extra);
let pass = 0, fail = 0;
const check = (name, cond, info) => { if (cond) pass++; else { fail++; console.log('FAIL', name, info ?? ''); } };

// 1 detection
check('gfm default', P.detectFlavour('# Hi\n\ntext').flavour === 'gfm');
check('obsidian links', P.detectFlavour('see [[A]] and [[B]]').flavour === 'obsidian');
check('obsidian folder', P.detectFlavour('plain', { obsidian: true }).flavour === 'obsidian');
check('chat math', P.detectFlavour('Energy:\n\\[\nE = mc^2\n\\]\nand \\(x^2\\)').flavour === 'chat');
check('code ignored', P.detectFlavour('```\n[[a]] [[b]] [[c]]\n```').flavour === 'gfm');

// 2 data-line + headings + frontmatter
let r = P.render('---\ntitle: Doc\n---\n# One\n\npara\n\n## Two', opts());
check('frontmatter hidden', !r.html.includes('title: Doc'), r.html);
check('title', r.title === 'Doc');
check('data-line para', r.html.includes('<p data-line="5">'), r.html);
check('heading ids', r.headings.length === 2 && r.headings[1].id === 'two', JSON.stringify(r.headings));

// 3 unclosed fence repair
r = P.render('Intro\n\n```js\nconst a = 1;\n\n## Next section\n\nBack to prose.', opts());
check('fence repaired', r.repairs.some(x => x.kind === 'unclosed-fence') && r.html.includes('<h2') && r.html.includes('Back to prose'), r.html);
check('fence trailing blank trimmed', /const a = 1;\n<\/code>/.test(r.html), r.html);
r = P.render('```python\nx = 1\n\n# comment\n\nmore', opts());
check('python fence not repaired', r.repairs.length === 0, JSON.stringify(r.repairs));
r = P.render('```js\nok\n```\n\n## H', opts());
check('closed fence untouched', r.repairs.length === 0);

// 4 heading space
r = P.render('#Heading here\n\ntext #notag', opts());
check('heading-space', r.repairs[0]?.kind === 'heading-space' && r.html.includes('<h1'), r.html);
r = P.render('#lowercase tag', opts());
check('no heading for lowercase', !r.html.includes('<h1'));
r = P.render('#Heading', opts({ repairs: false }));
check('repairs off', !r.html.includes('<h1'));

// 5 math
r = P.render('Inline $x^2$ costs $5 and $10.\n\n$$\n\\int_0^1 x\\,dx\n$$', opts());
check('inline math', r.html.includes('mg-math-inline'), r.html);
check('currency safe', r.html.includes('$5 and $10'), r.html);
check('block math', r.html.includes('class="mg-math" data-line="2"'), r.html);
r = P.render('A \\(x^2\\) and\n\\[\nE=mc^2\n\\]\n', opts());
check('chat flavour brackets', r.flavour === 'chat' && r.html.includes('mg-math') , r.flavour + r.html);

// 6 callouts
r = P.render('> [!WARNING] Careful\n> body text\n\n> [!note]-\n> folded', opts());
check('callout', r.html.includes('mg-callout-warning') && r.html.includes('Careful') && r.html.includes('body text'), r.html);
check('folded callout', r.html.includes('<details class="mg-callout mg-callout-note"'), r.html);

// 7 obsidian
r = P.render('See [[Linked Note]] and [[Setup#Install steps|setup]] and [[Missing]] ==marked== %%hidden%%\n\n![[cat.png|200]]', opts());
check('obsidian chosen', r.flavour === 'obsidian');
check('wiki resolved', r.html.includes('data-path="Notes/Linked Note.md"'), r.html);
check('wiki alias+frag', r.html.includes('data-fragment="install-steps"') && r.html.includes('>setup<'), r.html);
check('wiki missing', r.html.includes('mg-unresolved'));
check('mark', r.html.includes('<mark>marked</mark>'));
check('comment hidden', !r.html.includes('hidden'), r.html);
check('embed image', r.html.includes('src="margarine://folder/img/cat.png"') && r.html.includes('width="200"'), r.html);

// 8 links
r = P.render('[a](sub/setup.md#x) [b](../README.md) [c](https://x.com) [d](#frag) [e](nope.md)', opts());
check('link case repair', r.repairs.some(x => x.kind === 'link-case') && r.html.includes('data-path="Notes/sub/Setup.md"'), r.html + JSON.stringify(r.repairs));
check('parent link', r.html.includes('data-path="README.md"'));
check('external', r.html.includes('data-external="https://x.com"'));
check('broken', r.html.includes('mg-broken'));

// 9 tables, tasks, code, images
r = P.render('| a | b |\n|---|---|\n| 1 | 2 |\n\n- [ ] todo\n- [x] done\n\n```js\nlet x\n```\n\n![alt](../img/cat.png) ![r](https://e.com/a.png)', opts());
check('table wrap', r.html.includes('<div class="mg-table-wrap" data-line="0"><table>'), r.html);
check('tasks', r.html.includes('mg-task-done') && r.html.includes('mg-task-item'), r.html);
check('code', r.html.includes('<pre class="mg-code" data-line="7" data-lang="js">'), r.html);
check('local image', r.html.includes('margarine://folder/img/cat.png'));
check('remote blocked', r.html.includes('mg-remote-img') && !r.html.includes('src="https://e.com'));

// 10 strict commonmark
r = P.render('$x$ [[a]] [[b]]\n\n#Heading', opts({ flavour: 'commonmark' }));
check('strict', r.flavour === 'commonmark' && !r.html.includes('katex') && !r.html.includes('<h1') && r.repairs.length === 0, r.html);

// footnotes
r = P.render('Text[^1]\n\n[^1]: Note', opts());
check('footnote', r.html.includes('footnote'), r.html);


// front matter
{
  const D = (raw, f) => P.describeFrontMatter(raw, f || 'yaml');
  const by = (m, id) => m.fields.filter((x) => x.id === id);
  let m = D('title: "Quoted: yes"\nsubtitle: A plain one # comment\nauthor:\n  - Ada Lovelace\n  - name: Grace Hopper\n    email: g@x.org\ndate: 2024-05-01\ntags: [one, "two, three", "#four"]\ndraft: true\ndescription: >\n  Folded text\n  over lines.\nnotes: |\n  Line one\n  Line two\nextra:\n  a: 1\n  b: two\naliases:\n- Alt name\nlang: fr_CA');
  check('fm parsed all', m.fields.length === 11 && !m.partial, JSON.stringify(m));
  check('fm quoted', by(m, 'title')[0].text === 'Quoted: yes');
  check('fm comment stripped', by(m, 'subtitle')[0].text === 'A plain one');
  check('fm authors list+map', JSON.stringify(by(m, 'byline')[0].items) === '["Ada Lovelace","Grace Hopper"]', JSON.stringify(by(m, 'byline')));
  check('fm date', by(m, 'date')[0].text === '2024-05-01');
  check('fm tags', JSON.stringify(by(m, 'tags')[0].items) === '["one","two, three","four"]', JSON.stringify(by(m, 'tags')));
  check('fm draft', by(m, 'status')[0].text === 'Draft' && by(m, 'status')[0].page);
  check('fm folded', by(m, 'description')[0].text === 'Folded text over lines.', by(m, 'description')[0].text);
  check('fm literal', by(m, 'field:notes')[0].text === 'Line one\nLine two' && by(m, 'field:notes')[0].page, JSON.stringify(by(m, 'field:notes')));
  check('fm nested map', by(m, 'field:extra')[0].text === 'a: 1; b: two', by(m, 'field:extra')[0].text);
  check('fm aliases not on page', by(m, 'aliases')[0].page === false && by(m, 'aliases')[0].items[0] === 'Alt name');
  check('fm lang', m.lang === 'fr-CA', m.lang);
  m = D('tags: alpha beta\nauthor: Ann, Bob and Cy\ndraft: false');
  check('fm tag string', JSON.stringify(by(m, 'tags')[0].items) === '["alpha","beta"]');
  check('fm author string', JSON.stringify(by(m, 'byline')[0].items) === '["Ann","Bob","Cy"]', JSON.stringify(by(m, 'byline')));
  check('fm draft false hidden', by(m, 'status')[0].page === false);
  m = D('title: Fine\n  : broken\n{weird\nok: yes');
  check('fm partial kept going', m.partial && by(m, 'title')[0].text === 'Fine' && by(m, 'field:ok')[0].text === 'Yes', JSON.stringify(m));
  m = D('title = "Hugo post"\ntags = ["a", "b"]\ndate = 2024-01-02T10:00:00Z\n[params]\nx = 1', 'toml');
  check('toml', by(m, 'title')[0].text === 'Hugo post' && by(m, 'tags')[0].items.length === 2 && m.partial, JSON.stringify(m));
  let r2 = P.render('+++\ntitle = "T"\n+++\n# Body', opts());
  check('toml render', r2.title === 'T' && r2.meta.format === 'toml' && !r2.html.includes('title ='), r2.html);
  r2 = P.render('# No front matter', opts());
  check('no meta', r2.meta === null);
}

// EPUB chapters: Markdown as EpubMarkdown.swift writes it, at the chapter's path inside the book.
{
  const book = 'Books/S.epub/OEBPS/text/';
  const bookFiles = P.buildFileIndex([book + 'ch1.xhtml', book + 'ch2.xhtml', 'notes.md']);
  const md = '# Books on the Shelf\n\n![A shelf](<../images/shelf.svg>)\n\nSee [notes](<ch2.xhtml#footnotes>) and \\*this\\* \\$5 &lt;b>.[^1]\n\n' +
    '## <a id="here"></a>Here\n\n<div id="list"></div>\n\n- a\n\n[^1]: The note.\n';
  const e = P.render(md, opts({ path: book + 'ch1.xhtml', files: bookFiles, flavour: 'gfm' }));
  check('epub image inside the book', e.html.includes('src="margarine://folder/Books/S.epub/OEBPS/images/shelf.svg"'), e.html);
  check('epub chapter link', e.html.includes(`data-path="${book}ch2.xhtml"`) && e.html.includes('data-fragment="footnotes"'), e.html);
  check('epub escapes', e.html.includes('*this* $5 &lt;b&gt;') && !e.html.includes('<b>'), e.html);
  check('epub footnote', e.html.includes('footnote') && e.html.includes('The note.'), e.html);
  check('epub anchors', e.html.includes('<a id="here"></a>') && e.html.includes('<div id="list"></div>'), e.html);
  check('epub heading text', e.headings.some(h => h.text === 'Here'), JSON.stringify(e.headings));
}

console.log(`md-plugins: ${pass} passed, ${fail} failed`);
process.exitCode = fail ? 1 : 0;
