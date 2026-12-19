import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

const require = createRequire(import.meta.url);
const ts = require(process.env.ARKCLASH_TYPESCRIPT);
const ets = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../entry/src/main/ets');
const modules = new Map();
const bindings = new Map();
function load(name) {
  if (modules.has(name)) { return modules.get(name).exports; }
  const file = path.join(ets, name + '.ets');
  const record = { exports: {} };
  modules.set(name, record);
  const compiled = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }, fileName: file + '.ts'
  }).outputText;
  const scopedRequire = (dependency) => bindings.has(dependency) ? bindings.get(dependency) :
    load(path.normalize(path.join(path.dirname(name), dependency)));
  vm.runInThisContext(`(function(require,module,exports){${compiled}\n})`, { filename: file })(
    scopedRequire, record, record.exports);
  return record.exports;
}

const { crashBuild, systemEvidence, reportFromEvidence } = load('client/CrashReport');
const at = Date.parse('2026-12-10T08:04:21Z');
const build = { bundle_version: '0.7.3.1', cpu_abi: 'arm64-v8a', time: at };

test('Native reports keep crash-time beta and ABI, and exclude input from the stack and reason', () => {
  const evidence = systemEvidence(false, { ...build, crash_type: 'NativeCrash', pid: 17,
    exception: { signal: { signo: 11, code: 2, address: '0x12345678' }, message: 'https://sub.example/private',
      frames: [{ file: '/app/install/libclash.so', symbol: 'secret', pc: '012F0', buildId: '02468ACE13579BDF' },
        { file: '/data/a/secret-node.so', pc: 'ab' }, { file: '/app/libclash.so', pc: '0xnonhex' }] }
  }, 'vpn', 26, 'x86_64');
  const report = JSON.parse(JSON.stringify(reportFromEvidence(evidence, '3024b812-2b84-440b-ad9c-e25fdb45f64a')));
  assert.deepEqual(report, {
    schema_version: 1, event_id: '3024b812-2b84-440b-ad9c-e25fdb45f64a', occurred_at: '2026-12-10T08:04:21.000Z',
    kind: 'native_crash', source: 'hiappevent', process: 'vpn',
    build: { app_version: '0.7.3-beta.1', abi: 'arm64-v8a', os_api: 26 }, signal: { number: 11, code: 2 },
    frames: [{ type: 'native', module: 'libclash.so', relative_pc: '0x012f0', elf_build_id: '02468ace13579bdf' }]
  });
  assert.equal(crashBuild('https://sub.example/private', 'arm64-v8a', 26), undefined);
});

test('ArkTS and freeze reports whitelist application positions and distinguish repeated failures', () => {
  const params = { ...build, crash_type: 'JsError', uuid: '0123456789abcd', app_running_unique_id: '3',
    exception: { stack: 'Error from https://sub.example/private\n' +
      ' at fn (entry|src/main/ets/pages/Index.ets:32:4)\n' +
      ' at fn (/home/person/private.ets:24:5)\n' +
      ' at fn (entry|src/main/ets/../private.ets:32:4)\n' +
      ' at fn (entry|src/main/ets/192.0.2.1/private.ets:32:4)' } };
  const crash = systemEvidence(false, params, 'ui', 26, 'x86_64');
  assert.equal(crash.kind, 'arkts_crash');
  assert.deepEqual(crash.frames, [{ type: 'arkts', module: 'entry|src/main/ets/pages/Index.ets', line: 32, column: 4 }]);
  assert.notEqual(systemEvidence(false, { ...params, time: at + 1 }, 'ui', 26, 'x86_64').key, crash.key);
  assert.notEqual(systemEvidence(false, { ...params, app_running_unique_id: '4' }, 'ui', 26, 'x86_64').key, crash.key);
  const freeze = systemEvidence(true, { ...build, exception: { message: 'freeze' } }, 'ui', 26, 'arm64-v8a');
  assert.equal(freeze.kind, 'app_freeze');
  assert.deepEqual(freeze.frames, []);
});

const realFs = fs.promises;
const temporary = await realFs.mkdtemp('/tmp/arkclash-crash-outbox-');
const sdkFs = {
  access: async (file) => realFs.access(file).then(() => true, () => false),
  mkdir: (dir) => realFs.mkdir(dir, { recursive: true }), unlink: realFs.unlink,
  stat: async (file) => {
    const info = await realFs.stat(file);
    return { size: info.size, mtime: Math.floor(info.mtimeMs / 1000) };
  },
  readText: async (file, options) => (await realFs.readFile(file, 'utf8')).slice(0, options?.length)
};
bindings.set('@kit.CoreFileKit', { fileIo: sdkFs });
bindings.set('@kit.ArkTS', { util: { generateRandomUUID: () => globalThis.crypto.randomUUID() } });
const mockFiles = {
  listDir: (dir) => realFs.readdir(dir).catch(() => []),
  removeFile: (file) => realFs.rm(file, { force: true }),
  writeTextAsync: async (file, text) => {
    await realFs.writeFile(file + '.tmp', text);
    await realFs.rename(file + '.tmp', file);
  }
};
bindings.set('../shared/Files', mockFiles);
bindings.set('./Files', mockFiles);
const profile = { DEBUG: true };
bindings.set('BuildProfile', { default: profile });
bindings.set('@kit.BasicServicesKit', { deviceInfo: { abiList: 'arm64-v8a', sdkApiVersion: 26 } });
const requests = [];
let testRelay;
const contractURL = process.env.MUNIN_CONTRACT_URL;
bindings.set('@kit.NetworkKit', {
  connection: { createNetConnection: () => ({ on() {}, register(done) { done(); }, unregister() {} }) },
  http: {
    RequestMethod: { POST: 'POST' }, HttpDataType: { STRING: 'string' },
    createHttp() {
      return {
        async request(url, options) {
          requests.push({ url, options });
          if (testRelay !== undefined) { return testRelay(this, options); }
          if (contractURL === undefined) { throw new Error('offline'); }
          const response = await fetch(contractURL, { method: 'POST', headers: { 'Content-Type': 'application/json' },
            body: options.extraData, redirect: 'manual' });
          const relay = { status: response.status, body: await response.text(),
            retry_after: response.headers.get('Retry-After') };
          // 模拟服务已经提交、controller 回执在回程丢失。
          if (requests.length === 1) {
            assert.equal(relay.status, 201, relay.body);
            throw new Error('lost ack');
          }
          return { responseCode: 200, result: JSON.stringify(relay) };
        },
        destroy() { this.abort?.(); }
      };
    }
  }
});
bindings.set('../shared/Runtime', { CONTROLLER_ADDRESS: '127.0.0.1:1234', readRuntime: async () => ({ secret: 'local' }) });

const { CrashReportOutbox } = load('client/CrashReportOutbox');
const { CrashReporting, confirmsReport, crashRetryAt } = load('client/CrashReporting');
const { readCrashReportConsent } = load('shared/CrashReportAuthorization');

test('outbox atomically retains identity and retry across restart, then keeps a dedup receipt', async () => {
  const dir = path.join(temporary, 'outbox-case');
  const box = new CrashReportOutbox(dir);
  await box.open(at - 1, at);
  const evidence = systemEvidence(true, { ...build, exception: { message: 'private' } }, 'ui', 26, 'x86_64');
  await box.enqueue(evidence, at + 1, at);
  assert.equal(await box.next(at - 1, at), undefined);
  await Promise.all([box.enqueue(evidence, at - 1, at), box.enqueue(evidence, at - 1, at)]);
  const entry = await box.next(at - 1, at);
  assert.ok(entry.record.body);
  await box.finish(entry, at + 5000);
  const restored = new CrashReportOutbox(dir);
  await restored.open(at - 1, at);
  const pending = await restored.next(at - 1, at);
  assert.equal(pending.record.id, entry.record.id);
  assert.equal(pending.record.body, entry.record.body);
  assert.equal(pending.record.next, at + 5000);
  assert.equal(pending.record.attempts, 1);
  await restored.finish(pending, undefined);
  await restored.enqueue(evidence, at - 1, at);
  assert.equal(await restored.next(at - 1, at), undefined);
  await restored.next(at - 1, at + 8 * 86400000);
  assert.deepEqual(await realFs.readdir(path.join(dir, 'munin-outbox')), []);
});

test('only matching Munin acknowledgements clear a report, and Retry-After sets a lower bound', () => {
  const body = JSON.stringify({ schema_version: 1, event_id: 'id', status: 'duplicate' });
  assert.ok(confirmsReport({ status: 200, body }, 'id'));
  assert.ok(!confirmsReport({ status: 201, body }, 'id'));
  assert.ok(!confirmsReport({ status: 200, body }, 'other'));
  assert.ok(!confirmsReport({ status: 200, body: '{}' }, 'id'));
  assert.equal(crashRetryAt(0, '40', at), at + 40000);
});

test('release authorization ignores even a valid debug marker', async () => {
  const dir = path.join(temporary, 'release');
  await realFs.mkdir(dir);
  await realFs.writeFile(path.join(dir, 'munin-test-since'), String(Date.now() - 1000));
  profile.DEBUG = false;
  try {
    assert.equal(await readCrashReportConsent(dir), 0);
  } finally { profile.DEBUG = true; }
});

async function until(predicate) {
  const deadline = Date.now() + 12000;
  while (!await predicate()) {
    assert.ok(Date.now() < deadline, '等待报告状态超时');
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
}

test('disabled startup performs no request or queue creation', async () => {
  const dir = path.join(temporary, 'disabled');
  profile.DEBUG = true;
  const reporter = new CrashReporting(dir);
  reporter.foreground();
  await reporter.fault(true, { ...build, time: Date.now() }, 'ui');
  reporter.background();
  assert.equal(requests.length, 0);
  assert.ok(!await sdkFs.access(path.join(dir, 'munin-outbox')));
});

test('production consent starts with new faults and revocation cancels a request and purges its queue', async () => {
  profile.DEBUG = false;
  const dir = path.join(temporary, 'release-consent');
  await realFs.mkdir(dir);
  const reporter = new CrashReporting(dir);
  let aborted = false;
  testRelay = (request) => new Promise((_resolve, reject) => {
    request.abort = () => {
      aborted = true;
      reject(new Error('revoked'));
    };
  });
  reporter.foreground();
  try {
    assert.equal(await reporter.enabled(), false);
    const previous = Date.now() - 1000;
    await reporter.fault(true, { ...build, time: previous }, 'ui');
    assert.equal(requests.length, 0);
    await reporter.setEnabled(true);
    const since = await readCrashReportConsent(dir);
    assert.ok(since > previous);
    assert.equal(await reporter.enabled(), true);
    assert.equal(await readCrashReportConsent(dir), since);
    await reporter.fault(true, { ...build, time: previous }, 'ui');
    assert.equal(requests.length, 0);
    await reporter.fault(true, { ...build, time: since }, 'ui');
    await until(() => requests.length === 1);
    assert.equal(JSON.parse(requests[0].options.extraData).occurred_at, new Date(since).toISOString());
    await reporter.setEnabled(false);
    assert.ok(aborted);
    assert.equal(await reporter.enabled(), false);
    assert.equal(await new CrashReporting(dir).enabled(), false);
    assert.deepEqual(await realFs.readdir(path.join(dir, 'munin-production-outbox')), []);
    await reporter.fault(true, { ...build, time: Date.now() }, 'ui');
    assert.equal(requests.length, 1);
    await reporter.setEnabled(true);
    await reporter.fault(true, { ...build, time: previous }, 'ui');
    assert.equal(requests.length, 1);
    await reporter.setEnabled(false);
  } finally {
    reporter.background();
    testRelay = undefined;
    requests.length = 0;
    profile.DEBUG = true;
  }
});

test('real Munin accepts a report after opt-in and deduplicates a lost response across restart', {
  skip: contractURL === undefined
}, async () => {
  const dir = path.join(temporary, 'contract');
  await realFs.mkdir(dir);
  profile.DEBUG = false;
  const reporter = new CrashReporting(dir);
  const queue = path.join(dir, 'munin-production-outbox');
  try {
    reporter.foreground();
    await reporter.setEnabled(true);
    const since = await readCrashReportConsent(dir);
    await reporter.fault(false, { ...build, time: since, crash_type: 'NativeCrash',
      exception: { signal: { signo: 6, code: -6 }, frames: [{ file: 'libclash.so', pc: '0x1234' }] }
    }, 'vpn');
    await until(async () => {
      const name = (await realFs.readdir(queue)).find((item) => item.endsWith('.json'));
      return name !== undefined && JSON.parse(await realFs.readFile(path.join(queue, name), 'utf8')).attempts === 1;
    });
    reporter.background();

    const restored = new CrashReporting(dir);
    try {
      restored.foreground();
      await until(async () => {
        if (requests.length < 2) { return false; }
        const name = (await realFs.readdir(queue)).find((item) => item.endsWith('.json'));
        const record = JSON.parse(await realFs.readFile(path.join(queue, name), 'utf8'));
        return record.body === '';
      });
      assert.equal(requests.length, 2);
      assert.equal(requests[0].options.extraData, requests[1].options.extraData);
      assert.match(requests[0].url, /^http:\/\/127\.0\.0\.1:\d+\/arkclash\/diagnostics\/crash-report$/);
      assert.equal(requests[0].options.header.Authorization, 'Bearer local');
    } finally {
      restored.background();
    }
  } finally {
    reporter.background();
    profile.DEBUG = true;
  }
});

test.after(async () => { await realFs.rm(temporary, { recursive: true, force: true }); });

const { goCrashFrames, collectGoCrashes, associateNativeAbort } = load('client/GoCrashReports');
const goFixture =
  'panic: https://sub.example/private\n\ngoroutine 57 gp=0x5 m=3 [running]:\n' +
  'github.com/metacubex/mihomo/tunnel.(*Tunnel).start(0x1234, 0x4321)\n\t/home/person/private.go:12 +0x1\n' +
  'github.com/VOD-Studio/ArkClash/core/internal/diagnostics.crashForTest({0x1, 0x2})\n\t/home/person/private.go:14 +0x1\n\n' +
  'goroutine 23 [sleep]:\nother.secret(0x44)\n';

test('Go reports preserve only function names from the faulting goroutine', () => {
  assert.equal(goCrashFrames('panic: Rust thread native ThreadId(1) at src/host.rs:8:5\n   0: <unknown>'), undefined);
  assert.deepEqual(goCrashFrames(goFixture), [
    { type: 'go', function: 'github.com/metacubex/mihomo/tunnel.(*Tunnel).start' },
    { type: 'go', function: 'github.com/VOD-Studio/ArkClash/core/internal/diagnostics.crashForTest' }
  ]);
  assert.equal(goCrashFrames('ordinary output\n'), undefined);
});

test('Go source identity survives rotation and associates only a uniquely matching VPN abort', async () => {
  const dir = path.join(temporary, 'go');
  const logs = path.join(dir, 'logs');
  await realFs.mkdir(logs, { recursive: true });
  const current = path.join(logs, 'core-crash.txt');
  const incidentId = '01f5e55d-ee7f-4b22-bd13-d720588b03d6';
  const metadata = { pid: 17, incidentId, appVersion: '0.7.3.1', abi: 'arm64-v8a', osApi: 26, startedAt: at - 5000 };
  await realFs.writeFile(current, goFixture);
  await realFs.utimes(current, new Date(at), new Date(at));
  await realFs.writeFile(current + '.host.json', JSON.stringify(metadata));
  const [go] = await collectGoCrashes(dir, at - 10000, at);
  assert.equal(go.evidence.incidentId, incidentId);
  assert.equal(go.evidence.build.app_version, '0.7.3-beta.1');
  const params = { ...build, pid: 17, process_life_time: 6, crash_type: 'NativeCrash',
    exception: { signal: { signo: 6 } } };
  const native = systemEvidence(false, params, 'vpn', 26, 'arm64-v8a');
  associateNativeAbort(native, params, [go, { ...go, evidence: { ...go.evidence, incidentId: 'unrelated' } }]);
  assert.equal(native.incidentId, undefined);
  associateNativeAbort(native, { ...params, pid: 18 }, [go]);
  assert.equal(native.incidentId, undefined);
  associateNativeAbort(native, params, [go]);
  assert.equal(native.incidentId, incidentId);

  const outbox = new CrashReportOutbox(dir);
  await outbox.open(at - 10000, at);
  await outbox.enqueue(go.evidence, at - 10000, at);
  const active = await outbox.next(at - 10000, at);
  await outbox.finish(active, undefined);
  const archive = path.join(logs, `core-crash-${at + 230}.txt`);
  await realFs.rename(current, archive);
  await realFs.rename(current + '.host.json', archive + '.host.json');
  const [rotated] = await collectGoCrashes(dir, at - 10000, at + 1000);
  assert.notEqual(rotated.evidence.at, go.evidence.at);
  await outbox.enqueue(rotated.evidence, at - 10000, at + 1000);
  assert.equal(await outbox.next(at - 10000, at + 1000), undefined);
});

test('Munin stores Go panic and matched system abort as one incident', { skip: contractURL === undefined }, async () => {
  const time = Date.now();
  const id = globalThis.crypto.randomUUID();
  const params = { ...build, time, crash_type: 'NativeCrash', pid: 17, exception: { signal: { signo: 6, code: -6 } } };
  const native = systemEvidence(false, params, 'vpn', 26, 'arm64-v8a');
  const go = { key: 'synthetic', at: time - 100, kind: 'go_panic', source: 'go_runtime', process: 'vpn',
    build: native.build, incidentId: id, frames: goCrashFrames(goFixture) };
  associateNativeAbort(native, params, [{ pid: 17, startedAt: time - 2000, evidence: go }]);
  assert.equal(native.incidentId, id);
  for (const item of [native, go]) {
    const body = JSON.stringify(reportFromEvidence(item, globalThis.crypto.randomUUID()));
    const reply = await fetch(contractURL, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body });
    assert.equal(reply.status, 201, await reply.text());
  }
});
