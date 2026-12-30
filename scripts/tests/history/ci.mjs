// 只回放依赖选择与门控表达式，不执行构建或发版。
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { matchesGlob } from 'node:path';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

const build = 'scripts/build-core.sh';
const git = (rev, path) => execFileSync('git', ['show', `${rev}:${path}`], { encoding: 'utf8' });
function section(text, from, until) {
  const start = text.indexOf(from), end = text.indexOf(until, start);
  if (start < 0 || end <= start) throw new Error('无法提取历史命令片段');
  return text.slice(start, end);
}
function contrast(id, sha, title, probe, broken, fixed) {
  test(`${id} ${sha} ${title}`, t => {
    for (const [rev, expected] of [[`${sha}^`, broken], [sha, fixed]]) {
      const observed = probe(rev);
      assert.deepEqual(observed, expected, rev);
      t.diagnostic(`${rev}: ${JSON.stringify(observed)}`);
    }
  });
}

// 合成模块只经文件代理交付；子进程看不到工程、用户目录、模块缓存或外网。
function goFragment(module, version, commands) {
  const env = { PATH: process.env.PATH, GOENV: 'off', GOTOOLCHAIN: 'local' };
  const root = execFileSync('go', ['env', 'GOROOT'], { encoding: 'utf8', env }).trim();
  return execFileSync('bwrap', [
    '--unshare-all', '--die-with-parent', '--ro-bind', '/usr', '/usr',
    '--symlink', 'usr/bin', '/bin', '--ro-bind', '/lib', '/lib', '--ro-bind-try', '/lib64', '/lib64',
    '--ro-bind', root, '/pinned', '--dev', '/dev', '--proc', '/proc', '--tmpfs', '/work',
    '--tmpfs', '/tmp', '--chdir', '/work', '--clearenv', '--setenv', 'PATH', '/usr/bin:/bin',
    '/bin/bash', '-euo', 'pipefail', '-s', '--', module, version
  ], { encoding: 'utf8', env, input: `
export HOME=/work GOENV=off GOTOOLCHAIN=local GOPROXY=file:///work/proxy GOSUMDB=off
export GOMODCACHE=/work/modules GOCACHE=/work/build-cache
mod=$1 version=$2
repository=/work/proxy/$mod/@v
source=$mod@$version
mkdir -p "$repository" "$source" core system
printf 'module %s\n\ngo 1.21\n' "$mod" > "$source/go.mod"
printf 'synthetic input for %s\n' "$version" > "$source/payload"
cp "$source/go.mod" "$repository/$version.mod"
printf '{"Version":"%s","Time":"2026-09-22T04:11:03Z"}\n' "$version" > "$repository/$version.info"
zip -q "$repository/$version.zip" "$source/go.mod" "$source/payload"
printf 'module local.test/check\n\ngo 1.21\n\nrequire %s %s\n' "$mod" "$version" > core/go.mod
TOOLCHAIN=/pinned
GO=$TOOLCHAIN/bin/go
cd core
${commands}
` }).trim();
}

contrast('OldCI-001', '33275a03', '冷缓存和预热缓存均能复制指定的 gVisor 源目录', rev => {
  const source = git(rev, build);
  const locate = section(source, 'mkdir -p "$PATCHED_DIR"', 'cp -R "$GVISOR_DIR"');
  const copy = section(source, 'cp -R "$GVISOR_DIR"', 'chmod -R u+w "$PATCHED_DIR/gvisor"').trim();
  return goFragment('github.com/metacubex/gvisor', 'v0.0.0-20260922041103-e2cbcd6e7400', `
for state in cold warm; do
  if [[ $state == warm ]]; then "$GO" mod download "$mod"; fi
  PATCHED_DIR=/work/$state
  ${locate}
  if ${copy} 2>/work/copy-error; then
    cmp "/work/$source/payload" "$PATCHED_DIR/gvisor/payload"
    echo copied
  elif [[ -z $GVISOR_DIR && ! -d $PATCHED_DIR/gvisor ]]; then
    echo empty-dir
  else cat /work/copy-error >&2; exit 1; fi
done`).split('\n');
}, ['empty-dir', 'copied'], ['copied', 'copied']);

contrast('OldCI-002', '17b7201c', '准备子进程执行的裸 go 与指定工具链一致', rev => {
  const exports = section(git(rev, build), 'GO="$TOOLCHAIN/bin/go"', 'cd "$ROOT/core"');
  const prepare = section(git(rev, 'scripts/prepare-mihomo.sh'), 'go mod download', 'chmod -R u+w "$DEST"');
  // 选用两份同版本的可执行文件，在执行原命令后核对 Bash 实际解析到的路径。
  return goFragment('github.com/metacubex/mihomo', 'v1.19.34', `
cp "$GO" /work/system/go
export PATH=/work/system:$PATH
${exports}
bash -euo pipefail <<'CHILD'
DEST=/work/prepared
${prepare}
chosen=$(hash -t go)
cmp /work/github.com/metacubex/mihomo@v1.19.34/payload "$DEST/payload"
[[ $(go env GOROOT) == /pinned ]]
if [[ $chosen -ef "$GOROOT/bin/go" ]]; then echo pinned
elif [[ $chosen -ef /work/system/go ]]; then echo system
else exit 1; fi
CHILD`);
}, 'system', 'pinned');

function workflow(rev, path) {
  return JSON.parse(execFileSync('python3', ['-I', '-c',
    'import json,sys,yaml; json.dump(yaml.safe_load(sys.stdin),sys.stdout)'
  ], { input: git(rev, path), encoding: 'utf8' }));
}
// 只求值这几条与 JavaScript 兼容的布尔和字符串表达式，不模拟整个 Actions。
function evaluate(expression, context) {
  const js = expression.replace(/^\$\{\{\s*|\s*\}\}$/g, '')
    .replace(/\.([\w]+(?:-[\w]+)+)/g, "['$1']");
  return runInNewContext(js, context, { timeout: 100 });
}

contrast('OldCI-003', '79893e6c', '自动发版跳过 check 后 HAP 和发布仍放行，失败或取消则阻断', rev => {
  const { jobs } = workflow(rev, '.github/workflows/release.yml');
  // 各自输入上游的隐式成功状态，单独验证 HAP 和发布两道门。
  const gate = (job, upstream, result, success, cancelled = false) => evaluate(jobs[job].if ?? 'success()', {
    needs: { [upstream]: { result } }, success: () => success, cancelled: () => cancelled
  });
  const check = event_name => evaluate(jobs.check.if, { github: { event_name } });
  assert.equal(check('push'), false);
  assert.equal(check('workflow_dispatch'), true);
  assert.equal(gate('core', 'check', 'skipped', false), true);
  assert.equal(gate('core', 'check', 'failure', false), false);
  const automatic = {};
  for (const [job, upstream] of [['hap', 'core'], ['publish', 'hap']]) {
    assert.equal(gate(job, upstream, 'success', true), true);
    for (const failed of ['failure', 'skipped', 'cancelled']) {
      assert.equal(gate(job, upstream, failed, false), false);
    }
    assert.equal(gate(job, upstream, 'success', false, true), false);
    automatic[job] = gate(job, upstream, 'success', false);
  }
  return automatic;
}, { hap: false, publish: false }, { hap: true, publish: true });

// 仅关心精确命中；原 hashFiles 对内存工作区计算，改动的是文件内容而非表达式。
const hash = data => createHash('sha256').update(data).digest();
function render(key, files) {
  const hashFiles = (...patterns) => {
    const paths = Object.keys(files).filter(p => patterns.some(pattern => matchesGlob(p, pattern))).sort();
    return paths.length ? hash(Buffer.concat(paths.map(p => hash(files[p])))).toString('hex') : '';
  };
  return key.replace(/\$\{\{.*?\}\}/g, expr => evaluate(expr, {
    runner: { os: 'Linux' }, inputs: { mode: 'debug' }, hashFiles
  }));
}
contrast('OldCI-004', 'a16e41a9', '仅 entry 锁变化使两份精确缓存失效并放行安装', rev => {
  const { steps } = workflow(rev, '.github/actions/build-hap/action.yml').runs;
  const ohpm = steps.find(s => s.id === 'ohpm-cache');
  const hvigor = steps.find(s => s.with?.path?.split('\n').includes('entry/.cxx'));
  const install = steps.find(s => s.name === '安装 ohpm 依赖');
  const lock = 'entry/oh-package-lock.json5';
  const files = Object.fromEntries(['oh-package.json5', 'entry/oh-package.json5', 'build-profile.json5', lock]
    .map(path => [path, git('a16e41a9', path)]));
  const keys = () => [ohpm, hvigor].map(s => render(s.with.key, files));
  const cache = new Set(keys());
  function probe() {
    const [ohpmHit, hvigorHit] = keys().map(key => cache.has(key));
    const runInstall = evaluate(install.if, { steps: {
      [ohpm.id]: { outputs: { 'cache-hit': String(ohpmHit) } }
    } });
    return { ohpmHit, hvigorHit, runInstall };
  }
  const hit = { ohpmHit: true, hvigorHit: true, runInstall: false };
  assert.deepEqual(probe(), hit);
  files['notes.txt'] = 'irrelevant change';
  assert.deepEqual(probe(), hit);
  delete files['notes.txt'];
  const changed = JSON.parse(files[lock]);
  changed.specifiers['@zxing/text-encoding@^0.9.0'] = '@zxing/text-encoding@0.9.1';
  files[lock] = JSON.stringify(changed, null, 2) + '\n';
  const result = probe();
  files['oh-package-lock.json5'] = '{}';
  assert.deepEqual(probe(), { ohpmHit: false, hvigorHit: false, runInstall: true });
  return result;
}, { ohpmHit: true, hvigorHit: true, runInstall: false }, { ohpmHit: false, hvigorHit: false, runInstall: true });

contrast('OldCI-005', '052e2b78', '只改安装脚本时应分别刷新 CLT 和 NDK 缓存', rev => {
  const scripts = ['scripts/ci/fetch-harmonyos-tools.sh', 'scripts/ci/fetch-ohos-ndk.sh'];
  const files = Object.fromEntries(scripts.map(p => [p, git('052e2b78', p)]));
  const expressions = ['setup-harmonyos-tools', 'setup-ohos-ndk'].map(action => {
    const { steps } = workflow(rev, `.github/actions/${action}/action.yml`).runs;
    return steps.find(s => s.uses?.startsWith('actions/cache@')).with.key;
  });
  const entries = expressions.map(key => render(key, files));
  return scripts.map(source => {
    const changed = { ...files, [source]: files[source] + '\n' };
    return expressions.map((key, i) => render(key, changed) !== entries[i]);
  });
}, [[false, false], [false, false]], [[true, false], [false, true]]);

contrast('OldCI-006', '94bb9495', '发版没有创建 PR 时不对空串解析 JSON', rev => {
  const { steps } = workflow(rev, '.github/workflows/release.yml').jobs['release-please'];
  const ref = steps.find(s => s.with?.ref?.includes('steps.release.outputs.pr')).with.ref;
  const { PR_NUMBER, PR_BRANCH } = steps.find(s => s.env?.PR_NUMBER && s.env?.PR_BRANCH).env;
  const fields = [ref, PR_NUMBER, PR_BRANCH];
  const read = pr => fields.map(expr => {
    try {
      return evaluate(expr, { steps: { release: { outputs: { pr } } }, fromJSON: JSON.parse });
    } catch (error) {
      if (error.name !== 'SyntaxError') throw error;
      return 'parse-error';
    }
  });
  assert.deepEqual(read('{"number":123,"headBranchName":"candidate"}'), ['candidate', 123, 'candidate']);
  assert.deepEqual(read('not-json'), Array(3).fill('parse-error'));
  return read('');
}, Array(3).fill('parse-error'), Array(3).fill(undefined));

contrast('OldCI-007', 'bd7b5f32', '宿主构建排除鸿蒙专用文件，目标构建仍包含它们', rev => {
  const platform = ['hilog', 'loopback', 'socket', 'system_dns', 'tailscale_network'];
  const populate = platform.map(name => {
    const data = Buffer.from(git(rev, `core/${name}.go`)).toString('base64');
    return `printf '%s' '${data}' | base64 -d > ${name}.go`;
  }).join('\n');
  const result = goFragment('example.org/offline', 'v0.1.0', `
${populate}
printf '%s\\n' 'package main' > common.go
export CGO_ENABLED=1 GOOS=linux GOARCH=amd64
for tag in host ohos; do
  "$GO" list -e -tags="$tag" -f '{{range .GoFiles}}{{println .}}{{end}}{{range .CgoFiles}}{{println .}}{{end}}' . | sort
  echo --
done`);
  const [host, device] = result.split('--').map(part => part.trim().split(/\s+/));
  const expected = ['common.go', ...platform.map(name => name + '.go')].sort();
  assert.deepEqual(device, expected);
  assert.ok(host.includes('common.go'));
  return host.filter(name => name !== 'common.go');
}, ['hilog.go', 'loopback.go', 'socket.go', 'system_dns.go', 'tailscale_network.go'], []);

contrast('OldCI-008', 'be09efb6', '恢复编译缓存后分析步骤仍有实际的 Go 编译输入', rev => {
  const { steps } = workflow(rev, '.github/workflows/codeql.yml').jobs.go;
  const flags = steps.find(step => step.run === 'make core').env?.GOFLAGS ?? '';
  assert.match(flags, /^[a-zA-Z -]*$/);
  // 检查真实编译器的执行，不运行分析服务，也不把编译事件视为提取成功。
  const traces = goFragment('example.org/offline', 'v0.1.0', `
printf '%s\\n' 'package sample' 'func Increment(i int) int { return i + 1 }' > sample.go
for pass in cold cached analysis; do
  if [[ $pass == analysis ]]; then export GOFLAGS='${flags}'; fi
  "$GO" build -x . 2>build.log
  if grep -Eq '/compile .*sample\\.go' build.log; then echo compiled; else echo reused; fi
done`).split(/\s+/);
  assert.deepEqual(traces.slice(0, 2), ['compiled', 'reused']);
  return traces[2];
}, 'reused', 'compiled');
