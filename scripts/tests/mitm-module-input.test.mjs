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
const { stripMitmModuleExtension, suggestMitmModuleName, unwrapMitmModuleUrl } = moduleInput;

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
    assert.equal(suggestMitmModuleName(invalid), '', invalid);
  }
});

test('去除常见模块扩展名并从 URL 与 ShadowStore 链接推导默认模块名', () => {
  assert.equal(stripMitmModuleExtension('Adblock.sgmodule'), 'Adblock');
  assert.equal(stripMitmModuleExtension('Weibo.srmodule'), 'Weibo');
  assert.equal(stripMitmModuleExtension('Helper.module'), 'Helper');
  assert.equal(stripMitmModuleExtension('Tool.lpx'), 'Tool');

  assert.equal(
    suggestMitmModuleName('https://raw.githubusercontent.com/ddgksf2013/Modules/main/Adblock.sgmodule?ref=main'),
    'Adblock'
  );
  assert.equal(
    suggestMitmModuleName(
      `shadowrocket://install?module=${encodeURIComponent('https://example.com/path/%E5%A2%A8%E9%B1%BC%E5%8E%BB%E5%B9%BF%E5%91%8A.srmodule')}`
    ),
    '墨鱼去广告'
  );
  assert.equal(suggestMitmModuleName('https://example.com/'), '');

  // 超长中文文件名按 UTF-8 字节截断在 120 字节以内，且不截断半个字符。
  const longName = '去广告模块'.repeat(20);
  const suggested = suggestMitmModuleName(`https://example.com/${encodeURIComponent(longName)}.srmodule`);
  assert.ok(Buffer.byteLength(suggested, 'utf8') <= 120);
  assert.ok(suggested.length > 0);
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
  assert.equal(labels.mitmModuleFormatShort('srmodule'), 'SR');
  assert.equal(labels.mitmModuleFormatShort('sgmodule'), 'SG');

  assert.equal(labels.mitmErrorText('mitm_module_load_failed'), 'app.string.mitm_err_module_load');
  assert.equal(labels.mitmErrorText('mitm_canceled'), 'app.string.mitm_err_unavailable');
  assert.equal(labels.mitmErrorText('mitm_settings_apply_failed'), 'app.string.mitm_err_generic');
  assert.equal(labels.mitmErrorText('mitm_settings_io'), 'app.string.mitm_err_generic');
});

