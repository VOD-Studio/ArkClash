import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { test } from 'node:test';

const ts = createRequire(import.meta.url)(process.env.ARKCLASH_TYPESCRIPT);
const source = readFileSync(new URL('../../entry/src/main/ets/client/MitmModuleInput.ets', import.meta.url), 'utf8');
const compiled = ts.transpileModule(source, {
  compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS }
});
const moduleInput = {};
new Function('exports', compiled.outputText)(moduleInput);
const {
  applyMitmModuleEdit, mitmModuleNameIssue, suggestMitmFileName, suggestMitmModuleName, unwrapMitmModuleUrl
} = moduleInput;
const none = new Set();

test('直接 HTTP(S) 模块链接原样保留，自动解包 ShadowStore / Shadowrocket / Surge / Loon / Stash 深链', () => {
  const direct = 'https://raw.githubusercontent.com/ddgksf2013/Modules/main/Adblock.sgmodule';
  assert.equal(unwrapMitmModuleUrl(`  ${direct}  `), direct);

  const srTarget = 'https://raw.githubusercontent.com/zirawell/R-Store/main/Rule/QuanX/Adblock/App/W/微博/filter/weibo.srmodule';
  assert.equal(
    unwrapMitmModuleUrl(`shadowrocket://install?module=${encodeURIComponent(srTarget)}`),
    srTarget
  );
  assert.equal(
    unwrapMitmModuleUrl(`shadowrocket://install?url=${encodeURIComponent(direct)}`),
    direct
  );
  assert.equal(
    unwrapMitmModuleUrl(`surge:///install-module?url=${encodeURIComponent(direct)}`),
    direct
  );
  assert.equal(
    unwrapMitmModuleUrl(`loon://import?plugin=${encodeURIComponent('https://example.com/demo.lpx')}`),
    'https://example.com/demo.lpx'
  );
  assert.equal(
    unwrapMitmModuleUrl(`stash://install-override?url=${encodeURIComponent('https://example.com/demo.stoverride')}`),
    'https://example.com/demo.stoverride'
  );
});

test('直链和安装链接只规范化协议，保留路径、查询参数和片段的大小写及转义', () => {
  const suffix = '://EXAMPLE.test/A%2Fb/Demo.srmodule?Key=Qr%2B+S&A=b#V2';
  for (const scheme of ['HTTP', 'hTtPs']) {
    const target = scheme + suffix;
    const expected = scheme.toLowerCase() + suffix;
    assert.equal(unwrapMitmModuleUrl(target), expected);
    for (const action of ['ShadowRocket://Install?Module=', 'surge:///install-module?url=',
      'surge://install-module?url=', 'loon://import?plugin=', 'stash://install-override?url=']) {
      const link = action + encodeURIComponent(target) + '&other=1';
      assert.equal(unwrapMitmModuleUrl(link), expected);
      assert.equal(suggestMitmModuleName(link, none), 'Demo');
    }
  }
});

test('安装链接按来源选择模块参数，只解码一层并隔离外层片段和无关参数', () => {
  const target = 'https://files.test/a%2Fb/%E4%B8%AD.SRMODULE?x=a%26b&sig=Ab+C%3D#inner';
  const encoded = encodeURIComponent(target);
  const other = encodeURIComponent('https://files.test/other.module');
  for (const [action, key] of [['shadowrocket://install', 'module'], ['loon://import', 'plugin']]) {
    for (const query of [`url=${other}&${key}=${encoded}`, `${key}=${encoded}&url=${other}`,
      `flag&url=${encoded}`, `flag&URL=${encoded}&x=`]) {
      const link = `${action}?${query}#outer&url=${other}`;
      assert.equal(unwrapMitmModuleUrl(link), target);
      assert.equal(suggestMitmModuleName(link, new Set(['中'])), '中 (2)');
    }
    assert.equal(unwrapMitmModuleUrl(`${action}?other=x#${key}=${encoded}`), '');
    assert.equal(unwrapMitmModuleUrl(`${action}?${key}=${encodeURIComponent(encoded)}`), '');
  }
});

test('拒绝非 HTTP(S) 协议、缺失参数或带空白控制字符的模块链接', () => {
  for (const invalid of [
    '',
    '   ',
    'file:///etc/passwd',
    'shadowrocket://install?module=javascript%3Aalert(1)',
    'shadowrocket://install?other=https%3A%2F%2Fexample.com%2Fa.srmodule',
    'https://example.com/has space.sgmodule',
    'https://example.com/bad\nline.sgmodule',
    'unknown://install?url=https%3A%2F%2Fexample.com%2Fa.sgmodule'
  ]) {
    assert.equal(unwrapMitmModuleUrl(invalid), '', invalid);
    assert.equal(suggestMitmModuleName(invalid, none), '', invalid);
  }
});

test('去除常见模块扩展名并从 URL 与 ShadowStore 链接推导默认模块名', () => {
  assert.equal(suggestMitmFileName('Adblock.sgmodule', none), 'Adblock');
  assert.equal(suggestMitmFileName('Weibo.srmodule', none), 'Weibo');
  assert.equal(suggestMitmFileName('Helper.module', none), 'Helper');
  assert.equal(suggestMitmFileName('Tool.lpx', none), 'Tool');

  assert.equal(
    suggestMitmModuleName('https://raw.githubusercontent.com/ddgksf2013/Modules/main/Adblock.sgmodule?ref=main', none),
    'Adblock'
  );
  assert.equal(
    suggestMitmModuleName(
      `shadowrocket://install?module=${encodeURIComponent('https://example.com/path/%E5%A2%A8%E9%B1%BC%E5%8E%BB%E5%B9%BF%E5%91%8A.srmodule')}`,
      none
    ),
    '墨鱼去广告'
  );
  assert.equal(suggestMitmModuleName('https://example.com/', none), '');
  assert.equal(suggestMitmModuleName('https://example.com?path=/demo.module', none), '');
});

test('本地和远程名称在 120 字节内按完整码点截断，重名序号计入预算', () => {
  const base = '𠮷'.repeat(30);
  const file = `${base}多余.srmodule`;
  const url = `https://example.test/${encodeURIComponent(file)}`;
  const taken = new Set();
  for (const expected of [base, `${base.slice(0, -2)} (2)`, `${base.slice(0, -2)} (3)`]) {
    assert.equal(suggestMitmFileName(file, taken), expected);
    assert.equal(suggestMitmModuleName(url, taken), expected);
    assert.equal(Buffer.byteLength(expected), 120);
    taken.add(expected);
  }
  assert.equal(suggestMitmFileName('中'.repeat(39) + '𠮷.module', none), '中'.repeat(39));
  assert.equal(mitmModuleNameIssue('中'.repeat(40), '', none), '');
  for (const name of [base + 'x', 'a\0b', 'a\nb', 'a\rb']) {
    assert.equal(mitmModuleNameIssue(name, '', none), 'mitm_module_name_invalid');
  }
});

test('重名序号跨十时仍容纳完整 UTF-8 码点，直接导入与安装链接采用同一可保存名称', () => {
  for (const unit of ['a', 'é', '汉', '𠮷']) {
    const file = `${unit.repeat(120)}.srmodule`;
    const url = `https://example.test/${encodeURIComponent(file)}`;
    const taken = new Set();
    for (let n = 1; n <= 11; n++) {
      const name = suggestMitmFileName(file, taken);
      assert.equal(suggestMitmModuleName(`shadowrocket://install?module=${encodeURIComponent(url)}`, taken), name);
      assert.equal(mitmModuleNameIssue(name, '', taken), '');
      assert.equal(name.isWellFormed(), true);
      assert.equal(taken.has(name), false);
      const suffix = n === 1 ? '' : ` (${n})`;
      assert.ok(name.endsWith(suffix));
      const stem = name.slice(0, name.length - suffix.length);
      assert.ok(file.startsWith(stem));
      assert.ok(Buffer.byteLength(name) <= 120 && Buffer.byteLength(name + unit) > 120);
      taken.add(name);
    }
  }
});

test('重复新增、改成其他模块名或使用配置自带模块名均不覆盖；编辑只迁移原模块策略', () => {
  const first = { name: 'A', url: 'https://example.test/old', enabled: false, interval: 900, format: 'sgmodule' };
  const second = { name: 'B', path: 'mitm/modules/b.module', enabled: true };
  const original = { enabled: false, modules: [first, second], policyMappings: [{ module: 'A' }, { module: 'B' }] };
  const draft = structuredClone(original);
  const taken = new Set(['A', 'B', 'YAML']);
  const edit = (name, oldName) => applyMitmModuleEdit(draft,
    { name, enabled: false, url: 'https://example.test/new' }, oldName, taken);
  for (const [name, oldName] of [['A', ''], ['B', 'A'], ['YAML', ''], ['YAML', 'A']]) {
    assert.throws(() => edit(name, oldName), /mitm_module_name_duplicate/);
    assert.deepEqual(draft, original);
  }
  assert.throws(() => edit('C', 'removed'), /mitm_settings_conflict/);
  assert.deepEqual(draft, original);
  edit('A', 'A');
  assert.deepEqual(draft.modules, [{ ...first, url: 'https://example.test/new' }, second]);
  edit('C', 'A');
  assert.deepEqual(draft.policyMappings, [{ module: 'C' }, { module: 'B' }]);
  assert.equal(draft.modules[0].name, 'C');
  edit('B (2)', '');
  assert.deepEqual(draft.modules.map(m => m.name), ['C', 'B', 'B (2)']);
  assert.deepEqual(draft.modules[1], second);
});

test('已展开模块随运行快照原地更新告警与开关，离线回落到托管项且隐藏项仍占名', () => {
  const page = readFileSync(new URL('../../entry/src/main/ets/features/mitm/MitmModulesPage.ets', import.meta.url), 'utf8');
  const item = page.match(/^class MitmModuleViewItem \{[\s\S]*?^}/m)[0].replace(/@Trace\s+/g, '');
  const methods = ['sameWarnings', 'obtainItem', 'syncItems'].map(name =>
    page.match(new RegExp(`^  private ${name}\\([\\s\\S]*?^  \\}`, 'm'))[0]).join('\n');
  const code = ts.transpileModule(`${item}
    class ModuleList {
      itemPool = new Map();
      visibleItems = [];
      query = '';
      ${methods}
    }
    module.exports = ModuleList;`, {
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const mod = {};
  new Function('module', code)(mod);
  const list = new mod.exports();
  list.settings = { modules: [{ name: 'Store', path: 'mitm/modules/demo.module', enabled: false }] };
  const remote = { name: 'Store', source: 'https://example.test/store.module', enabled: true,
    rules: 1, warnings: [{ reason: 'unknown_rule_policy', directive: 'PROXY', line: 0 }] };
  list.runtimeModules = [remote, { ...remote, name: 'Other', source: 'https://example.test/other.module' }];
  list.syncItems();
  const card = list.visibleItems.find(item => item.name === 'Store');
  assert.equal(card.enabled, true);
  assert.equal(card.warnings[0].directive, 'PROXY');
  list.query = 'Other';
  list.syncItems();
  assert.deepEqual(list.visibleItems.map(item => item.name), ['Other']);
  assert.equal(mitmModuleNameIssue('Store', '', list.takenNames), 'mitm_module_name_duplicate');
  list.query = '';
  list.runtimeModules = [{ ...remote, enabled: false, rules: 2,
    warnings: [{ reason: 'unknown_rule_policy', directive: 'OtherPolicy', line: 0 }] }];
  list.syncItems();
  assert.equal(card.warnings[0].directive, 'OtherPolicy');
  assert.equal(card.enabled, false);
  assert.equal(card.rules, 2);
  list.runtimeModules = [];
  list.syncItems();
  assert.deepEqual(list.visibleItems.map(item => item.name), ['Store']);
  assert.equal(card.isRemote, false);
  assert.equal(card.source, 'mitm/modules/demo.module');
  assert.deepEqual(card.warnings, []);
  assert.equal(card.rules, 0);
  assert.equal(list.hasRemoteModules, false);
});

test('同标签批量启停同步托管重写和 Map Local，不能把其他标签或仅运行时规则存入草稿', async () => {
  const page = readFileSync(new URL('../../entry/src/main/ets/features/mitm/MitmRewritesPage.ets', import.meta.url), 'utf8');
  const toggle = page.match(/^  private async toggleTagGroup\([\s\S]*?^  \}/m)[0];
  const code = ts.transpileModule(`class Rules { ${toggle} }\nmodule.exports = Rules;`, {
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const mod = {};
  const runtime = [
    { id: 'img', tag: 'block', isManaged: true, enabled: true },
    { id: 'file', tag: 'block', isManaged: true, enabled: false },
    { id: 'builtin', tag: 'block', isManaged: false, enabled: false },
    { id: 'allow', tag: 'allow', isManaged: true, enabled: true }
  ];
  let saved = { revision: 1, rewrites: [{ id: 'img', enabled: true }, { id: 'allow', enabled: true }],
    mapLocals: [{ id: 'file', enabled: false }] };
  const patch = async (_dir, tag, enabled) => {
    for (const rule of runtime) if (rule.tag === tag) rule.enabled = enabled;
  };
  const save = async (_context, revision, draft) => {
    assert.equal(revision, saved.revision);
    saved = { ...draft, revision: revision + 1 };
    return saved;
  };
  new Function('module', 'cloneMitmSettings', 'patchMitmRewriteByTag', 'saveMitmSettings', code)(
    mod, structuredClone, patch, save);
  const rules = new mod.exports();
  Object.assign(rules, {
    conn: { coreReady: true }, context: () => ({ filesDir: '/sandbox' }),
    rows: { values: () => runtime.map(rule => ({ rule, tag: rule.tag })) },
    settings: structuredClone(saved), async refresh() { this.settings = structuredClone(saved); }
  });
  for (const enabled of [true, false]) {
    await rules.toggleTagGroup('block');
    assert.deepEqual(runtime.map(r => r.enabled), [enabled, enabled, enabled, true]);
    assert.deepEqual(saved.rewrites, [{ id: 'img', enabled }, { id: 'allow', enabled: true }]);
    assert.deepEqual(saved.mapLocals, [{ id: 'file', enabled }]);
  }
});

test('MitmLabels 正确映射 jq 重写徽标、Shadowrocket 格式徽标与全部 MITM 错误码', () => {
  const labelsSource = readFileSync(
    new URL('../../entry/src/main/ets/features/mitm/MitmLabels.ets', import.meta.url),
    'utf8'
  );
  const labelsCompiled = ts.transpileModule(labelsSource, {
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS }
  });
  const labels = {};
  new Function('exports', '$r', labelsCompiled.outputText)(labels, (key) => key);

  assert.equal(labels.mitmRuleKindShort('request-body-jq'), 'REQ-JQ');
  assert.equal(labels.mitmRuleKindShort('response-body-jq'), 'RES-JQ');
  assert.equal(labels.mitmRuleKindShort('response-body'), 'RES-B');
  assert.equal(labels.mitmModuleFormatShort('srmodule', ''), 'SR');
  assert.equal(labels.mitmModuleFormatShort('sgmodule', 'https://example.test/app.SRMODULE?version=3'), 'SR');
  assert.equal(labels.mitmModuleFormatShort('sgmodule', 'mitm/modules/123_demo.module'), 'SR');
  assert.equal(labels.mitmModuleFormatShort(null, 'https://example.test/app.module#ref'), 'SR');
  assert.equal(labels.mitmModuleFormatShort('sgmodule', 'https://example.test/x.sgmodule?next=/app.module'), 'SG');
  assert.equal(labels.mitmModuleFormatShort('sgmodule', 'https://example.module'), 'SG');
  assert.equal(labels.mitmModuleFormatShort('plugin', 'https://example.test/app.module'), 'LN');

  assert.equal(labels.mitmErrorText('mitm_module_load_failed'), 'app.string.mitm_err_module_load');
  assert.equal(labels.mitmErrorText('mitm_module_not_found'), 'app.string.mitm_err_module_not_found');
  assert.equal(labels.mitmErrorText('mitm_module_http_failed'), 'app.string.mitm_err_module_http');
  assert.equal(labels.mitmErrorText('mitm_module_network_failed'), 'app.string.mitm_err_module_network');
  assert.equal(labels.mitmErrorText('mitm_module_compile_failed'), 'app.string.mitm_err_module_compile');
  assert.equal(labels.mitmErrorText('mitm_canceled'), 'app.string.mitm_err_unavailable');
  assert.equal(labels.mitmErrorText('mitm_settings_apply_failed'), 'app.string.mitm_err_generic');
  assert.equal(labels.mitmErrorText('mitm_settings_io'), 'app.string.mitm_err_generic');
});

