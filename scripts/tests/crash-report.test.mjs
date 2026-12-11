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
