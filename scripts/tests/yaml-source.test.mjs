import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import test from 'node:test';

const require = createRequire(import.meta.url);
const ts = require(process.env.ARKCLASH_TYPESCRIPT);
const modelPath = new URL('../../entry/src/main/ets/components/YamlSourceModel.ets', import.meta.url);

function loadModel() {
  const loaded = { exports: {} };
  const input = readFileSync(modelPath, 'utf8');
  const compiled = ts.transpileModule(input, {
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS }
  });
  new Function('exports', 'require', compiled.outputText)(loaded.exports, require);
  return loaded.exports;
}

const model = loadModel();

function tokenValues(lineText, tokens) {
  return tokens.map((t) => ({ text: lineText.slice(t.start, t.start + t.length), kind: t.kind }));
}

test('空文本与顶层大纲提取（含 CRLF、引号键与二分查找）', () => {
  const emptyDoc = model.parseYamlSourceDocument('');
  assert.equal(emptyDoc.lines.length, 0);
  assert.equal(emptyDoc.sections.length, 0);
  assert.equal(emptyDoc.byteSize, 0);
  assert.equal(model.activeSectionForLine(emptyDoc.sections, 0), -1);

  const yaml = [
    '# 顶部注释',
    'mixed-port: 7890',
    'allow-lan: true',
    'dns:',
    '  enable: true',
    '"proxies":',
    '  - name: 香港-01',
    'rules:',
    '  - DOMAIN-SUFFIX,example.com,DIRECT',
    ''
  ].join('\r\n');

  const doc = model.parseYamlSourceDocument(yaml);
  assert.deepEqual(doc.sections, [
    { key: 'mixed-port', lineIndex: 1 },
    { key: 'allow-lan', lineIndex: 2 },
    { key: 'dns', lineIndex: 3 },
    { key: 'proxies', lineIndex: 5 },
    { key: 'rules', lineIndex: 7 }
  ]);
  assert.equal(doc.lines[1].text, 'mixed-port: 7890');
  assert.equal(doc.lines[8].inRulesSection, true);
  assert.equal(doc.lines[6].inRulesSection, false);
  assert.equal(model.activeSectionForLine(doc.sections, 0), -1);
  assert.equal(model.activeSectionForLine(doc.sections, 4), 2);
  assert.equal(model.activeSectionForLine(doc.sections, 8), 4);
});

test('锚点、合并键与块标量混排时预览与编辑大纲一致，搜索位置按原文计而大小按 UTF-8 计', () => {
  for (const eol of ['\n', '\r\n']) {
    for (const style of ['|-', '>2+', '|2']) {
      const text = [
        'base: &base {type: select}', 'proxy-groups:', '  - <<: *base', '    name: "𠮷组"',
        `note: ${style} # 示例`, '  rules:', '    - MATCH,𠮷组', '', '"rules":', '  - MATCH,𠮷组', ''
      ].join(eol);
      const expected = [
        { key: 'base', lineIndex: 0 }, { key: 'proxy-groups', lineIndex: 1 },
        { key: 'note', lineIndex: 4 }, { key: 'rules', lineIndex: 8 }
      ];
      const doc = model.parseYamlSourceDocument(text);
      assert.deepEqual(doc.sections, expected);
      assert.deepEqual(model.extractYamlSections(text), expected);
      assert.equal(doc.byteSize, Buffer.byteLength(text));
      assert.equal(doc.lines[6].inBlockScalar, true);
      assert.equal(doc.lines[6].inRulesSection, false);
      assert.equal(doc.lines[9].inRulesSection, true);
      const hits = model.findYamlMatches(doc.lines, '组').matches;
      assert.deepEqual(hits.map(hit => hit.lineIndex), [3, 6, 9]);
      for (const hit of hits) {
        const line = doc.lines[hit.lineIndex].text;
        assert.equal(line.slice(hit.start, hit.start + hit.length), '组');
      }
    }
  }
});

test('多行块标量（含空行与退出缩进）追踪正确', () => {
  const yaml = [
    'tls:',
    '  certificate: |-',
    '    -----BEGIN CERTIFICATE-----',
    '',
    '    MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A',
    '  private-key: >',
    '    line-a',
    'mode: rule'
  ].join('\n');

  const doc = model.parseYamlSourceDocument(yaml);
  assert.equal(doc.lines[1].inBlockScalar, false);
  assert.equal(doc.lines[2].inBlockScalar, true);
  assert.equal(doc.lines[3].inBlockScalar, true);
  assert.equal(doc.lines[4].inBlockScalar, true);
  assert.equal(doc.lines[5].inBlockScalar, false);
  assert.equal(doc.lines[6].inBlockScalar, true);
  assert.equal(doc.lines[7].inBlockScalar, false);

  const blockTokens = tokenValues(doc.lines[2].text, model.tokenizeYamlLine(doc.lines[2].text, true, false));
  assert.deepEqual(blockTokens, [{ text: '-----BEGIN CERTIFICATE-----', kind: 'string' }]);
});

test('YAML 词法高亮覆盖键名、流式映射、数字、布尔、锚点、注释与 URL', () => {
  const topLine = 'mixed-port: 7890 # 混合端口';
  assert.deepEqual(tokenValues(topLine, model.tokenizeYamlLine(topLine, false, false)), [
    { text: 'mixed-port', kind: 'sectionKey' },
    { text: ':', kind: 'punct' },
    { text: '7890', kind: 'number' },
    { text: '# 混合端口', kind: 'comment' }
  ]);

  const flowLine = '  - { name: "HK", port: 443, tls: true, alias: *node_a }';
  assert.deepEqual(tokenValues(flowLine, model.tokenizeYamlLine(flowLine, false, false)), [
    { text: '-', kind: 'punct' },
    { text: '{', kind: 'punct' },
    { text: 'name', kind: 'key' },
    { text: ':', kind: 'punct' },
    { text: '"HK"', kind: 'string' },
    { text: ',', kind: 'punct' },
    { text: 'port', kind: 'key' },
    { text: ':', kind: 'punct' },
    { text: '443', kind: 'number' },
    { text: ',', kind: 'punct' },
    { text: 'tls', kind: 'key' },
    { text: ':', kind: 'punct' },
    { text: 'true', kind: 'bool' },
    { text: ',', kind: 'punct' },
    { text: 'alias', kind: 'key' },
    { text: ':', kind: 'punct' },
    { text: '*node_a', kind: 'meta' },
    { text: '}', kind: 'punct' }
  ]);

  const urlLine = '  url: https://example.com:8443/sub?token=abc#frag';
  assert.deepEqual(tokenValues(urlLine, model.tokenizeYamlLine(urlLine, false, false)), [
    { text: 'url', kind: 'key' },
    { text: ':', kind: 'punct' },
    { text: 'https://example.com:8443/sub?token=abc#frag', kind: 'string' }
  ]);

  const longLine = `  cert: ${'A'.repeat(4000)}`;
  const longTokens = model.tokenizeYamlLine(longLine, false, false);
  assert.ok(longTokens.every((t) => t.start + t.length <= 2048));
});

test('mihomo rules 规则区高亮规则类型、策略与标志', () => {
  const ruleLine = '  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve # 内网直连';
  assert.deepEqual(tokenValues(ruleLine, model.tokenizeYamlLine(ruleLine, false, true)), [
    { text: '-', kind: 'punct' },
    { text: 'IP-CIDR', kind: 'ruleType' },
    { text: ',', kind: 'punct' },
    { text: '10.0.0.0/8', kind: 'string' },
    { text: ',', kind: 'punct' },
    { text: 'DIRECT', kind: 'ruleDirect' },
    { text: ',', kind: 'punct' },
    { text: 'no-resolve', kind: 'meta' },
    { text: '# 内网直连', kind: 'comment' }
  ]);

  const rejectLine = '  - DOMAIN-SUFFIX,ads.example,REJECT';
  assert.deepEqual(tokenValues(rejectLine, model.tokenizeYamlLine(rejectLine, false, true)), [
    { text: '-', kind: 'punct' },
    { text: 'DOMAIN-SUFFIX', kind: 'ruleType' },
    { text: ',', kind: 'punct' },
    { text: 'ads.example', kind: 'string' },
    { text: ',', kind: 'punct' },
    { text: 'REJECT', kind: 'ruleReject' }
  ]);
});

test('规则集纯文本模式与 YAML payload 分区高亮和大纲提取', () => {
  const plainRules = [
    '# 广告域名',
    'DOMAIN-SUFFIX,ads.example.com,REJECT',
    'IP-CIDR,192.168.0.0/16,DIRECT,no-resolve',
    '+.google.com'
  ].join('\n');
  const ruleDoc = model.parseYamlSourceDocument(plainRules, 'rules');
  assert.equal(ruleDoc.sections.length, 0);
  assert.deepEqual(tokenValues(ruleDoc.lines[0].text, model.tokenizeYamlLine(ruleDoc.lines[0].text, false, true, true)), [
    { text: '# 广告域名', kind: 'comment' }
  ]);
  assert.deepEqual(tokenValues(ruleDoc.lines[1].text, model.tokenizeYamlLine(ruleDoc.lines[1].text, false, true, true)), [
    { text: 'DOMAIN-SUFFIX', kind: 'ruleType' },
    { text: ',', kind: 'punct' },
    { text: 'ads.example.com', kind: 'string' },
    { text: ',', kind: 'punct' },
    { text: 'REJECT', kind: 'ruleReject' }
  ]);
  assert.deepEqual(tokenValues(ruleDoc.lines[3].text, model.tokenizeYamlLine(ruleDoc.lines[3].text, false, true, true)), [
    { text: '+.google.com', kind: 'string' }
  ]);

  const payloadYaml = 'payload:\n  - DOMAIN-SUFFIX,example.org,DIRECT\n';
  const payloadDoc = model.parseYamlSourceDocument(payloadYaml, 'yaml');
  assert.equal(payloadDoc.lines[1].inRulesSection, true);
  assert.deepEqual(model.extractYamlSections(payloadYaml), [{ key: 'payload', lineIndex: 0 }]);
});

test('源码检索支持大小写无关、同行多命中与上限截断', () => {
  const doc = model.parseYamlSourceDocument([
    'proxies:',
    '  - name: HK-HK-01',
    '  - name: JP-01',
    'rules:',
    '  - DOMAIN-SUFFIX,hk.example,DIRECT'
  ].join('\n'));

  const res = model.findYamlMatches(doc.lines, 'hk');
  assert.equal(res.truncated, false);
  assert.deepEqual(res.matches, [
    { lineIndex: 1, start: 10, length: 2 },
    { lineIndex: 1, start: 13, length: 2 },
    { lineIndex: 4, start: 18, length: 2 }
  ]);

  const bigLines = [];
  for (let i = 0; i < 6000; i++) {
    bigLines.push({ index: i, numberText: `${i + 1}`, text: '  - DOMAIN,a.com,DIRECT', inBlockScalar: false, inRulesSection: true });
  }
  const capped = model.findYamlMatches(bigLines, 'domain', 5000);
  assert.equal(capped.matches.length, 5000);
  assert.equal(capped.truncated, true);
});

test('20000 行大型配置解析、首屏高亮与全局检索性能基准', () => {
  const chunks = [
    'mixed-port: 7890',
    'mode: rule',
    'dns:',
    '  enable: true',
    '  nameserver:',
    '    - https://1.1.1.1/dns-query',
    'proxies:'
  ];
  for (let i = 0; i < 500; i++) {
    chunks.push(`  - { name: "Node-${i}", type: vless, server: s${i}.example.com, port: 443, tls: true, udp: true }`);
  }
  chunks.push('rules:');
  for (let i = 0; i < 19500; i++) {
    chunks.push(`  - DOMAIN-SUFFIX,service-${i}.example.com,DIRECT`);
  }
  chunks.push('  - MATCH,PROXY');
  const bigYaml = chunks.join('\n');

  const t0 = performance.now();
  const doc = model.parseYamlSourceDocument(bigYaml);
  const tParse = performance.now() - t0;

  const t1 = performance.now();
  for (let i = 0; i < 40; i++) {
    model.tokenizeYamlLine(doc.lines[i].text, doc.lines[i].inBlockScalar, doc.lines[i].inRulesSection);
  }
  const tFirstScreen = performance.now() - t1;

  const t2 = performance.now();
  const searchRes = model.findYamlMatches(doc.lines, 'service-19000');
  const tSearch = performance.now() - t2;

  assert.ok(doc.lines.length >= 20000);
  assert.equal(doc.sections.length, 5);
  assert.equal(searchRes.matches.length, 1);
  assert.ok(tParse < 500, `解析耗时过高: ${tParse.toFixed(2)}ms`);
  assert.ok(tFirstScreen < 50, `首屏高亮耗时过高: ${tFirstScreen.toFixed(2)}ms`);
  assert.ok(tSearch < 200, `全局检索耗时过高: ${tSearch.toFixed(2)}ms`);
  console.log(`基准(20000行 ${(doc.byteSize / 1024).toFixed(0)}KB): 解析=${tParse.toFixed(2)}ms 首屏40行高亮=${tFirstScreen.toFixed(2)}ms 全局检索=${tSearch.toFixed(2)}ms`);
});
