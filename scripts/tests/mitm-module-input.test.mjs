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

