import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const CHANGES_PY = path.join(ROOT, 'scripts/ci/changes.py');
const FORMAT_NOTES_PY = path.join(ROOT, 'scripts/ci/format-release-notes.py');

function runChanges(files) {
  const stdout = execFileSync('python3', [CHANGES_PY, '--files', ...files], {
    cwd: ROOT,
    encoding: 'utf8',
  });
  const out = {};
  for (const line of stdout.trim().split('\n')) {
    const [k, v] = line.split('=');
    out[k] = v === 'true';
  }
  return out;
}

function runChangesEnv(env) {
  const stdout = execFileSync('python3', [CHANGES_PY], {
    cwd: ROOT,
    encoding: 'utf8',
    env: { ...process.env, ...env },
  });
  const out = {};
  for (const line of stdout.trim().split('\n')) {
    const [k, v] = line.split('=');
    out[k] = v === 'true';
  }
  return out;
}

function runFormatNotes(args, input = '') {
  return execFileSync('python3', [FORMAT_NOTES_PY, ...args], {
    cwd: ROOT,
    encoding: 'utf8',
    input,
  });
}

test('changes.py 仅改文档/官网时跳过 core 与 ui 构建，仅触发 website', () => {
  assert.deepEqual(runChanges(['README.md', 'docs/ci.md', 'website/astro.config.mjs']), {
    core: false,
    ui: false,
    build: false,
    website: true,
    deps: false,
  });
});

test('changes.py 仅改 ArkTS UI 时只触发 ui 与 build，跳过 core-test', () => {
  assert.deepEqual(runChanges(['entry/src/main/ets/features/tools/RunPage.ets']), {
    core: false,
    ui: true,
    build: true,
    website: false,
    deps: false,
  });
});

test('changes.py 改服务图标时同时触发 ui 与 website', () => {
  assert.deepEqual(runChanges(['entry/src/main/resources/base/media/svc_openai.svg']), {
    core: false,
    ui: true,
    build: true,
    website: true,
    deps: false,
  });
});

test('changes.py 改 core Go 依赖时触发 core、build 与 deps', () => {
  assert.deepEqual(runChanges(['core/go.sum']), {
    core: true,
    ui: false,
    build: true,
    website: false,
    deps: true,
  });
});

test('changes.py 遇到未登记根文件时保守触发完整构建', () => {
  assert.deepEqual(runChanges(['some-new-root-config.toml']), {
    core: true,
    ui: true,
    build: true,
    website: false,
    deps: false,
  });
});

test('changes.py 同时识别 merge commit 与 squash 合并的 release-please 发版提交', () => {
  const skipped = { core: false, ui: false, build: false, website: false, deps: false };
  assert.deepEqual(
    runChangesEnv({
      EVENT: 'push',
      HEAD_MESSAGE: 'Merge pull request #153 from VOD-Studio/release-please--branches--main',
    }),
    skipped
  );
  assert.deepEqual(
    runChangesEnv({
      EVENT: 'push',
      HEAD_MESSAGE: 'chore(main): release 0.6.9 (#153)\n\nbody',
    }),
    skipped
  );
});

test('format-release-notes.py 自动清洗 scope、SHA 链接、内部项与重复条目，且不含表情与安装包表', () => {
  const raw = [
    '## [0.7.0](https://github.com/VOD-Studio/ArkClash/compare/v0.6.9...v0.7.0) (2026-12-08)',
    '',
    '### 新增',
    '',
    '* **run:** 支持通知、音频、定位、画中画四种后台保活方式 ([e48f290](https://github.com/VOD-Studio/ArkClash/commit/e48f290))',
    '* **toolchain:** 升级 Go 补丁脚本 ([1234567](https://github.com/VOD-Studio/ArkClash/commit/1234567))',
    '* **run:** 支持通知、音频、定位、画中画四种后台保活方式。 ([abcdef1](https://github.com/VOD-Studio/ArkClash/commit/abcdef1))',
    '',
    '### 性能',
    '',
    '* **ui:** 异步采集界面进程内存 ([2345678](https://github.com/VOD-Studio/ArkClash/commit/2345678))',
    '',
    '### 修复',
    '',
    '* **home:** 已连接路由更新时保留出口结果 ([1d2fd81](https://github.com/VOD-Studio/ArkClash/commit/1d2fd81))',
    '* **tests:** 修复宿主单测路径 ([3456789](https://github.com/VOD-Studio/ArkClash/commit/3456789))',
    '',
    '### 重构',
    '',
    '* **core:** 拆分内部引擎包 ([4567890](https://github.com/VOD-Studio/ArkClash/commit/4567890))',
  ].join('\n');

  const out = runFormatNotes(['--tag', 'v0.7.0', '--repo', 'VOD-Studio/ArkClash'], raw);
  const top = out.split('<details>')[0];

  assert.match(top, /### 新增功能\n\n- 支持通知、音频、定位、画中画四种后台保活方式/);
  assert.match(top, /### 体验优化\n\n- 异步采集界面进程内存/);
  assert.match(top, /### 问题修复\n\n- 已连接路由更新时保留出口结果/);
  // 去重、隐藏内部 scope 与重构、不含英文 scope / SHA / 表情 / 安装包表。
  assert.equal(top.match(/四种后台保活方式/g)?.length, 1);
  assert.doesNotMatch(top, /toolchain|tests|重构|e48f290|\*\*run:\*\*|安装包说明|[✨⚡🐛📦]/u);
  // 底部折叠保留完整技术变更与两个未签名包校验命令。
  assert.match(out, /<summary>完整技术变更与校验方式<\/summary>/);
  assert.match(out, /toolchain/);
  assert.match(out, /ArkClash-0\.7\.0-unsigned\.hap/);
  assert.match(out, /ArkClash-0\.7\.0-tablet-pc-unsigned\.hap/);
  assert.doesNotMatch(out, /debug-signed/);

  // 幂等：重复执行不二次嵌套。
  const twice = runFormatNotes(['--tag', 'v0.7.0', '--repo', 'VOD-Studio/ArkClash'], out);
  assert.equal(twice, out);
});

test('format-release-notes.py 优先采用手写版本说明文件，全内部提交时提供默认摘要', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'arkclash-notes-'));
  try {
    const custom = path.join(dir, 'v0.7.0.md');
    writeFileSync(custom, '### 新增功能\n\n- 全新四模式后台保活\n', 'utf8');
    const out = runFormatNotes(
      ['--tag', 'v0.7.0', '--repo', 'VOD-Studio/ArkClash', '--notes-file', custom],
      '### 修复\n\n* **toolchain:** 内部修复 ([1234567](https://example.com/1234567))\n'
    );
    const top = out.split('<details>')[0];
    assert.match(top, /全新四模式后台保活/);
    assert.doesNotMatch(top, /内部修复/);

    const fallback = runFormatNotes(
      ['--tag', 'v0.7.1', '--repo', 'VOD-Studio/ArkClash'],
      '### 修复\n\n* **toolchain:** 内部修复 ([1234567](https://example.com/1234567))\n'
    );
    assert.match(fallback.split('<details>')[0], /常规稳定性优化与问题修复/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
