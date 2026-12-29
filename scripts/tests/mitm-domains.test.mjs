import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { test } from 'node:test';

const ts = createRequire(import.meta.url)(process.env.ARKCLASH_TYPESCRIPT);
const source = readFileSync(new URL('../../entry/src/main/ets/client/MitmDomains.ets', import.meta.url), 'utf8');
const compiled = ts.transpileModule(source, {
  compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS }
});
const domains = {};
new Function('exports', compiled.outputText)(domains);
const { mitmDomainHost, parseMitmDomains } = domains;

test('直接保存网址只写入主机名，路径、端口和查询中的逗号不生成额外规则', () => {
  const url = ' HTTPS://Api.Example.com.:8443/items?q=one,*.example.org#-api.example.com ';
  assert.equal(mitmDomainHost('http://Example.com?redirect=https://other.test'), 'example.com');
  assert.deepEqual(parseMitmDomains('', url, false).hostname, ['api.example.com']);
  assert.deepEqual(parseMitmDomains('', url, true).hostname, ['api.example.com', '*.api.example.com']);
  assert.deepEqual(parseMitmDomains(' \n ', '', true).hostname, []);
});

test('单域名入口拒绝凭据、模糊主机、IP 及规则语法，不把无效输入降级成仅保存旧列表', () => {
  for (const input of [
    'https://user:secret@example.com/', 'https://example.com@other.test/', 'https://example.com\\@other.test/',
    'ftp://example.com', 'example.com/path', 'example.com:443', 'http://example.com:0', 'http://example.com:65536',
    '192.0.2.1', 'http://[2001:db8::1]/', 'http://0x7f.1/', '127.0.0.1.', '*.example.com', '-example.com',
    'example.com,other.test', 'example.com\nother.test', 'api..example.com', 'a-.example.com', `${'x'.repeat(64)}.test`
  ]) {
    assert.equal(mitmDomainHost(input), '', input);
    assert.equal(parseMitmDomains('existing.test', input, true).issue, 'domain', input);
  }
});

test('批量编辑保留排除、通配及 IP 网段，新增子域规则时不重复写入根域名', () => {
  const text = 'Example.com.\r\n-example.com\r\nEXAMPLE.com\napi-*.test\n-*.skip.test\n192.0.2.1\n-192.0.2.0/24\n[::1]\n2001:db8::/64';
  assert.deepEqual(parseMitmDomains(text, 'example.com', true).hostname, [
    'example.com', '-example.com', 'api-*.test', '-*.skip.test', '192.0.2.1', '-192.0.2.0/24', '::1', '2001:db8::/64',
    '*.example.com'
  ]);
  assert.equal(parseMitmDomains(text, 'example.com', false).issue, 'duplicate');
  assert.deepEqual(parseMitmDomains('*\n-::ffff:192.0.2.1', '', false).hostname, ['*', '-::ffff:192.0.2.1']);
});

test('批量输入网址、混合分隔符或错误网段时定位原始行且不返回部分规则', () => {
  for (const line of ['https://example.com?q=a,*.other.test', 'example.com,other.test', 'api.test:443', '-',
    '192.0.2.300', '192.0.2.1/33', '2001:db8::/129', '2001::1::2', '2001:db8:::', 'x.test/24']) {
    assert.deepEqual(parseMitmDomains(`first.test\n\n${line}\nlast.test`, '', false),
      { hostname: [], issue: 'line', invalidLine: 3 }, line);
  }
});

test('只剩一个位置时不能把包含子域名的请求拆成仅保存根域名', () => {
  const text = Array.from({ length: 255 }, (_, index) => `host${index}.test`).join('\n');
  assert.equal(parseMitmDomains(text, 'new.test', true).issue, 'limit');
  assert.equal(parseMitmDomains(text, 'host0.test', true).hostname.at(-1), '*.host0.test');
});
