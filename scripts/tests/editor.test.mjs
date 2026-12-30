import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import vm from 'node:vm';

// 仅导入纯函数部分校验上下文补全逻辑，不依赖外部 DOM。
const root = fileURLToPath(new URL('../../', import.meta.url));
const require = createRequire(import.meta.url);
const ts = require(process.env.ARKCLASH_TYPESCRIPT);
const yamlSource = await readFile(join(root, 'scripts/script-editor/yaml.mjs'), 'utf8');
const stripped = yamlSource
  .replace(/^import\s+\{[^}]+\}\s+from\s+'@codemirror\/language';\s*/m, '')
  .replace(/export const yamlLanguage = StreamLanguage\.define\(\{[\s\S]*?\n\}\);\n/m, '');
const mod = await import(`data:text/javascript;base64,${Buffer.from(stripped, 'utf8').toString('base64')}`);

test('YAML 上下文补全覆盖顶层、DNS、代理、代理组与规则', () => {
  const sample = [
    '# 用户注释必须保留',
    'custom-unknown-field: keep-me',
    'mo',
    'mode: r',
    'dns:',
    '  enh',
    '  enhanced-mode: f',
    '  fallback-filter:',
    '    geo',
    'proxies:',
    '  - name: 香港-01',
    '    type: vl',
    '    real',
    'proxy-groups:',
    '  - name: 代理',
    '    type: url',
    '    proxies:',
    '      - 香',
    'rules:',
    '  - DOMAIN-S',
    '  - DOMAIN-SUFFIX,example.com,代',
    '  - IP-CIDR,1.1.1.1/32,DIRECT,no-',
    '  - MATCH,D',
  ];

  // 顶层键
  const topKey = mod.computeYamlCompletion(sample, 2, 2, false);
  assert.ok(topKey?.options.some(o => o.label === 'mode' && o.apply === 'mode: '));

  // 顶层枚举值
  const topVal = mod.computeYamlCompletion(sample, 3, sample[3].length, false);
  assert.deepEqual(topVal?.options.map(o => o.label), ['rule', 'global', 'direct']);

  // dns 下键与枚举值
  const dnsKey = mod.computeYamlCompletion(sample, 5, sample[5].length, false);
  assert.ok(dnsKey?.options.some(o => o.label === 'enhanced-mode'));
  const dnsVal = mod.computeYamlCompletion(sample, 6, sample[6].length, false);
  assert.deepEqual(dnsVal?.options.map(o => o.label), ['fake-ip', 'redir-host']);

  // dns.fallback-filter 嵌套键
  const ffKey = mod.computeYamlCompletion(sample, 8, sample[8].length, false);
  assert.ok(ffKey?.options.some(o => o.label === 'geoip'));
  assert.ok(ffKey?.options.some(o => o.label === 'geosite'));

  // proxies 列表项键与 type 枚举
  const proxyType = mod.computeYamlCompletion(sample, 11, sample[11].length, false);
  assert.ok(proxyType?.options.some(o => o.label === 'vless'));
  const proxyKey = mod.computeYamlCompletion(sample, 12, sample[12].length, false);
  assert.ok(proxyKey?.options.some(o => o.label === 'reality-opts'));

  // proxy-groups type 枚举与成员动态补全
  const groupType = mod.computeYamlCompletion(sample, 15, sample[15].length, false);
  assert.ok(groupType?.options.some(o => o.label === 'url-test'));
  const groupMember = mod.computeYamlCompletion(sample, 17, sample[17].length, false);
  assert.ok(groupMember?.options.some(o => o.label === '香港-01'));
  assert.ok(groupMember?.options.some(o => o.label === 'DIRECT'));

  // rules 规则类型、动态出口目标、no-resolve 与 MATCH 目标
  const ruleKind = mod.computeYamlCompletion(sample, 19, sample[19].length, false);
  assert.ok(ruleKind?.options.some(o => o.label === 'DOMAIN-SUFFIX' && o.apply === 'DOMAIN-SUFFIX,'));
  const ruleTarget = mod.computeYamlCompletion(sample, 20, sample[20].length, false);
  assert.ok(ruleTarget?.options.some(o => o.label === '代理'));
  assert.ok(ruleTarget?.options.some(o => o.label === '香港-01'));
  assert.ok(ruleTarget?.options.some(o => o.label === 'DIRECT'));
  const ruleFlag = mod.computeYamlCompletion(sample, 21, sample[21].length, false);
  assert.ok(ruleFlag?.options.some(o => o.label === 'no-resolve'));
  const matchTarget = mod.computeYamlCompletion(sample, 22, sample[22].length, false);
  assert.ok(matchTarget?.options.some(o => o.label === 'DIRECT'));
  assert.ok(matchTarget?.options.some(o => o.label === '代理'));
});

test('Tailscale 类型、字段和布尔值按当前代理补全', () => {
  for (const indent of ['', '  ']) {
    const sample = [
      'proxies:',
      indent + '- type: ss',
      indent + '  na',
      indent + '- name: mesh',
      indent + '  aut',
      indent + '  type: "tailscale" # 当前节点',
      indent + '  ephemeral: f',
      indent + '  accept-routes: t',
      indent + '  exit-node-allow-lan-access: f',
      indent + '  auth-key: ',
      indent + '- name: next',
      indent + '  type: ta',
      indent + '  ex',
    ];
    const labels = i => mod.computeYamlCompletion(sample, i, sample[i].length, true)?.options.map(o => o.label);
    const fields = labels(4);
    for (const field of ['name', 'type', 'udp', 'ip-version', 'interface-name', 'routing-mark', 'dialer-proxy',
      'hostname', 'auth-key', 'control-url', 'state-dir', 'ephemeral', 'accept-routes', 'exit-node',
      'exit-node-allow-lan-access']) {
      assert.ok(fields.includes(field), field);
    }
    assert.ok(!fields.includes('server'));
    assert.ok(!labels(2).includes('auth-key'));
    assert.ok(!labels(12).includes('exit-node'));
    assert.ok(labels(11).includes('tailscale'));
    for (const i of [6, 7, 8]) assert.deepEqual(labels(i), ['true', 'false']);
    assert.equal(labels(9), undefined);
  }
});

function loadEditorBridge(overrides = {}) {
  const files = new Map();
  const dirs = new Set();
  const sockets = new Map();
  const state = {
    pid: overrides.pid ?? 200,
    embeddedSupported: overrides.embeddedSupported ?? true,
    processes: overrides.processes ?? [{ pid: 200, processName: 'app.bundle:embeddedUI' }]
  };
  const makeEmitter = () => {
    const map = new Map();
    return {
      on(type, cb) { map.set(type, cb); },
      off(type) { map.delete(type); },
      emit(type, payload) { map.get(type)?.(payload); }
    };
  };
  const bridgeSrc = readFileSync(join(root, 'entry/src/main/ets/shared/SourceEditorBridge.ets'), 'utf8');
  const compiled = ts.transpileModule(bridgeSrc, {
    fileName: 'SourceEditorBridge.ts',
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 }
  }).outputText;
  const modRecord = { exports: {} };
  const fakeSocket = {
    constructLocalSocketServerInstance() {
      const ev = makeEmitter();
      let bound = '';
      return {
        async listen(addr) {
          bound = addr.address;
          sockets.set(bound, { server: this, ev });
        },
        async close() { sockets.delete(bound); },
        on: (type, cb) => ev.on(type, cb),
        off: (type) => ev.off(type)
      };
    },
    constructLocalSocketInstance() {
      const clientEv = makeEmitter();
      let serverConnEv = null;
      return {
        async connect(opts) {
          const entry = sockets.get(opts.address.address);
          if (!entry) throw new Error('ENOENT');
          serverConnEv = makeEmitter();
          const serverConn = {
            async send(sendOpts) {
              const buf = Buffer.from(sendOpts.data, 'utf8');
              clientEv.emit('message', {
                message: buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength),
                size: buf.byteLength, address: opts.address.address
              });
            },
            async close() { clientEv.emit('close'); },
            on: (type, cb) => serverConnEv.on(type, cb),
            off: (type) => serverConnEv.off(type)
          };
          entry.ev.emit('connect', serverConn);
        },
        async send(sendOpts) {
          const buf = Buffer.from(sendOpts.data, 'utf8');
          serverConnEv?.emit('message', {
            message: buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength),
            size: buf.byteLength, address: ''
          });
        },
        async close() { serverConnEv?.emit('close'); },
        on: (type, cb) => clientEv.on(type, cb),
        off: (type) => clientEv.off(type)
      };
    }
  };
  const customRequire = (id) => {
    if (id === '@kit.AbilityKit') {
      return {
        abilityManager: {
          isEmbeddedUIExtensionSupported: () => {
            if (state.embeddedSupported instanceof Error) throw state.embeddedSupported;
            return state.embeddedSupported;
          }
        },
        appManager: { getRunningProcessInformation: async () => state.processes }
      };
    }
    if (id === '@kit.ArkTS') {
      return {
        process: { get pid() { return state.pid; } },
        util: {
          TextDecoder: {
            create() {
              const dec = new TextDecoder('utf-8', { ignoreBOM: true });
              return { decodeToString: (bytes, opts) => dec.decode(bytes, opts) };
            }
          }
        }
      };
    }
    if (id === '@kit.BasicServicesKit') return {};
    if (id === '@kit.CoreFileKit') {
      return {
        fileIo: {
          async mkdir(p) { dirs.add(p); },
          async unlink(p) { files.delete(p); },
          async listFile(p) {
            const prefix = `${p}/`;
            const out = new Set();
            for (const key of files.keys()) {
              if (key.startsWith(prefix)) out.add(key.slice(prefix.length).split('/')[0]);
            }
            for (const dir of dirs) {
              if (dir.startsWith(prefix)) out.add(dir.slice(prefix.length).split('/')[0]);
            }
            return [...out];
          },
          async rmdir(p) { dirs.delete(p); },
          async stat() { return { mtime: Math.floor(Date.now() / 1000) }; }
        }
      };
    }
    if (id === '@kit.NetworkKit') return { socket: fakeSocket };
    if (id === './Files') {
      return {
        readText: async (p) => files.get(p),
        writeTextAsync: async (p, text) => { files.set(p, text); }
      };
    }
    if (id === './Runtime') return { SOURCE_EDITOR_PROCESS_FILE: 'source-editor-process.json' };
    throw new Error(`unexpected module ${id}`);
  };
  vm.runInNewContext(`(function(require, module, exports){${compiled}\n})`, {
    console, setTimeout, clearTimeout, Uint8Array, ArrayBuffer, Map, Set, Promise, JSON, Math, Date, Number, Error
  })(customRequire, modRecord, modRecord.exports);
  return { bridge: modRecord.exports, files, dirs, state };
}

test('编辑器分片在每个 UTF-8 字节边界都只交付完整消息，忽略缓冲尾部', () => {
  const { bridge } = loadEditorBridge();
  const lines = ['{"kind":"meta","text":"𠮷组\\n第二行"}', '{"kind":"painted"}'];
  const payload = new TextEncoder().encode(`${lines[0]}\r\n\n${lines[1]}\n`);
  for (let cut = 0; cut <= payload.length; cut++) {
    const decoder = new bridge.JsonLineDecoder();
    const first = decoder.push(payload.buffer, cut);
    const rest = payload.slice(cut);
    const second = decoder.push(rest.buffer, rest.length);
    assert.deepEqual([...first, ...second], lines, `分片位置 ${cut}`);
  }
});

test('编辑器并发检索按请求配对乱序回执，不重放旧结果，关闭结清待处理请求', async () => {
  const { bridge } = loadEditorBridge();
  const received = [];
  const events = [];
  const socket = '/cache/editor.sock';
  const server = new bridge.SourceEditorIpcServer(socket, 'fixture', message => events.push(message), () => {});
  const client = new bridge.SourceEditorIpcClient(socket, 'fixture', message => received.push(message), () => {});
  await server.start();
  try {
    const first = server.request({ kind: 'find', query: 'old' });
    await client.connect();
    const second = server.request({ kind: 'find', query: 'new' });
    assert.deepEqual(received.map(message => message.query), ['old', 'new']);
    const reply = (index, total) => client.send({ kind: 'reply', id: received[index].id, ok: true,
      summary: { total, current: 0, truncated: false } });
    reply(1, 3);
    reply(1, 99);
    reply(0, 1);
    assert.deepEqual((await Promise.all([first, second])).map(message => message.summary.total), [1, 3]);
    assert.deepEqual(events, []);
    const reading = server.request({ kind: 'read' });
    client.close();
    await assert.rejects(reading, /editor_ipc_disconnected/);
    const waiting = server.request({ kind: 'find', query: 'next' });
    server.close();
    await assert.rejects(waiting, /editor_ipc_closed/);
  } finally {
    client.close();
    server.close();
  }
});

test('SourceEditorBridge 分片 UTF-8 解码、路径守卫、令牌鉴权与进程身份清理', async () => {
  const { bridge, files, state } = loadEditorBridge();

  // 1. 多字节中文跨 chunk 切分不乱码
  const decoder = new bridge.JsonLineDecoder();
  const payload = Buffer.from(`${JSON.stringify({ kind: 'meta', text: '中文配置' })}\n{"kind":"painted"}\n`, 'utf8');
  const cut = 28; // 恰好落在中文 UTF-8 多字节中间
  const part1 = payload.subarray(0, cut);
  const part2 = payload.subarray(cut);
  const lines1 = decoder.push(part1.buffer.slice(part1.byteOffset, part1.byteOffset + part1.byteLength), part1.byteLength);
  const lines2 = decoder.push(part2.buffer.slice(part2.byteOffset, part2.byteOffset + part2.byteLength), part2.byteLength);
  assert.deepEqual([...lines1, ...lines2], [
    JSON.stringify({ kind: 'meta', text: '中文配置' }),
    '{"kind":"painted"}'
  ]);

  // 2. 会话文件路径守卫拒绝越界和目录穿越
  assert.equal(bridge.isSafeSessionFile('/cache/se/s1', '/cache/se/s1/read_1.txt'), true);
  assert.equal(bridge.isSafeSessionFile('/cache/se/s1', '/cache/se/s1/../other.txt'), false);
  assert.equal(bridge.isSafeSessionFile('/cache/se/s1', '/cache/se/s2/read_1.txt'), false);

  // 3. 能力探测异常时安全回退为 false
  assert.equal(bridge.isEmbeddedSourceEditorSupported(), true);
  state.embeddedSupported = new Error('unsupported');
  assert.equal(bridge.isEmbeddedSourceEditorSupported(), false);

  // 4. 独立子进程身份登记与按 PID 精确清理
  const ctx = { filesDir: '/files', applicationInfo: { name: 'app.bundle' } };
  await bridge.rememberSourceEditorProcess(ctx);
  assert.equal(files.get('/files/source-editor-process.json'), JSON.stringify({ pid: 200, name: 'app.bundle:embeddedUI' }));
  state.pid = 999;
  await bridge.clearSourceEditorProcess('/files');
  assert.ok(files.has('/files/source-editor-process.json'), '非本进程不得删掉其它编辑器进程的标记');
  state.pid = 200;
  await bridge.clearSourceEditorProcess('/files');
  assert.equal(files.has('/files/source-editor-process.json'), false);

  // 5. LocalSocket IPC 校验令牌并完成请求/应答与会话文件清理
  const session = await bridge.createSourceEditorSession('/cache', 'mode: rule\n', {
    appearance: {
      dark: true, surface: '#111111', accent: '#0A59F7', divider: 'rgba(0,0,0,0.1)',
      selectionTonal: 'rgba(0,0,0,0.1)', font: 13.5, lineHeight: 21, wrap: true, lineNumbers: true,
      chinese: true, language: 'yaml', readOnly: false
    },
    enabled: true
  });
  const receivedEvents = [];
  const server = new bridge.SourceEditorIpcServer(session.socketPath, session.token,
    (msg) => receivedEvents.push(msg), () => {});
  await server.start();

  // 错误令牌客户端连接会被服务端直接关闭且无法投递事件
  const badClient = new bridge.SourceEditorIpcClient(session.socketPath, 'wrong-token', () => {}, () => {});
  await badClient.connect();
  badClient.send({ kind: 'painted' });
  assert.equal(receivedEvents.length, 0);

  // 正确令牌客户端完成双向事件和请求/应答
  const client = new bridge.SourceEditorIpcClient(session.socketPath, session.token, (msg) => {
    if (msg.kind === 'find' && msg.id !== undefined) {
      client.send({ kind: 'reply', id: msg.id, ok: true, summary: { total: 3, current: 0, truncated: false } });
    }
  }, () => {});
  await client.connect();
  client.send({ kind: 'painted' });
  assert.deepEqual(receivedEvents, [{ kind: 'painted' }]);
  const reply = await server.request({ kind: 'find', query: 'rule' });
  assert.deepEqual(reply.summary, { total: 3, current: 0, truncated: false });

  client.close();
  server.close();
  await bridge.cleanupSourceEditorSession(session);
  assert.equal(files.has(session.initialFile), false);
  assert.equal(files.has(session.initFile), false);
});
