import { marked } from 'marked';
import DOMPurify from 'dompurify';
import { render } from 'pele';
import temml from 'temml';

// GitHub-style math: $inline$, $$block$$ and ```math fences. The TeX travels in a data
// attribute, so the HTML sanitizer never sees markup; Temml then builds MathML nodes itself.
const attribute = text => text.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const math = (tex, block) => block
  ? `<div class="math" data-block="1" data-tex="${attribute(tex)}"></div>\n`
  : `<span class="math" data-tex="${attribute(tex)}"></span>`;
marked.use({
  extensions: [{
    name: 'mathBlock', level: 'block',
    start(source) { const index = source.indexOf('$$'); return index < 0 ? undefined : index; },
    tokenizer(source) {
      const match = /^\$\$([\s\S]+?)\$\$[ \t]*(?:\n|$)/.exec(source);
      if (match) return { type: 'mathBlock', raw: match[0], tex: match[1].trim() };
    },
    renderer: token => math(token.tex, true)
  }, {
    name: 'mathInline', level: 'inline',
    start(source) { const index = source.indexOf('$'); return index < 0 ? undefined : index; },
    tokenizer(source) {
      // "$5 and $10" is prose: the delimiters must hug the formula, and a letter or digit
      // may not follow the closing one.
      const match = /^\$\$([^$\n]+?)\$\$/.exec(source) || /^\$(?!\s)((?:\\.|[^\\$\n])+?)(?<!\s)\$(?![A-Za-z0-9])/.exec(source);
      if (match) return { type: 'mathInline', raw: match[0], tex: match[1], block: match[0].startsWith('$$') };
    },
    renderer: token => math(token.tex, token.block)
  }],
  // GitHub also shows an empty item ("- [ ]") as a checkbox; marked needs text after it.
  walkTokens(token) {
    const mark = token.type === 'list_item' && !token.task && /^\[([ xX])\]$/.exec(token.text.trim());
    if (mark) token.tokens = [{ type: 'checkbox', raw: mark[0], checked: mark[1] !== ' ' }];
  },
  renderer: {
    code(token) { return token.lang === 'math' ? math(token.text, true) : false; },
    // Task lists: a span, because <input> stays forbidden in the sanitizer below.
    checkbox: ({ checked }) => `<span class="task" role="checkbox" aria-disabled="true" aria-checked="${checked}">${checked ? '☑' : '☐'}</span> `
  }
});

// Mermaid ends a sequence message at ";", so prose such as "rework; record it" is a parse
// error. When a diagram fails, retry once with those semicolons written as entities.
const lenient = text => /^\s*sequenceDiagram/m.test(text)
  ? text.replace(/^([^:\n]*:)(.*)$/gm, (_, head, rest) => head + rest.replace(/(?<!#\w{1,8});/g, '#59;'))
  : text;

// WebKit's canvas measureText ignores user-installed fonts (e.g. "Maple Mono NF") and measures
// a fallback face, so pele's boxes come out narrower than the drawn text. Measure in the DOM,
// which uses the same font as the SVG. Style bits: 1 bold, 2 italic, 4 mono, 8|16 sub/sup.
const probe = document.createElement('span');
probe.style.cssText = 'position:absolute;visibility:hidden;white-space:pre;left:-9999px;top:0';
const widths = new Map();
const measurer = (family, mono = 'monospace') => ({
  width(text, size, style) {
    const key = `${family}|${size}|${style}|${text}`;
    let width = widths.get(key);
    if (width === undefined) {
      if (!probe.isConnected) document.body.append(probe);
      probe.style.fontFamily = style & 4 ? mono : family;
      probe.style.fontSize = `${style & 24 ? size / 1.2 : size}px`;
      probe.style.fontWeight = style & 1 ? 'bold' : 'normal';
      probe.style.fontStyle = style & 2 ? 'italic' : 'normal';
      probe.textContent = text;
      width = probe.getBoundingClientRect().width;
      if (widths.size > 5000) widths.clear();
      widths.set(key, width);
    }
    return width;
  }
});

// Images: only data: URIs (the host inlines local files); remote and file: sources are dropped.
DOMPurify.addHook('afterSanitizeAttributes', node => {
  if (node.hasAttribute('src') && !(node.tagName === 'IMG' && /^data:image\//i.test(node.getAttribute('src')))) node.removeAttribute('src');
});
let revision = 0;
window.renderDocument = async (source, style = {}, diagramOnly = false) => {
    ++revision;
    const hex = (value, fallback) => /^#[0-9a-f]{6}$/i.test(value) ? value : fallback;
    const background = hex(style.background, '#f3f4fa');
    const foreground = hex(style.foreground, '#242735');
    const accent = hex(style.accent, '#5455b8');
    const surface = hex(style.surface, '#e5e7f3');
    const font = typeof style.font === 'string' ? style.font.replace(/["'\\;{}<>]/g, '') : '-apple-system';
    const size = Math.min(32, Math.max(10, Number(style.size) || 15));
    const root = document.documentElement;
    root.style.setProperty('--background', background);
    root.style.setProperty('--foreground', foreground);
    root.style.setProperty('--surface', surface);
    root.style.setProperty('--accent', accent);
    root.style.fontFamily = font;
    root.style.fontSize = `${size}px`;
    root.style.colorScheme = style.dark ? 'dark' : 'light';
    const content = document.getElementById('content');
    if (diagramOnly) {
      const code = document.createElement('code');
      code.className = 'language-mermaid';
      code.textContent = source;
      const pre = document.createElement('pre');
      pre.append(code);
      content.replaceChildren(pre);
    } else content.innerHTML = DOMPurify.sanitize(marked.parse(source), {
      USE_PROFILES: { html: true },
      FORBID_TAGS: ['video', 'audio', 'iframe', 'style', 'form', 'input', 'button', 'source', 'picture'],
      FORBID_ATTR: ['style', 'srcset', 'href', 'target']
    });
    for (const node of content.querySelectorAll('.math[data-tex]')) {
      temml.render(node.dataset.tex.slice(0, 10000), node, {
        displayMode: node.dataset.block === '1', throwOnError: false, trust: false, maxExpand: 1000
      });
    }
    const diagrams = [...content.querySelectorAll('pre > code.language-mermaid')];
    let failed = 0;
    const measure = measurer(font);
    for (const [index, node] of diagrams.entries()) {
      // Diagram config (front matter, %%{init}%%) is allowed: links and images stay off here
      // whatever it asks for, and the SVG is sanitized again below.
      const draw = text => render(text, {
        idPrefix: `diagram-${revision}-${index}`, fontFamily: font, fontSize: size, measurer: measure,
        limit: 50000, maxEdges: 500, links: false, images: false
      }).svg;
      let svg;
      try { svg = draw(node.textContent); } catch (error) {
        try { svg = draw(lenient(node.textContent)); } catch {
          // One bad diagram must not blank the document: say why, and leave its source visible.
          failed += 1;
          const note = document.createElement('p');
          note.className = 'diagram-error';
          note.setAttribute('role', 'alert');
          note.textContent = `Mermaid diagram ${index + 1} could not be rendered. ${error.message}`;
          node.parentElement.before(note);
          continue;
        }
      }
      const holder = document.createElement('div');
      holder.className = 'diagram';
      holder.innerHTML = DOMPurify.sanitize(svg, {
        USE_PROFILES: { svg: true, svgFilters: true },
        FORBID_TAGS: ['foreignObject', 'script', 'image', 'a'],
        FORBID_ATTR: ['href', 'xlink:href', 'onload']
      });
      node.parentElement.replaceWith(holder);
    }
    return { diagrams: diagrams.length, failed };
};
