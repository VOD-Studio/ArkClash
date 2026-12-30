import { autocompletion, completionKeymap, startCompletion } from '@codemirror/autocomplete';
import { defaultKeymap, history, historyKeymap, redo, redoDepth, undo, undoDepth } from '@codemirror/commands';
import { javascript, javascriptLanguage } from '@codemirror/lang-javascript';
import { bracketMatching, HighlightStyle, indentOnInput, indentUnit, StreamLanguage, syntaxHighlighting } from '@codemirror/language';
import { Compartment, EditorState, RangeSetBuilder, StateEffect, StateField } from '@codemirror/state';
import { crosshairCursor, Decoration, drawSelection, EditorView, highlightActiveLine, highlightActiveLineGutter,
  highlightSpecialChars, keymap, lineNumbers } from '@codemirror/view';
import { tags } from '@lezer/highlight';
import { completeMihomoYaml, yamlLanguage } from './yaml.mjs';

const SEARCH_MATCH_LIMIT = 5000;

const fields = ['proxies', 'proxy-groups', 'proxy-providers', 'rule-providers', 'rules', 'sub-rules',
  'dns', 'mode', 'hosts', 'sniffer', 'ntp', 'ipv6', 'mixed-port', 'port', 'socks-port', 'allow-lan',
  'geox-url', 'listeners', 'tunnels', 'log-level', 'unified-delay', 'tcp-concurrent'];
const variables = ['config', 'main', 'console', 'Array', 'Object', 'String', 'Number', 'Map', 'Set', 'Promise',
  'RegExp', 'Math', 'JSON', 'Date', 'Reflect', 'BigInt', 'undefined'];
const consoleMethods = ['log', 'info', 'warn', 'error', 'debug', 'trace'];

const PLAIN_RULE_TYPES = new Set([
  'DOMAIN', 'DOMAIN-SUFFIX', 'DOMAIN-KEYWORD', 'DOMAIN-WILDCARD', 'DOMAIN-REGEX',
  'GEOSITE', 'GEOIP', 'IP-CIDR', 'IP-CIDR6', 'IP-SUFFIX', 'IP-ASN',
  'SRC-IP-CIDR', 'SRC-IP-CIDR6', 'SRC-PORT', 'DST-PORT', 'IN-PORT', 'IN-TYPE', 'IN-USER', 'IN-NAME',
  'NETWORK', 'UID', 'PROCESS-NAME', 'PROCESS-NAME-REGEX', 'PROCESS-PATH', 'PROCESS-PATH-REGEX',
  'DSCP', 'RULE-SET', 'SUB-RULE', 'AND', 'OR', 'NOT', 'MATCH',
]);

const rulesLanguage = StreamLanguage.define({
  name: 'rules',
  startState() {
    return { segment: 0, parenDepth: 0, afterDash: false };
  },
  token(stream, state) {
    if (stream.sol()) {
      state.segment = 0;
      state.parenDepth = 0;
      state.afterDash = false;
    }
    if (stream.eatSpace()) return null;
    const ch = stream.peek();
    if (ch === '#' && (stream.pos === 0 || /\s/.test(stream.string[stream.pos - 1]))) {
      stream.skipToEnd();
      return 'comment';
    }
    if (!state.afterDash && state.segment === 0 && ch === '-' && stream.match(/^-(?=\s|$)/)) {
      state.afterDash = true;
      return 'punctuation';
    }
    if (ch === ',' && state.parenDepth === 0) {
      stream.next();
      state.segment++;
      return 'punctuation';
    }
    while (!stream.eol()) {
      const c = stream.peek();
      if (c === '(') state.parenDepth++;
      else if (c === ')' && state.parenDepth > 0) state.parenDepth--;
      else if (c === ',' && state.parenDepth === 0) break;
      else if (c === '#' && stream.pos > 0 && /\s/.test(stream.string[stream.pos - 1])) break;
      stream.next();
    }
    const raw = stream.current().trim();
    if (!raw) return null;
    if (state.segment === 0 && PLAIN_RULE_TYPES.has(raw.toUpperCase())) return 'typeName';
    if (raw === 'DIRECT') return 'inserted';
    if (raw === 'REJECT' || raw === 'REJECT-DROP') return 'deleted';
    if (raw === 'no-resolve' || raw === 'src') return 'meta';
    return 'string';
  },
  languageData: { commentTokens: { line: '#' } },
});

function completeConfig(context) {
  const property = context.matchBefore(/\bconfig\[(['"])[\w-]*$/);
  if (property) {
    const from = property.from + 'config['.length + 1;
    return { from, options: fields.map(label => ({ label, type: 'property' })), validFor: /^[\w-]*$/ };
  }
  const consoleProperty = context.matchBefore(/\bconsole\.\w*$/);
  if (consoleProperty) {
    return { from: consoleProperty.from + 'console.'.length, options: consoleMethods.map(label => ({ label, type: 'method' })) };
  }
  const word = context.matchBefore(/\w*/);
  if (!word || (!word.text && !context.explicit)) return null;
  return { from: word.from, options: variables.map(label => ({ label, type: 'variable' })), validFor: /^\w*$/ };
}

// 语法配色与 entry/src/main/ets/components/YamlSourceStyle.ets 保持 1:1 一致。
function theme(dark) {
  return [EditorView.theme({}, { dark }), syntaxHighlighting(HighlightStyle.define([
    { tag: tags.comment, color: dark ? '#8B9E93' : '#5C7267', fontStyle: 'italic' },
    { tag: tags.heading, color: dark ? '#79C0FF' : '#0550AE', fontWeight: '600' },
    { tag: tags.typeName, color: dark ? '#79C0FF' : '#0969DA', fontWeight: '600' },
    { tag: tags.inserted, color: dark ? '#56D364' : '#1A7F37', fontWeight: '600' },
    { tag: tags.deleted, color: dark ? '#FF7B72' : '#CF222E', fontWeight: '600' },
    { tag: [tags.bool, tags.null, tags.atom], color: dark ? '#D8A6FF' : '#8250DF', fontWeight: '600' },
    { tag: [tags.keyword, tags.operatorKeyword], color: dark ? '#D8A6FF' : '#8250DF', fontWeight: '600' },
    { tag: [tags.meta, tags.operator], color: dark ? '#D8A6FF' : '#8250DF' },
    { tag: [tags.string, tags.regexp], color: dark ? '#98D98E' : '#1B6B3A' },
    { tag: tags.number, color: dark ? '#FFCA80' : '#B35300' },
    { tag: tags.punctuation, color: dark ? '#8B949E' : '#57606A' },
    { tag: [tags.function(tags.variableName), tags.function(tags.propertyName)], color: dark ? '#79C0FF' : '#0550AE' },
    { tag: [tags.propertyName, tags.definition(tags.variableName)], color: dark ? '#FFA198' : '#A3371B' },
  ]))];
}

const setSearchMarks = StateEffect.define();
const matchMark = Decoration.mark({ class: 'ark-match' });
const activeMatchMark = Decoration.mark({ class: 'ark-match-active' });

const searchMarkField = StateField.define({
  create() {
    return Decoration.none;
  },
  update(decorations, tr) {
    for (const effect of tr.effects) {
      if (effect.is(setSearchMarks)) return effect.value;
    }
    return tr.docChanged ? decorations.map(tr.changes) : decorations;
  },
  provide: f => EditorView.decorations.from(f),
});

let editor;
let original;
let reported;
let readOnlyMode = false;
let currentLanguage = 'yaml';
let currentChinese = false;
let paintToken = 0;
let pendingOpenSettings = null;
let pendingOpenChunks = [];
let pendingReplaceChunks = [];
let searchState = { query: '', matches: [], current: -1, truncated: false };
let metaTimer = -1;
let scrollRaf = 0;
let lastTopLine = -1;
let scrollListenerTarget = null;
let scrollListenerFn = null;

const wrapping = new Compartment();
const appearance = new Compartment();
const gutterCompartment = new Compartment();
const contentAttributesCompartment = new Compartment();

function buildDecorations(matches, activeIndex) {
  if (!matches.length) return Decoration.none;
  const builder = new RangeSetBuilder();
  for (let i = 0; i < matches.length; i++) {
    const m = matches[i];
    builder.add(m.from, m.to, i === activeIndex ? activeMatchMark : matchMark);
  }
  return builder.finish();
}

function scanMatches(doc, query) {
  if (!query) return { matches: [], truncated: false };
  const needle = query.toLowerCase();
  const needleLen = needle.length;
  const matches = [];
  for (let lineNo = 1; lineNo <= doc.lines; lineNo++) {
    const line = doc.line(lineNo);
    if (line.text.length < needleLen) continue;
    const lower = line.text.toLowerCase();
    let offset = 0;
    while (offset <= lower.length - needleLen) {
      const idx = lower.indexOf(needle, offset);
      if (idx < 0) break;
      matches.push({ from: line.from + idx, to: line.from + idx + needleLen });
      if (matches.length >= SEARCH_MATCH_LIMIT) {
        return { matches, truncated: true };
      }
      offset = idx + needleLen;
    }
  }
  return { matches, truncated: false };
}

function searchSummary() {
  return JSON.stringify({
    total: searchState.matches.length,
    current: searchState.current,
    truncated: searchState.truncated,
  });
}

function applySearchDecorations(scrollToActive) {
  if (!editor) return;
  const effects = [setSearchMarks.of(buildDecorations(searchState.matches, searchState.current))];
  if (scrollToActive && searchState.current >= 0 && searchState.current < searchState.matches.length) {
    const target = searchState.matches[searchState.current];
    effects.push(EditorView.scrollIntoView(target.from, { y: 'center' }));
  }
  editor.dispatch({ effects });
}

function utf8BytesOfDoc(doc) {
  let bytes = 0;
  for (let lineNo = 1; lineNo <= doc.lines; lineNo++) {
    const text = doc.line(lineNo).text;
    for (let i = 0; i < text.length; i++) {
      const code = text.charCodeAt(i);
      if (code < 0x80) bytes += 1;
      else if (code < 0x800) bytes += 2;
      else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
        const low = text.charCodeAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) { bytes += 4; i++; }
        else bytes += 3;
      } else bytes += 3;
    }
    if (lineNo < doc.lines) bytes += 1;
  }
  return bytes;
}

function extractSectionsFromDoc(doc) {
  if (currentLanguage !== 'yaml') return [];
  const sections = [];
  let blockIndent = -1;
  for (let lineNo = 1; lineNo <= doc.lines; lineNo++) {
    const raw = doc.line(lineNo).text;
    const trimmed = raw.trim();
    const indent = raw.length - raw.trimStart().length;
    if (blockIndent >= 0) {
      if (!trimmed || indent > blockIndent) continue;
      blockIndent = -1;
    }
    if (!trimmed || trimmed.startsWith('#')) continue;
    if (indent === 0) {
      const m = /^(['"]?)([^:#\[\]{},\s][^:#\[\]{},]*?)\1\s*:(?:\s|$|[\],}])/.exec(raw);
      if (m) sections.push({ key: m[2].trim(), lineIndex: lineNo - 1 });
    }
    if (/:(?:\s+)[|>][+-]?\d*(?:\s*(?:#.*)?)?$/.test(raw)) {
      blockIndent = indent;
    }
  }
  return sections;
}

function emitMeta() {
  if (!editor) return;
  const doc = editor.state.doc;
  window.ArkEditorStatus?.meta?.(doc.lines, utf8BytesOfDoc(doc), JSON.stringify(extractSectionsFromDoc(doc)));
}

function scheduleMeta() {
  if (metaTimer !== -1) clearTimeout(metaTimer);
  metaTimer = setTimeout(() => {
    metaTimer = -1;
    emitMeta();
  }, 220);
}

function report(update) {
  const { state } = update;
  const canUndo = !readOnlyMode && undoDepth(state) > 0;
  const canRedo = !readOnlyMode && redoDepth(state) > 0;
  if (update.docChanged) {
    scheduleMeta();
    if (searchState.query) {
      const scanned = scanMatches(state.doc, searchState.query);
      searchState.matches = scanned.matches;
      searchState.truncated = scanned.truncated;
      if (searchState.matches.length === 0) searchState.current = -1;
      else if (searchState.current >= searchState.matches.length) searchState.current = 0;
    }
  }
  if (!update.docChanged && reported) return;
  const dirty = !readOnlyMode && !state.doc.eq(original);
  const signature = `${dirty}:${canUndo}:${canRedo}`;
  if (signature !== reported) window.ArkEditorStatus?.changed(dirty, canUndo, canRedo);
  reported = signature;
}

function applyAppearanceVars(settings) {
  const root = document.documentElement;
  root.classList.toggle('dark', Boolean(settings.dark));
  if (settings.chinese !== undefined) currentChinese = Boolean(settings.chinese);
  root.lang = currentChinese ? 'zh-CN' : 'en';
  document.title = ariaLabel(settings);
  if (settings.surface) root.style.setProperty('--surface', settings.surface);
  if (settings.accent) root.style.setProperty('--accent', settings.accent);
  if (settings.divider) root.style.setProperty('--divider', settings.divider);
  if (settings.selectionTonal) root.style.setProperty('--selection-tonal', settings.selectionTonal);
  if (settings.font) root.style.setProperty('--font', `${settings.font}px`);
  if (settings.lineHeight) root.style.setProperty('--line-height', `${settings.lineHeight}px`);
}

function gutterExtensions(showLineNumbers) {
  return showLineNumbers === false ? [] : [lineNumbers(), highlightActiveLineGutter()];
}

function contentAttributes(settings) {
  return EditorView.contentAttributes.of({
    'aria-label': ariaLabel(settings),
    autocapitalize: 'off',
    autocorrect: 'off',
    spellcheck: 'false',
  });
}

function setAppearance(settings) {
  applyAppearanceVars(settings);
  if (!editor) return;
  editor.dispatch({
    effects: [
      appearance.reconfigure(theme(Boolean(settings.dark))),
      wrapping.reconfigure(settings.wrap ? EditorView.lineWrapping : []),
      gutterCompartment.reconfigure(gutterExtensions(settings.lineNumbers)),
      contentAttributesCompartment.reconfigure(contentAttributes(settings)),
    ],
  });
}

function languageExtensions(language, readOnly) {
  if (language === 'yaml') {
    const base = [yamlLanguage];
    if (!readOnly) base.push(autocompletion({ override: [completeMihomoYaml] }));
    return base;
  }
  if (language === 'rules') {
    return [rulesLanguage];
  }
  const base = [javascript()];
  if (!readOnly) {
    base.push(javascriptLanguage.data.of({ autocomplete: completeConfig }), autocompletion());
  }
  return base;
}

function ariaLabel(settings) {
  const lang = settings.language ?? currentLanguage;
  const readOnly = settings.readOnly ?? readOnlyMode;
  const chinese = settings.chinese ?? currentChinese;
  if (chinese) {
    if (lang === 'yaml') return readOnly ? 'YAML 预览' : 'YAML 编辑器';
    if (lang === 'rules') return '规则集编辑器';
    return 'JavaScript 编辑器';
  }
  if (lang === 'yaml') return readOnly ? 'YAML preview' : 'YAML editor';
  if (lang === 'rules') return 'Rule set editor';
  return 'JavaScript editor';
}

function detachScrollListener() {
  if (scrollListenerTarget && scrollListenerFn) {
    scrollListenerTarget.removeEventListener('scroll', scrollListenerFn);
  }
  scrollListenerTarget = null;
  scrollListenerFn = null;
  if (scrollRaf) {
    cancelAnimationFrame(scrollRaf);
    scrollRaf = 0;
  }
  lastTopLine = -1;
}

function attachScrollListener(view) {
  detachScrollListener();
  scrollListenerTarget = view.scrollDOM;
  scrollListenerFn = () => {
    if (scrollRaf) return;
    scrollRaf = requestAnimationFrame(() => {
      scrollRaf = 0;
      if (!editor) return;
      const topBlock = editor.lineBlockAtHeight(editor.scrollDOM.scrollTop);
      const topLineIndex = editor.state.doc.lineAt(topBlock.from).number - 1;
      if (topLineIndex !== lastTopLine) {
        lastTopLine = topLineIndex;
        window.ArkEditorStatus?.scrollLine?.(topLineIndex);
      }
    });
  };
  scrollListenerTarget.addEventListener('scroll', scrollListenerFn, { passive: true });
}

function openDocument(source, settings) {
  detachScrollListener();
  if (metaTimer !== -1) { clearTimeout(metaTimer); metaTimer = -1; }
  editor?.destroy();
  reported = '';
  searchState = { query: '', matches: [], current: -1, truncated: false };
  readOnlyMode = Boolean(settings.readOnly);
  currentLanguage = settings.language === 'yaml' || settings.language === 'rules' ? settings.language : 'javascript';
  currentChinese = Boolean(settings.chinese);
  applyAppearanceVars(settings);

  const extensions = [
    gutterCompartment.of(gutterExtensions(settings.lineNumbers)),
    highlightActiveLine(),
    highlightSpecialChars(),
    indentUnit.of('  '),
    bracketMatching(),
    searchMarkField,
    ...languageExtensions(currentLanguage, readOnlyMode),
    contentAttributesCompartment.of(contentAttributes(settings)),
    wrapping.of(settings.wrap ? EditorView.lineWrapping : []),
    appearance.of(theme(Boolean(settings.dark))),
  ];
  if (readOnlyMode) {
    extensions.push(
      EditorState.readOnly.of(true),
      EditorView.editable.of(false),
    );
  } else {
    extensions.push(
      history(),
      drawSelection(),
      crosshairCursor(),
      indentOnInput(),
      keymap.of([...defaultKeymap, ...historyKeymap, ...completionKeymap]),
      EditorView.updateListener.of(report),
    );
  }
  editor = new EditorView({
    parent: document.querySelector('#editor'),
    state: EditorState.create({ doc: source, extensions }),
  });
  original = editor.state.doc;
  attachScrollListener(editor);
  emitMeta();
  const token = ++paintToken;
  requestAnimationFrame(() => {
    requestAnimationFrame(() => {
      if (token === paintToken) window.ArkEditorStatus?.painted?.();
    });
  });
  return true;
}

function replaceDocumentText(text) {
  if (!editor || readOnlyMode) return false;
  editor.dispatch({ changes: { from: 0, to: editor.state.doc.length, insert: text } });
  return true;
}

window.arkScriptEditor = {
  setTopInset() {},
  open(source, settings) {
    return openDocument(source, settings);
  },
  // 大配置通过分片写入和分片读回，避免单次 runJavaScript 参数或返回值过大。
  beginOpen(settings) {
    pendingOpenSettings = settings;
    pendingOpenChunks = [];
    return true;
  },
  appendChunk(chunk) {
    pendingOpenChunks.push(chunk);
    return true;
  },
  finishOpen() {
    const source = pendingOpenChunks.join('');
    const settings = pendingOpenSettings ?? {};
    pendingOpenChunks = [];
    pendingOpenSettings = null;
    return openDocument(source, settings);
  },
  beginReplace() {
    pendingReplaceChunks = [];
    return true;
  },
  appendReplaceChunk(chunk) {
    pendingReplaceChunks.push(chunk);
    return true;
  },
  finishReplace() {
    const text = pendingReplaceChunks.join('');
    pendingReplaceChunks = [];
    return replaceDocumentText(text);
  },
  replaceDocument: replaceDocumentText,
  appearance: setAppearance,
  length() { return editor ? editor.state.doc.length : 0; },
  slice(from, to) { return editor ? editor.state.doc.sliceString(from, to) : ''; },
  source() { return editor ? editor.state.doc.toString() : ''; },
  selection() {
    if (!editor) return '';
    const { from, to } = editor.state.selection.main;
    return editor.state.sliceDoc(from, to);
  },
  undo() { if (editor && !readOnlyMode) { undo(editor); editor.focus(); } },
  redo() { if (editor && !readOnlyMode) { redo(editor); editor.focus(); } },
  complete() { if (editor && !readOnlyMode) { startCompletion(editor); editor.focus(); } },
  selectAll() { if (editor) { editor.dispatch({ selection: { anchor: 0, head: editor.state.doc.length } }); editor.focus(); } },
  scrollToLine(lineIndex) {
    if (!editor) return;
    const clamped = Math.max(1, Math.min(editor.state.doc.lines, lineIndex + 1));
    const line = editor.state.doc.line(clamped);
    editor.dispatch({
      selection: { anchor: line.from },
      effects: EditorView.scrollIntoView(line.from, { y: 'start', yMargin: 10 }),
    });
  },
  find(query) {
    if (!editor) return searchSummary();
    const q = typeof query === 'string' ? query : '';
    const scanned = scanMatches(editor.state.doc, q);
    searchState = {
      query: q,
      matches: scanned.matches,
      current: scanned.matches.length > 0 ? 0 : -1,
      truncated: scanned.truncated,
    };
    applySearchDecorations(true);
    return searchSummary();
  },
  stepMatch(delta) {
    if (!editor || searchState.matches.length === 0) return searchSummary();
    const len = searchState.matches.length;
    searchState.current = (searchState.current + delta + len) % len;
    applySearchDecorations(true);
    return searchSummary();
  },
  clearSearch() {
    searchState = { query: '', matches: [], current: -1, truncated: false };
    applySearchDecorations(false);
    return searchSummary();
  },
  replaceCurrent(replacement) {
    if (!editor || readOnlyMode || !searchState.query || searchState.current < 0 ||
      searchState.current >= searchState.matches.length) {
      return searchSummary();
    }
    const target = searchState.matches[searchState.current];
    const rep = typeof replacement === 'string' ? replacement : '';
    editor.dispatch({ changes: { from: target.from, to: target.to, insert: rep } });
    const scanned = scanMatches(editor.state.doc, searchState.query);
    searchState.matches = scanned.matches;
    searchState.truncated = scanned.truncated;
    if (scanned.matches.length === 0) {
      searchState.current = -1;
    } else {
      const nextIdx = scanned.matches.findIndex(m => m.from >= target.from + rep.length);
      searchState.current = nextIdx >= 0 ? nextIdx : 0;
    }
    applySearchDecorations(true);
    return searchSummary();
  },
  replaceAll(replacement) {
    if (!editor || readOnlyMode || !searchState.query || searchState.matches.length === 0) {
      return 0;
    }
    const rep = typeof replacement === 'string' ? replacement : '';
    const count = searchState.matches.length;
    const changes = searchState.matches.map(m => ({ from: m.from, to: m.to, insert: rep }));
    editor.dispatch({ changes });
    const scanned = scanMatches(editor.state.doc, searchState.query);
    searchState.matches = scanned.matches;
    searchState.truncated = scanned.truncated;
    searchState.current = scanned.matches.length > 0 ? 0 : -1;
    applySearchDecorations(false);
    return count;
  },
};
