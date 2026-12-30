import assert from 'node:assert/strict';
import { chmod, copyFile, mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync, spawnSync } from 'node:child_process';
import test from 'node:test';

const envScript = fileURLToPath(new URL('../env.sh', import.meta.url));

async function fixture(t) {
  const home = await mkdtemp(join(tmpdir(), 'arkclash-env-'));
  t.after(() => rm(home, { recursive: true, force: true }));
  const env = { ...process.env, HOME: home, OSTYPE: 'linux-gnu' };
  for (const name of ['HARMONYOS_TOOLS_HOME', 'DEVECO_HOME', 'DEVECO_CLI_CLT_PATH', 'DEVECO_SDK_HOME', 'OHOS_SDK']) {
    delete env[name];
  }
  return { home, env };
}

async function install(root, studio = false) {
  const tools = studio ? join(root, 'tools') : root;
  await mkdir(join(tools, 'bin'), { recursive: true });
  const nodeBin = join(tools, studio ? 'node/bin' : 'tool/node/bin');
  await mkdir(nodeBin, { recursive: true });
  await symlink(process.execPath, join(nodeBin, 'node'));
  for (const tool of ['ohpm', 'hvigorw']) {
    const path = join(tools, studio ? `${tool === 'hvigorw' ? 'hvigor' : tool}/bin` : 'bin', tool);
    await mkdir(join(path, '..'), { recursive: true });
    await writeFile(path, '#!/usr/bin/env node\nprocess.exit(process.env.DEVECO_SDK_HOME === process.env.EXPECTED_SDK && process.env.OHOS_SDK === process.env.EXPECTED_OHOS ? 0 : 37);\n');
    await chmod(path, 0o755);
  }
  return root;
}

function run(env, expectedRoot) {
  return spawnSync('bash', ['-c', 'set -euo pipefail; source "$1"; "$OHPM"; "$HVIGORW"', 'env-test', envScript], {
    env: {
      ...env,
      EXPECTED_SDK: env.DEVECO_SDK_HOME ?? join(expectedRoot, 'sdk'),
      EXPECTED_OHOS: env.OHOS_SDK ?? join(env.DEVECO_SDK_HOME ?? join(expectedRoot, 'sdk'), 'default/openharmony')
    }, encoding: 'utf8', timeout: 10000
  });
}

test('Linux 无工具路径变量时可执行本机 CLT 的包管理和构建命令', async t => {
  const { home, env } = await fixture(t);
  const root = await install(join(home, '.local/opt/harmonyos-clt-26.0.0.865/command-line-tools'));
  const result = run(env, root);
  assert.equal(result.status, 0, `${result.error ?? ''}\n${result.stderr}`);
});

test('显式 CLT 路径优先于 Studio 和自动发现', async t => {
  const { home, env } = await fixture(t);
  await install(join(home, '.local/opt/harmonyos-clt-26.0.0.865/command-line-tools'));
  const root = await install(join(home, 'custom tools'));
  const result = run({ ...env, HARMONYOS_TOOLS_HOME: root, DEVECO_HOME: join(home, 'unused') }, root);
  assert.equal(result.status, 0, `${result.error ?? ''}\n${result.stderr}`);
});

test('显式 Studio 路径优先于 CLI 的 CLT 路径', async t => {
  const { home, env } = await fixture(t);
  const root = await install(join(home, 'DevEco Studio'), true);
  const result = run({ ...env, DEVECO_HOME: root, DEVECO_CLI_CLT_PATH: join(home, 'unused') }, root);
  assert.equal(result.status, 0, `${result.error ?? ''}\n${result.stderr}`);
});

test('复用 DevEco CLI 的 CLT 路径并保留 SDK 覆盖', async t => {
  const { home, env } = await fixture(t);
  const root = await install(join(home, 'CLI tools'));
  const sdk = join(home, 'custom sdk');
  const result = run({ ...env, DEVECO_CLI_CLT_PATH: root, DEVECO_SDK_HOME: sdk, OHOS_SDK: join(home, 'custom ndk') }, root);
  assert.equal(result.status, 0, `${result.error ?? ''}\n${result.stderr}`);
});

test('多个本机 CLT 安装时要求显式选择而不是悄悄换 SDK', async t => {
  const { home, env } = await fixture(t);
  for (const version of ['26.0.0.865', '27.0.0.100']) {
    await install(join(home, `.local/opt/harmonyos-clt-${version}/command-line-tools`));
  }
  const result = run(env, home);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /HARMONYOS_TOOLS_HOME/);
});

const root = fileURLToPath(new URL('../../', import.meta.url));
const require = createRequire(import.meta.url);

test('构建版本从旧编号到 beta 逐次递增，同版本正式包能覆盖所有 beta', async () => {
  const ts = require(process.env.ARKCLASH_TYPESCRIPT);
  const filename = join(root, 'hvigorfile.ts');
  const compiled = ts.transpileModule(await readFile(filename, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS }
  });
  const evaluate = new Function('exports', 'require', '__filename', 'process', compiled.outputText);
  const build = version => {
    let result;
    const app = {
      getAppJsonOpt: () => ({ app: { versionName: '0.7.2' } }),
      setAppJsonOpt: manifest => { result = manifest.app; },
    };
    const plugins = {
      '@ohos/hvigor': { getNode: () => ({ afterNodeEvaluate: callback => callback({ getContext: () => app }) }) },
      '@ohos/hvigor-ohos-plugin': { OhosPluginId: { OHOS_APP_PLUGIN: 'app' } },
    };
    evaluate({}, name => plugins[name], filename, { env: { ARKCLASH_RELEASE_VERSION: version } });
    return result;
  };
  assert.deepEqual(build(), { versionName: '0.7.2', versionCode: 7002 });
  let previous = 7002;
  for (const base of ['0.7.3', '0.7.4', '0.7.999', '0.8.0', '0.99.999', '1.0.0']) {
    for (let i = 1; i <= 99; i++) {
      const version = i === 99 ? base : `${base}-beta.${i}`;
      const manifest = build(version);
      assert.equal(manifest.versionName, i === 99 ? base : `${base}.${i}`);
      assert.ok(manifest.versionCode > previous, `覆盖升级 ${version}：${previous} → ${manifest.versionCode}`);
      previous = manifest.versionCode;
    }
  }
  assert.equal(build('0.7.3').versionCode, 700399);
  for (const version of ['0.7.2-beta.1', '0.7.3-beta.0', '0.7.3-beta.99', '0.7.3-beta.01', '0.7.1000', '0.100.0']) {
    assert.throws(() => build(version), /版本/, version);
  }
});

test('发版参数校验区分未公开草稿、已撤回 tag、正式补传和分支演练', async t => {
  const { home } = await fixture(t);
  const yaml = require(join(root, 'entry/oh_modules/yaml/dist/index.js'));
  const { jobs } = yaml.parse(await readFile(join(root, '.github/workflows/release.yml'), 'utf8'));
  const prepare = jobs['release-please'].steps.find(step => step.env?.DEFAULT_BRANCH).run;
  const params = jobs.check.steps.find(step => step.id === 'params').run;
  // 读取权限看不见草稿；撤回后也只能查到原 tag。只提供本地 GitHub API 应答。
  await writeFile(join(home, 'gh'), `#!/bin/sh
case "$*" in
  *contents/.release-please-manifest.json*) echo '{".":"0.7.4"}' ;;
  *git/ref/tags/v0.7.4) test "$TAG_EXISTS" = yes ;;
  *) exit 1 ;;
esac
`, { mode: 0o755 });
  const check = async (script, env) => {
    const output = join(home, 'outputs');
    await writeFile(output, '');
    const result = spawnSync('bash', ['-eo', 'pipefail', '-c', script], {
      cwd: home, encoding: 'utf8',
      env: {
        PATH: `${home}:${process.env.PATH}`, HOME: home, GITHUB_OUTPUT: output, REPO: 'example/project',
        DEFAULT_BRANCH: 'main', GITHUB_REF: 'refs/heads/main', REF_NAME: 'main', TARGET_VERSION: '0.7.5',
        ACTION: 'publish', TAG: 'v0.7.4', REF: 'refs/heads/main', TAG_EXISTS: 'yes', ...env
      }
    });
    return [result.status, (await readFile(output, 'utf8')).trim()];
  };
  assert.deepEqual(await check(prepare, {}), [0, '']);
  assert.deepEqual(await check(prepare, { TAG_EXISTS: 'no' }), [1, '']);
  assert.deepEqual(await check(prepare, { TARGET_VERSION: '0.7.4' }), [1, '']);
  assert.deepEqual(await check(params, {}), [1, '']);
  assert.deepEqual(await check(params, { REF: 'refs/tags/v0.7.4' }), [0, '']);
  assert.deepEqual(await check(params, { TAG_EXISTS: 'no' }), [0, '']);
  assert.deepEqual(await check(params, { TAG_EXISTS: 'no', TAG: 'v0.7.3' }), [1, '']);
  assert.deepEqual(await check(params, { TAG_EXISTS: 'no', REF: 'refs/heads/dev' }), [1, '']);
  const candidate = { REF: 'refs/heads/candidate', ACTION: 'dry-run' };
  for (const version of ['0.7.5', '0.7.5-beta.1', '0.7.5-beta.98']) {
    assert.deepEqual(await check(params, { ...candidate, TAG: `v${version}` }), [0, `build_version=${version}`]);
  }
  const beta = { ...candidate, TAG: 'v0.7.5-beta.1', ACTION: 'prerelease' };
  assert.deepEqual(await check(params, beta), [0, 'build_version=0.7.5-beta.1\nprevious_tag=v0.7.4']);
  for (const TAG of ['v0.7.4-beta.1', 'v0.7.5-beta.99', 'v0.7.5']) {
    assert.equal((await check(params, { ...beta, TAG }))[0], 1);
  }
});

async function copyScripts(home, files) {
  for (const file of files) {
    await mkdir(join(home, file, '..'), { recursive: true });
    await copyFile(join(root, file), join(home, file));
  }
}

test('宿主测试在干净 CLT 发现编译器并先安装依赖，未知套件不触发安装', async t => {
  const { home } = await fixture(t);
  await copyScripts(home, ['scripts/test.sh', 'scripts/env.sh']);
  const tools = await install(join(home, 'test tools'));
  const lib = join(tools, 'hvigor/hvigor-ohos-plugin/node_modules/typescript/lib');
  await mkdir(lib, { recursive: true });
  await symlink(process.env.ARKCLASH_TYPESCRIPT, join(lib, 'typescript.js'));
  await writeFile(join(tools, 'bin/ohpm'), `#!/bin/sh
test "$*" = "install --all" || exit 31
mkdir -p oh_modules
echo 'export const value: number = 7;' > oh_modules/input.ts
`);
  await mkdir(join(home, 'scripts/tests'));
  await writeFile(join(home, 'scripts/tests/consumer.test.mjs'), `
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
const ts = createRequire(import.meta.url)(process.env.ARKCLASH_TYPESCRIPT);
const code = ts.transpileModule(readFileSync('oh_modules/input.ts', 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS }
}).outputText;
const result = {};
new Function('exports', code)(result);
if (result.value !== 7) throw Error('编译结果不符');
`);
  const options = {
    cwd: home, encoding: 'utf8', env: { PATH: process.env.PATH, HOME: home, HARMONYOS_TOOLS_HOME: tools },
  };
  const suite = name => spawnSync('bash', ['scripts/test.sh', name], options);
  assert.equal(suite('retired').status, 2);
  assert.ok(!(await readdir(home)).includes('oh_modules'));
  const result = suite('consumer');
  assert.equal(result.status, 0, result.stderr + result.stdout);

  // 只复用真实套件名；轻量消费者验证发版任务选出的集合能由宿主入口执行，不递归运行整个套件。
  const yaml = require(join(root, 'entry/oh_modules/yaml/dist/index.js'));
  const action = yaml.parse(await readFile(join(root, '.github/actions/build-hap/action.yml'), 'utf8'));
  const contract = action.runs.steps.find(step => step.if === "inputs.run-tests != 'true'");
  await copyScripts(home, ['Makefile']);
  for (const name of await readdir(join(root, 'scripts/tests'))) {
    if (name.endsWith('.test.mjs')) await copyFile(join(home, 'scripts/tests/consumer.test.mjs'), join(home, 'scripts/tests', name));
  }
  const release = spawnSync('bash', ['-ec', contract.run], {
    ...options, env: { ...options.env, ...contract.env }
  });
  assert.equal(release.status, 0, release.stdout + release.stderr);
});

test('Windows 本地回归不能把路径转换失败误报成 Hvigor 成功', async t => {
  const { home } = await fixture(t);
  await copyScripts(home, ['scripts/test.sh', 'scripts/env.sh']);
  const tools = await install(join(home, 'tools'));
  await writeFile(join(tools, 'bin/ohpm.bat'), '');
  await writeFile(join(home, 'uname'), '#!/bin/sh\necho MINGW64_NT\n', { mode: 0o755 });
  await writeFile(join(home, 'cmd.exe'), '#!/bin/sh\ntest -n "$3"\n', { mode: 0o755 });
  await writeFile(join(home, 'cygpath'), `#!/bin/sh
case "$2" in
  */hvigorw.bat) echo C:/hvigorw.bat; exit "$CONVERSION" ;;
  *) echo C:/ohpm.bat ;;
esac
`, { mode: 0o755 });
  await mkdir(join(home, 'scripts/tests'));
  await writeFile(join(home, 'scripts/tests/run-local.mjs'), `
import { writeFileSync } from 'node:fs';
writeFileSync('runner', process.env.HVIGORW);
`);
  const run = status => spawnSync('bash', ['scripts/test.sh', 'local'], {
    cwd: home, encoding: 'utf8', env: {
      PATH: `${home}:${process.env.PATH}`, HOME: home, HARMONYOS_TOOLS_HOME: tools, CONVERSION: status,
    },
  });
  assert.equal(run('37').status, 37);
  assert.ok(!(await readdir(home)).includes('runner'));
  assert.equal(run('0').status, 0);
  assert.equal(await readFile(join(home, 'runner'), 'utf8'), 'C:/hvigorw.bat');
});

// 用 NDK 生成无系统依赖的微型 ELF；不执行产物，也不接触工程签名或设备。
async function nativeFixture(t, abi) {
  const { home } = await fixture(t);
  const llvm = join(process.env.OHOS_SDK, 'native/llvm/bin');
  const sdk = join(home, 'sdk');
  const libs = join(home, 'entry/libs', abi);
  await mkdir(libs, { recursive: true });
  await mkdir(join(sdk, 'native/llvm'), { recursive: true });
  await symlink(llvm, join(sdk, 'native/llvm/bin'));
  const env = { HOME: home, PATH: process.env.PATH, ABI: abi, OHOS_SDK: sdk, DEVECO_HOME: home };
  const compile = (name, { machine = abi, marker = '.arkclash.mahoro', id = 1, tls = 'global-dynamic',
    soname = name, omit = '' } = {}) => {
    const symbols = ['Start', 'Stop', 'ReclaimMemory', 'AttachTun', 'DetachTun', 'UpdateVpnState',
      'RuntimeStatus', 'Reload', 'Prefetch', 'Fetch', 'SetCommandHandler', 'Reply', 'Emit',
      'RunningProfile', 'Version', 'Free'];
    const target = machine === 'x86_64' ? 'x86_64' : 'aarch64';
    execFileSync(join(llvm, 'clang'), [
      `--target=${target}-unknown-linux-ohos`, '-fuse-ld=lld', '-shared', '-nostdlib', '-fPIC',
      '-fno-emulated-tls', `-ftls-model=${tls}`, '-Wl,--build-id=sha1', `-Wl,-soname,${soname}`,
      '-x', 'c', '-', '-o', join(libs, name),
    ], { input: `
      __thread int counter;
      int get_counter(void) { return counter; }
      ${tls === 'initial-exec' ? 'static int local; int *relocations[4096] = { [0 ... 4095] = &local };' : ''}
      __attribute__((section("${marker}"))) const int build = ${id};
      ${name === 'libclash.so' ? symbols.filter(s => s !== omit).map(s => `void ArkClash${s}(void){}`).join('\n') : ''}
    ` });
  };
  const core = 'libclash.so';
  const store = 'libarkstore_impl.so';
  compile(core);
  compile(store);
  const pack = file => execFileSync('python3', ['-c', `
from zipfile import ZipFile
from pathlib import Path
import sys
with ZipFile(sys.argv[1], 'w') as hap:
    for lib in Path(sys.argv[2]).glob('*.so'):
        hap.write(lib, f'libs/{lib.parent.name}/{lib.name}')
`, file, libs]);
  return { home, env, libs, compile, core, store, pack };
}

for (const abi of ['arm64-v8a', 'x86_64']) {
  test(`原生门禁 ${abi} 接受动态 TLS，拒绝两库的静态 TLS、错误 SONAME 和缺失导出`, async t => {
    const { env, libs, compile, core, store } = await nativeFixture(t, abi);
    const check = () => spawnSync('python3', [join(root, 'scripts/core/check-native.py'), libs], {
      encoding: 'utf8', env,
    });
    const good = check();
    assert.equal(good.status, 0, good.stderr);
    for (const [lib, options, error] of [
      [core, { tls: 'initial-exec' }, /initial-exec TLS/],
      [store, { tls: 'initial-exec' }, /initial-exec TLS/],
      [store, { soname: core }, /SONAME/],
      [core, { omit: 'Free' }, /C ABI/],
    ]) {
      compile(lib, options);
      const bad = check();
      assert.equal(bad.status, 1);
      assert.match(bad.stderr, error);
      compile(lib);
    }
  });
}

test('打包后只能安装本轮对应的签名包，设备未确认时不能启动旧应用', async t => {
  const { home, env, libs, compile, core, store, pack } = await nativeFixture(t, 'x86_64');
  await copyScripts(home, ['Makefile', 'core/arkclash.h', 'scripts/env.sh', 'scripts/build-hap.sh',
    'scripts/device.sh', 'scripts/core/check-native.py']);
  await mkdir(join(home, 'AppScope'));
  await writeFile(join(home, 'AppScope/app.json5'), '{"bundleName":"test.app","versionName":"0.7.3"}');
  await mkdir(join(home, 'dist'));
  await mkdir(join(home, 'tools/hvigor/bin'), { recursive: true });
  await writeFile(join(home, 'tools/hvigor/bin/hvigorw'), `#!/bin/sh
set -e
out=entry/build/default/outputs/default
mkdir -p "$out"
cp fresh.hap "$out/entry-default-unsigned.hap"
`, { mode: 0o755 });
  await mkdir(join(env.OHOS_SDK, 'toolchains'));
  await writeFile(join(env.OHOS_SDK, 'toolchains/hdc'), `#!/bin/sh
echo "$*" >> calls
case "$3 $4" in
  'install -r') echo "$INSTALL_REPLY"; exit "$INSTALL_EXIT" ;;
  'shell aa') echo "$START_REPLY" ;;
  'hilog ') echo 'ArkClashCore connected' ;;
  'shell hidumper'*) printf 'vpn stopped\\r\\nARKCLASH_QUERY_DONE\\r\\n' ;;
  *) exit 22 ;;
esac
`, { mode: 0o755 });
  const make = (goal, overrides = {}) => spawnSync('make', [goal, 'MODE=release', 'VARIANT=tablet-pc'], {
    cwd: home, encoding: 'utf8', env: {
      ...env, SKIP_PREP: '1', HDC_TARGET: 'device-B', ARKCLASH_RELEASE_VERSION: '0.7.4-beta.1',
      INSTALL_REPLY: 'install bundle successfully', INSTALL_EXIT: '0', START_REPLY: 'start ability successfully',
      ...overrides,
    }
  });
  const prefix = 'ArkClash-0.7.4-beta.1-release-tablet-pc-x86_64';
  const signed = join(home, 'dist', `${prefix}-signed.hap`);
  const others = ['0.7.3-release-tablet-pc-x86_64', '0.7.4-beta.1-debug-tablet-pc-x86_64',
    '0.7.4-beta.1-release-x86_64', '0.7.4-beta.1-release-tablet-pc'].map(s => `ArkClash-${s}-signed.hap`);
  pack(join(home, 'fresh.hap'));
  for (const name of others) pack(join(home, 'dist', name));
  pack(signed);
  const build = make('hap');
  assert.equal(build.status, 0, build.stderr);
  assert.deepEqual((await readdir(join(home, 'dist'))).sort(), [...others, `${prefix}-unsigned.hap`].sort());
  assert.notEqual(make('run').status, 0);
  assert.ok(!(await readdir(home)).includes('calls'));

  const calls = async () => (await readFile(join(home, 'calls'), 'utf8')).split('\n').filter(Boolean);
  const installCall = `-t device-B install -r ${signed}`;
  const startCall = '-t device-B shell aa start -a EntryAbility -b test.app';
  pack(signed);
  for (const failure of [{ INSTALL_REPLY: 'signature invalid' }, { INSTALL_EXIT: '1' }]) {
    await writeFile(join(home, 'calls'), '');
    assert.notEqual(make('run', failure).status, 0);
    assert.deepEqual(await calls(), [installCall]);
  }
  await writeFile(join(home, 'calls'), '');
  assert.notEqual(make('run', { START_REPLY: 'device offline' }).status, 0);
  assert.deepEqual(await calls(), [installCall, startCall]);
  await writeFile(join(home, 'calls'), '');
  for (const goal of ['run', 'log', 'vpn-exits']) {
    const result = make(goal);
    assert.equal(result.status, 0, result.stderr);
    if (goal === 'vpn-exits') assert.equal(result.stdout.trim(), 'vpn stopped');
  }
  const history = await calls();
  assert.deepEqual(history.slice(0, 3), [installCall, startCall, '-t device-B hilog']);
  assert.match(history[3], /^-t device-B shell hidumper .*test\.app:vpn/);

  await writeFile(join(home, 'calls'), '');
  compile(store, { id: 2 });
  assert.match(make('install').stderr, /libarkstore_impl\.so.*与本次构建不符/);
  await rm(join(libs, store));
  assert.match(make('install').stderr, /缺少 .*libarkstore_impl\.so.*make core ABI=x86_64/);
  await rm(join(libs, core));
  assert.deepEqual(await calls(), []);
  // 没有本地库时可装预编译包，但文件名和 ZIP 目录不能代替 ELF 身份。
  assert.equal(make('install').status, 0);
  for (const [options, error] of [[{ marker: '.go.buildinfo' }, /Mahoro/], [{ machine: 'arm64-v8a' }, /ELF64/]]) {
    compile(core, options);
    compile(store);
    pack(signed);
    await rm(join(libs, core));
    await rm(join(libs, store));
    assert.match(make('install').stderr, error);
  }
  assert.deepEqual(await calls(), [installCall]);
});
