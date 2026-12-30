// 在临时目录重放历史工具链和模块选择。只编译最小消费者，不执行分析器、发布或装机。
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

const workflow = '.github/workflows/codeql.yml';
const read = file => readFileSync(file, 'utf8');
const env = { ...process.env, GOMAXPROCS: '4', GOENV: 'off', GOFLAGS: '', GOWORK: 'off' };
delete env.GOROOT;
const go = (cwd, tool, key) => execFileSync('go', ['env', key], {
  encoding: 'utf8', cwd, env: { ...env, GOTOOLCHAIN: tool }
}).trim();

function compare(id, sha, title, run) {
  test(`GoBuild-${id} ${sha} ${title}`, t => {
    mkdirSync('.toolchain', { recursive: true });
    const root = mkdtempSync(join(process.cwd(), '.toolchain/history-go-'));
    try {
      for (const rev of [`${sha}^`, sha]) {
        const dir = join(root, rev);
        mkdirSync(dir);
        const files = ['scripts', 'core/go.mod', 'core/go.sum', '.go-version'];
        if (sha === 'd5a3c40b' || sha === '03280d01') files.push(workflow);
        const archive = execFileSync('git', ['archive', rev, ...files], { maxBuffer: 16 << 20 });
        execFileSync('tar', ['-xf', '-', '-C', dir], { input: archive });
        const version = `go${read(join(dir, '.go-version')).trim()}`;
        const input = { dir, version, source: file => read(join(dir, file)), fixed: rev === sha };
        t.diagnostic(`${rev}: ${run(input)}`);
      }
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });
}

// 从旧脚本选取真正的子进程调用，替换的仅是工作目录里的消费方。
compare('001', 'd758eb36', '本机 Go 版本不同时，测试二进制仍由项目指定版本构建', ({ dir, version, source, fixed }) => {
  const local = go(dir, 'local', 'GOVERSION');
  assert.notEqual(local, version, '该反例需要与 1.26.5 不同的宿主 Go');
  writeFileSync(join(dir, 'go.mod'), 'module history.local/version\n\ngo 1.26\n');
  writeFileSync(join(dir, 'version_test.go'), `package version
import ("testing"; "runtime")
func TestCompiler(t *testing.T) {
  if runtime.Version() != "${version}" { t.Errorf("unexpected compiler: %s", runtime.Version()) }
}`);
  const code = source('scripts/verify-core.mjs');
  const declaration = code.match(/^const goEnv = .+;$/m)?.[0] ?? '';
  const context = { sandbox: dir, executable: join(dir, 'core.test'), process: { env }, goVersion: version.slice(2), spawnSync };
  runInNewContext(declaration, context);
  const outputs = [...code.matchAll(/const (?:build|result) = (spawnSync\([\s\S]*?\));/g)].map(([, call]) =>
    runInNewContext(call, context));
  assert.equal(outputs.length, fixed ? 2 : 1);
  const result = outputs.at(-1);
  if (fixed) {
    assert.equal(outputs[0].status, 0, outputs[0].stderr);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /--- PASS: TestCompiler/);
    return version;
  }
  assert.equal(result.status, 1, result.stderr);
  assert.ok(result.stdout.includes(`unexpected compiler: ${local}`), result.stdout);
  return local;
});

// 只执行选定编译器的前缀，用实际 Go 查询工具目录，不把路径差异当作 CodeQL 提取成功。
compare('002', 'd5a3c40b', '手动编译使用 CI 安装的 Go 而非另复制的运行时', ({ dir, source, version, fixed }) => {
  const stock = go(dir, version, 'GOROOT');
  const standard = go(dir, version, 'GOTOOLDIR');
  const runner = source(workflow);
  const build = source('scripts/build-core.sh');
  let commands;
  if (/^\s*- run: make core$/m.test(runner)) {
    const end = build.indexOf('cd "$ROOT/core"');
    assert.ok(end > 0);
    commands = build.slice(0, end) + '\n"$GO" env GOTOOLDIR';
  } else {
    const [, compiler] = runner.match(/^\s+(\S+) build -tags with_gvisor/m);
    commands = `${compiler} env GOTOOLDIR`;
  }
  const tool = execFileSync('bash', ['-ec', commands, join(dir, 'scripts/build-core.sh')], {
    encoding: 'utf8', cwd: dir, env: { ...env, GOTOOLCHAIN: 'local', PATH: `${stock}/bin:${env.PATH}` }
  }).trim().split('\n').at(-1);
  assert.equal(tool === standard, fixed);
  if (!fixed) assert.ok(tool.startsWith(`${dir}/.toolchain/${version}-ohos/`));
  return fixed ? '标准工具目录' : '复制后的工具目录';
});

function compile(input, setup, module, name, expression, expected) {
  const { dir, version, fixed } = input;
  writeFileSync(join(dir, 'core', 'consumer.go'), `package consumer
import "github.com/metacubex/mihomo/adapter"
var _ ${expected} = ${expression}
`);
  const result = spawnSync('bash', ['-euc', `ROOT=$PWD
${setup}
go build -mod=readonly ${module} consumer.go`], {
    cwd: dir, encoding: 'utf8', env: { ...env, GOTOOLCHAIN: version, CGO_ENABLED: '0', TMPDIR: dir }
  });
  if (fixed) assert.equal(result.status, 0, result.stderr);
  else {
    assert.equal(result.status, 1, result.stderr);
    assert.ok(result.stderr.split('\n').some(line => line.includes('consumer.go:') && line.includes(name) &&
      /undefined|no field or method/.test(line)), result.stderr);
  }
  return `${name}: ${fixed ? '接口可用' : '接口未定义'}`;
}

compare('003', '03280d01', '分析构建能解析业务依赖增加的回调', input => {
  const runner = input.source(workflow);
  let setup, module;
  if (runner.includes('run: make core-codeql')) {
    const script = input.source('scripts/ci/build-codeql.sh');
    const start = script.indexOf('WORK="$(mktemp -d)"');
    const end = script.indexOf('CGO_ENABLED=1', start);
    assert.ok(start >= 0 && end > start);
    setup = script.slice(start, end);
    module = script.match(/-modfile "[^"]+"/)[0];
  } else {
    const [, cwd] = runner.match(/working-directory: (\w+)/);
    setup = `cd ${cwd}`;
    module = runner.match(/go build .+?(-modfile \S+)/)?.[1] ?? '';
  }
  return compile(input, setup, module, 'HealthCheckCallback', 'adapter.HealthCheckCallback', '');
});

compare('004', 'df201a77', '静态检查所见模块可编译相同的节点定义读取接口', input => {
  const script = input.source('scripts/lint.sh');
  const fragment = script.slice(script.indexOf('lint_vuln()'));
  const start = fragment.indexOf('(', fragment.indexOf('go install '));
  const end = fragment.indexOf('CGO_ENABLED=', start);
  assert.ok(start >= 0 && end > start);
  return compile(input, fragment.slice(start + 1, end).replace(/&&\s*$/, ''), '',
    'ArkClashRawDefinition', '(*adapter.Proxy).ArkClashRawDefinition', 'func(*adapter.Proxy) map[string]any');
});
