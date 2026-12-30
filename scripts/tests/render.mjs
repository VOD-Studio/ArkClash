import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { resolve } from 'node:path';
import { withBrowser } from './chromium.mjs';

const editorDir = 'scripts/script-editor';
const raw = 'entry/src/main/resources/rawfile/script-editor';
const esbuild = createRequire(resolve(editorDir, 'package.json'))('esbuild');
const source = (rev, file) => rev === 'current' ? readFileSync(file) : execFileSync('git', ['show', `${rev}:${file}`]);
const round = n => +n.toFixed(3);
const parse = color => color.match(/[\d.]+/g).map(Number);
const luminance = rgb => {
  const [r, g, b] = rgb.map(v => v / 255).map(v => v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};
function contrast(color, bg, opacity = 1, tile = bg) {
  const alpha = (color[3] ?? 1) * opacity;
  const fg = bg.map((v, i) => Math.max(0, Math.min(255, v + alpha * (color[i] - tile[i]))));
  const a = luminance(fg), b = luminance(bg);
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
}

async function landing({ open, evaluate, pixels }, rev, check) {
  const css = rev === 'current' ? null : source(rev, 'website/src/styles/landing.css');
  const page = readFileSync('website/dist/index.html');
  await open('ArkClash/', path => {
    if (path === '/ArkClash/') return ['text/html; charset=utf-8', page];
    if (/^\/ArkClash\/_astro\/[\w.-]+\.css$/.test(path)) {
      return ['text/css', css ?? readFileSync(`website/dist/${path.slice(10)}`)];
    }
    if (/^\/ArkClash\/(?:_astro|assets)\/[\w./-]+\.(js|svg)$/.test(path)) {
      return [path.endsWith('.js') ? 'text/javascript' : 'image/svg+xml', readFileSync(`website/dist/${path.slice(10)}`)];
    }
  });
  for (const theme of ['light', 'dark']) {
    const start = await evaluate(theme => {
      const doc = document.documentElement;
      scrollTo({ top: 0, behavior: 'instant' });
      if (doc.dataset.theme !== theme) document.querySelector('[data-theme-switch]').click();
      const toggle = document.querySelector('.hero [data-connect]');
      if (toggle.getAttribute('aria-pressed') !== 'true') toggle.click();
      toggle.click();
      return [doc.dataset.theme, toggle.getAttribute('aria-pressed'), getComputedStyle(doc).colorScheme];
    }, theme);
    assert.deepEqual(start, [theme, 'false', theme]);
    for (const [accent, phase] of [['idle', 0], ['blue', 0], ['blue', 0.5], ['blue', 1], ['purple', 1], ['green', 1], ['orange', 1]]) {
      const box = await evaluate(async (accent, phase) => {
        const toggle = document.querySelector('.hero [data-connect]');
        if (accent !== 'idle') {
          document.querySelector(`[data-accent-choice][data-accent="${accent}"]`).click();
          if (toggle.getAttribute('aria-pressed') !== 'true') toggle.click();
        }
        const aurora = document.querySelector('.hero-aurora');
        let animated = 0;
        for (const a of aurora.getAnimations({ subtree: true })) {
          if (a instanceof CSSTransition) a.finish();
          else {
            a.pause();
            a.currentTime = a.effect.getTiming().duration * phase;
            animated++;
          }
        }
        await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
        const hint = document.querySelector('.demo-hint');
        const range = document.createRange();
        range.selectNodeContents(hint);
        const rect = range.getBoundingClientRect();
        return { color: getComputedStyle(hint).color, x: Math.floor(rect.left), y: Math.floor(rect.top) - 2,
          w: Math.ceil(rect.width), h: Math.ceil(rect.height) + 5, animated, accent: document.documentElement.dataset.accent,
          connected: toggle.getAttribute('aria-pressed') };
      }, accent, phase);
      assert.equal(box.connected, String(accent !== 'idle'));
      if (accent !== 'idle') {
        assert.equal(box.accent, accent);
        assert.ok(box.animated > 0, 'No live aurora animation');
      }
      const { x, y, w, h } = box;
      assert.ok(w > 0 && h > 5 && x >= 0 && y >= 0 && y + h < 1080);
      const pixel = await pixels(x, y, w, h);
      const ink = parse(box.color);
      let worst = Infinity, bg;
      // 两侧紧邻实际字框的扫描线，保留模糊、渐变和多层重叠，不把抗锯齿当背景。
      for (let i = x; i < x + w; i++) for (const j of [y, y + h - 1]) {
        const sample = pixel(i, j);
        const ratio = contrast(ink, sample);
        if (ratio < worst) { worst = ratio; bg = sample; }
      }
      check(`${theme}.hero.${accent}.${phase}`, worst >= 4.5, { ink, bg, ratio: round(worst) });
    }
    for (const entry of [true, false]) {
      const label = await evaluate(async entry => {
        const el = document.querySelector('[data-mode-hint]');
        const card = el.closest('article');
        if (entry) scrollBy({ top: el.getBoundingClientRect().bottom - innerHeight + 6, behavior: 'instant' });
        else card.scrollIntoView({ block: 'center', behavior: 'instant' });
        await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
        const r = el.getBoundingClientRect();
        const style = getComputedStyle(card);
        return { x: Math.floor(r.left) - 5, y: Math.floor(r.top + r.height / 2), bottom: r.bottom, top: r.top,
          scroll: scrollY, color: getComputedStyle(el).color, opacity: +style.opacity, tile: style.backgroundColor,
          clipped: card.getBoundingClientRect().bottom > innerHeight };
      }, entry);
      assert.ok(label.top > 0 && label.bottom <= 1080 && label.top < label.bottom && label.clipped === entry);
      const pixel = await pixels(label.x, label.y + label.scroll, 1, 1);
      const bg = pixel(label.x, label.y + label.scroll);
      const ink = parse(label.color), tile = parse(label.tile);
      // 整张卡片作为一层参与透明合成，字迹只替换同层底色，不对已混合的底色再加一次透明度。
      const ratio = contrast(ink, bg, label.opacity, tile);
      check(`${theme}.card.${entry ? 'enter' : 'settled'}`, ratio >= 4.5,
        { ink, bg, tile, opacity: round(label.opacity), bottom: round(label.bottom), ratio: round(ratio) });
    }
  }
}

async function editor({ open, send, evaluate, pixels }, rev, check) {
  const { outputFiles } = await esbuild.build({
    stdin: { contents: source(rev, `${editorDir}/editor.mjs`), resolveDir: resolve(editorDir) },
    bundle: true, minify: true, target: 'chrome100', legalComments: 'none', write: false,
    plugins: [{ name: 'revision', setup(build) {
      build.onLoad({ filter: /\/yaml\.mjs$/ }, () => ({ contents: source(rev, `${editorDir}/yaml.mjs`) }));
    } }],
  });
  const files = new Map([
    ['/index.html', ['text/html; charset=utf-8', source(rev, `${raw}/index.html`)]],
    ['/style.css', ['text/css', source(rev, `${raw}/style.css`)]],
    ['/editor.js', ['text/javascript', outputFiles[0].contents]],
  ]);
  await open('index.html', path => files.get(path));
  const yaml = 'mode: rule\nipv6: true\nlog-level: info';
  const cases = [
    [{ language: 'yaml', readOnly: false, chinese: false, dark: false }, 'en', 'YAML editor'],
    [{ chinese: true, dark: true }, 'zh-CN', 'YAML 编辑器'],
    [{ dark: false }, 'zh-CN', 'YAML 编辑器'],
    [{ language: 'yaml', readOnly: true, chinese: true, dark: true }, 'zh-CN', 'YAML 预览'],
    [{ chinese: false, dark: false }, 'en', 'YAML preview'],
    [{ dark: true }, 'en', 'YAML preview'],
    [{ language: 'rules', readOnly: false, chinese: true, dark: true }, 'zh-CN', '规则集编辑器'],
    [{ chinese: false, dark: true }, 'en', 'Rule set editor'],
    [{ language: 'javascript', readOnly: false, chinese: false, dark: false }, 'en', 'JavaScript editor'],
    [{ chinese: true, dark: false }, 'zh-CN', 'JavaScript 编辑器'],
    [{ language: 'yaml', readOnly: false, chinese: false, dark: false }, 'en', 'YAML editor'],
  ];
  let readOnly;
  for (const [i, [settings, lang, name]] of cases.entries()) {
    if (settings.language) readOnly = settings.readOnly;
    await evaluate((settings, yaml) => {
      if (settings.language) window.arkScriptEditor.open(yaml, settings);
      else window.arkScriptEditor.appearance(settings);
    }, settings, yaml);
    if (i === 0) for (const type of ['rawKeyDown', 'keyUp']) {
      await send('Input.dispatchKeyEvent', { type, key: 'Tab', code: 'Tab', windowsVirtualKeyCode: 9 });
    }
    const info = await evaluate(async () => {
      await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
      const text = document.querySelector('.cm-content');
      const api = window.arkScriptEditor;
      return { lang: document.documentElement.lang, title: document.title, label: text.getAttribute('aria-label'),
        editable: text.isContentEditable, source: api.source(), theme: getComputedStyle(document.documentElement).colorScheme,
        focused: document.activeElement === text && text.matches(':focus-visible') };
    });
    const theme = settings.dark ? 'dark' : 'light';
    const { nodes } = await send('Accessibility.getFullAXTree');
    const textbox = nodes.find(n => n.role.value === 'textbox');
    assert.ok(textbox, 'No accessible editor');
    const ax = textbox.name.value;
    check(`step${i}.locale`, info.lang === lang && info.title === name, { lang: info.lang, title: info.title, expected: [lang, name] });
    check(`step${i}.name`, info.label === name && ax === name, { label: info.label, ax, expected: name });
    check(`step${i}.mode`, info.theme === theme && info.editable === !readOnly && info.source === yaml,
      { theme: info.theme, editable: info.editable, intact: info.source === yaml });
    if (readOnly) {
      const blocked = await evaluate(yaml => !window.arkScriptEditor.replaceDocument('edited') && window.arkScriptEditor.source() === yaml, yaml);
      check(`step${i}.readOnly`, blocked, { blocked });
    }
    if (i > 1) continue;
    assert.ok(info.focused, 'Keyboard Tab must focus the editable CodeMirror surface');
    const samples = await evaluate(() => {
      const data = {};
      const gutters = [...document.querySelectorAll('.cm-lineNumbers .cm-gutterElement')];
      const lines = document.querySelectorAll('.cm-content .cm-line');
      for (const [index, state] of ['active', 'normal'].entries()) {
        const number = gutters.find(n => n.textContent === String(index + 1) && n.checkVisibility({ visibilityProperty: true }));
        const colon = [...lines[index].querySelectorAll('span')].find(n => n.textContent === ':');
        for (const [kind, el] of [['gutter', number], ['punct', colon]]) {
          const r = el.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) throw new Error('Missing visible label');
          data[`${kind}.${state}`] = { color: getComputedStyle(el).color, x: kind === 'gutter' ? Math.floor(r.left + 4) : 320,
            y: Math.floor((r.top + r.bottom) / 2) };
        }
      }
      return data;
    });
    const pixel = await pixels(0, 0, 360, 70);
    for (const [kind, { color, x, y }] of Object.entries(samples)) {
      const ink = parse(color), bg = pixel(x, y);
      const ratio = contrast(ink, bg);
      check(`${theme}.${kind}`, ratio >= 4.5, { ink, bg, ratio: round(ratio) });
    }
    const ring = [pixel(240, 0), pixel(240, 1)], inner = pixel(240, 4);
    const ratio = Math.min(...ring.map(rgb => contrast(rgb, inner)));
    check(`${theme}.focus`, ratio >= 3, { ring, inner, ratio: round(ratio) });
  }
  const updated = await evaluate(() => window.arkScriptEditor.replaceDocument('mode: direct') && window.arkScriptEditor.source() === 'mode: direct');
  check('reopened.write', updated, { updated });
}

const mode = process.argv[2];
assert.ok(['render', 'render-history'].includes(mode));
await withBrowser(async browser => {
  const problems = [];
  for (const [suite, fixes, witnesses] of [
    [landing, ['9519eae2', '997db395'], ['light.hero.blue.1', 'light.card.enter', 'dark.card.enter']],
    [editor, ['250100c6'], ['step0.locale', 'step1.locale', 'step1.name', 'step4.name',
      'light.gutter.normal', 'dark.gutter.normal', 'light.gutter.active', 'dark.gutter.active',
      'light.punct.normal', 'light.punct.active', 'light.focus', 'dark.focus']],
  ]) {
    for (const rev of mode === 'render' ? ['current'] : fixes.flatMap(id => [`${id}^`, id])) {
      const failures = [];
      let checks = 0;
      const resolved = rev === 'current' ? rev : execFileSync('git', ['rev-parse', rev], { encoding: 'utf8' }).trim();
      await suite(browser, rev, (test, ok, data) => {
        if (!ok || data.ratio !== undefined) console.log(JSON.stringify({ suite: suite.name, rev, test, ok, ...data }));
        checks++;
        if (!ok) failures.push(test);
      });
      const negative = rev.endsWith('^');
      const unexpected = negative ? witnesses.filter(test => !failures.includes(test)) : failures;
      if (unexpected.length) problems.push({ suite: suite.name, rev, unexpected });
      console.log(JSON.stringify({ suite: suite.name, rev, resolved, negative, checks, failures, unexpected }));
    }
  }
  if (problems.length) {
    console.error(JSON.stringify({ problems }));
    process.exitCode = 1;
  }
});
