import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const CHANGES_PY = path.join(ROOT, 'scripts/ci/changes.py');
const FORMAT_NOTES_PY = path.join(ROOT, 'scripts/ci/format-release-notes.py');
const NOTIFY_TG_PY = path.join(ROOT, 'scripts/ci/notify-telegram.py');
const OVERRIDE_VER_PY = path.join(ROOT, 'scripts/ci/override-release-version.py');
const GEN_ABOUT_DATA_MJS = path.join(ROOT, 'scripts/tools/gen-about-data.mjs');

test('预发布草稿绑定构建提交，只续传缺失文件并拒绝重用已公开 tag', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'arkclash-beta-release-'));
  const scripts = path.join(dir, 'scripts', 'ci');
  const dist = path.join(dir, 'dist');
  const bin = path.join(dir, 'bin');
  const sha = 'a'.repeat(40);
  const tag = 'v0.7.3-beta.1';
  const version = tag.slice(1);
  const hap = `ArkClash-${version}-ohos-arm64-unsigned.hap`;
  const tablet = `ArkClash-${version}-ohos-tablet-2in1-arm64-unsigned.hap`;
  const script = path.join(scripts, 'publish-release.sh');
  const state = path.join(dir, 'state.json');
  const env = { HOME: dir, PATH: `${bin}:${process.env.PATH}`, GITHUB_SHA: sha, BETA_STATE: state, GITHUB_STEP_SUMMARY: '' };
  const run = (args, options = {}) => spawnSync('bash', [script, ...args], { cwd: dir, env: { ...env, ...options }, encoding: 'utf8' });
  const load = () => JSON.parse(readFileSync(state, 'utf8'));
  const save = value => writeFileSync(state, JSON.stringify(value));
  try {
    mkdirSync(scripts, { recursive: true });
    mkdirSync(dist);
    mkdirSync(bin);
    writeFileSync(script, readFileSync(path.join(ROOT, 'scripts/ci/publish-release.sh')));
    writeFileSync(path.join(scripts, 'format-release-notes.py'), readFileSync(FORMAT_NOTES_PY));
    writeFileSync(path.join(dist, `ArkClash-${version}-release-unsigned.hap`), 'default');
    writeFileSync(path.join(dist, `ArkClash-${version}-release-tablet-pc-unsigned.hap`), 'tablet-pc');
    writeFileSync(path.join(bin, 'git'), `#!/bin/sh
case "$*" in
  ls-remote*) exit "\${BETA_TAG_STATUS:-2}" ;;
  *rev-parse*v0.7.2*) exit 0 ;;
  *log*v0.7.2..HEAD) printf 'abcdef1\\tfix(vpn): 恢复断线重连\\nabcdef2\\tfeat(ui): 新增订阅搜索\\n' ;;
  *) exit 1 ;;
esac
`, { mode: 0o755 });
    writeFileSync(path.join(bin, 'gh'), `#!/usr/bin/env node
const fs = require('node:fs');
const args = process.argv.slice(2);
const file = process.env.BETA_STATE;
const state = JSON.parse(fs.readFileSync(file, 'utf8'));
const save = () => fs.writeFileSync(file, JSON.stringify(state));
const print = value => process.stdout.write(JSON.stringify(value));
if (args[0] === 'api') {
  print(state.assets);
} else if (args[1] === 'create') {
  state.create = args;
  state.release = { databaseId: 1, isDraft: true, isPrerelease: true, targetCommitish: args[args.indexOf('--target') + 1],
    name: args[args.indexOf('--title') + 1] };
  save();
} else if (args[1] === 'view' && args.includes('.body')) {
  process.stdout.write(state.body ?? "## What's Changed\\n* feat(ui): 新增订阅搜索 by @user in https://example.invalid/pull/1\\n");
} else if (args[1] === 'edit') {
  state.body = fs.readFileSync(args[args.indexOf('--notes-file') + 1], 'utf8');
  save();
} else if (args[1] === 'view' && state.release) {
  print(state.release);
} else if (args[1] === 'upload') {
  state.uploads.push(args.slice(3));
  save();
} else {
  process.exitCode = 1;
}
`, { mode: 0o755 });
    save({ assets: [], uploads: [] });
    assert.equal(run(['prepare', tag]).status, 0);

    const shaLines = readFileSync(path.join(dir, 'dist', 'release', 'SHA256SUMS'), 'utf8').trim().split('\n');
    assert.equal(shaLines.length, 2);
    assert.ok(shaLines[0].endsWith(`  ${hap}`), 'SHA256SUMS 应将通用主包排在第一位');
    assert.ok(shaLines[1].endsWith(`  ${tablet}`), 'SHA256SUMS 应将平板/2in1 专用包排在第二位');
    assert.ok(hap.toLowerCase() < tablet.toLowerCase(), '主包文件名按字母序须排在平板/2in1 专用包之前');

    const publish = ['prerelease', tag, 'v0.7.2'];
    const first = run(publish);
    assert.equal(first.status, 0, first.stderr);
    const draft = load();
    assert.ok(draft.create.includes('--draft') && draft.create.includes('--prerelease') && draft.create.includes('--latest=false'));
    assert.equal(draft.release.targetCommitish, sha);
    assert.equal(draft.create.at(-1), 'v0.7.2');
    assert.deepEqual(draft.uploads, [[hap, tablet, 'SHA256SUMS']]);
    const summary = draft.body.split('<details>')[0];
    assert.match(summary, /### 问题修复\n\n- 恢复断线重连/);
    assert.equal(summary.match(/新增订阅搜索/g)?.length, 1);
    assert.doesNotMatch(summary, /by @|pull\/1/);

    draft.assets = [{ name: hap, digest: `sha256:${createHash('sha256').update('default').digest('hex')}` }];
    save(draft);
    assert.equal(run(publish).status, 0);
    assert.deepEqual(load().uploads.at(-1), [tablet, 'SHA256SUMS']);
    assert.equal(load().body, draft.body);

    draft.assets[0].digest = 'sha256:mismatch';
    save(draft);
    assert.match(run(publish).stderr, /校验和与本次产物不同/);
    assert.match(run(publish, { GITHUB_SHA: 'b'.repeat(40) }).stderr, /必须是指向/);
    assert.match(run(publish, { BETA_TAG_STATUS: '0' }).stderr, /已打 tag/);
    assert.equal(load().uploads.length, 1);

    assert.match(draft.release.name, /Mahoro/);
    draft.release.name = tag;
    save(draft);
    assert.match(run(publish).stderr, /内核不符/);
    assert.match(run(['prerelease', 'v0.7.3', 'v0.7.2']).stderr, /不接受此版本标签/);
    assert.match(run(['prerelease', 'v0.7.3-beta.99', 'v0.7.2']).stderr, /不接受此版本标签/);
    assert.match(run(['upload', tag]).stderr, /不接受此版本标签/);
    assert.equal(load().uploads.length, 1);

    const stable = '0.7.3';
    writeFileSync(path.join(dist, `ArkClash-${stable}-release-unsigned.hap`), 'stable');
    writeFileSync(path.join(dist, `ArkClash-${stable}-release-tablet-pc-unsigned.hap`), 'stable tablet');
    save({ assets: [], uploads: [] });
    assert.equal(run(['prepare', `v${stable}`]).status, 0);
    const upload = run(['upload', `v${stable}`]);
    assert.equal(upload.status, 0, upload.stderr);
    assert.deepEqual(load().uploads, [[
      `ArkClash-${stable}-ohos-arm64-unsigned.hap`,
      `ArkClash-${stable}-ohos-tablet-2in1-arm64-unsigned.hap`,
      'SHA256SUMS', '--clobber',
    ]]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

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

test('changes.py 改 Rust 内核依赖时只触发 core、build 与 deps', () => {
  for (const file of ['core/rust/Cargo.lock', 'core/rust/Cargo.toml', 'core/rust/arkstore/Cargo.toml',
    'core/rust/ark-api/Cargo.toml', 'core/rust/ark-backup-core/Cargo.toml',
    'core/rust/ark-script/Cargo.toml', 'core/rust/arkclash-core/Cargo.toml', '.gitmodules', 'third_party/mahoro']) {
    assert.deepEqual(runChanges([file]), {
      core: true,
      ui: false,
      build: true,
      website: false,
      deps: true,
    }, file);
  }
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
    '* **toolchain:** 升级 Rust 工具链 ([1234567](https://github.com/VOD-Studio/ArkClash/commit/1234567))',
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
  assert.match(out, /ArkClash-0\.7\.0-ohos-arm64-unsigned\.hap/);
  assert.match(out, /ArkClash-0\.7\.0-ohos-tablet-2in1-arm64-unsigned\.hap/);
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

test('format-release-notes.py 支持预发布 What\'s Changed 与直推提交归类并去重', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'arkclash-pre-notes-'));
  try {
    const commitsPath = path.join(dir, 'commits.tsv');
    writeFileSync(
      commitsPath,
      [
        '7707327\tfeat(ui): 支持手机计算任务保活并默认开启',
        '90b4f82\tfeat(ui): 在流量统计中显示域名归属',
        'b01a593\tci(release): 规范鸿蒙跨平台发布包命名',
        '5e803a0\tchore(geodata): 更新内置 Geo 数据',
        'f2c29df\tfix(ui): 在局域网共享中提示混合端口占用',
        'aafb0a5\tperf(core): 降低连接建立观测开销',
        '1111111\tfix(toolchain): 仅内部工具链修复',
      ].join('\n') + '\n',
      'utf8'
    );
    const raw = [
      "## What's Changed",
      '* feat(ui): 在流量统计中显示域名归属 by @xfy in https://github.com/VOD-Studio/ArkClash/pull/185',
      '* fix(vpn): 冷启动不再凭历史意图自动连接 by @mizuki in https://github.com/VOD-Studio/ArkClash/pull/186',
      '* docs(site): 同步使用指南 by @xfy in https://github.com/VOD-Studio/ArkClash/pull/187',
      '',
      '**Full Changelog**: https://github.com/VOD-Studio/ArkClash/compare/v0.7.2...v0.7.3-beta.1',
    ].join('\n');

    const out = runFormatNotes(
      ['--tag', 'v0.7.3-beta.1', '--repo', 'VOD-Studio/ArkClash', '--commits-file', commitsPath],
      raw
    );
    const top = out.split('<details>')[0];

    assert.match(top, /### 新增功能\n\n- 在流量统计中显示域名归属\n- 支持手机计算任务保活并默认开启/);
    assert.match(top, /### 体验优化\n\n- 降低连接建立观测开销/);
    assert.match(top, /### 问题修复\n\n- 冷启动不再凭历史意图自动连接\n- 在局域网共享中提示混合端口占用/);
    assert.equal(top.match(/在流量统计中显示域名归属/g)?.length, 1);
    assert.doesNotMatch(top, /by @|pull\/185|同步使用指南|规范鸿蒙跨平台发布包命名|更新内置 Geo 数据|仅内部工具链修复/);
    assert.match(out, /### 提交记录\n\n- `7707327` feat\(ui\): 支持手机计算任务保活并默认开启/);
    assert.match(out, /ArkClash-0\.7\.3-beta\.1-ohos-arm64-unsigned\.hap/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('notify-telegram.py 裁掉折叠技术明细、转义 HTML 并支持话题群与预发布开关', () => {
  const runNotify = (args, env) =>
    execFileSync('python3', [NOTIFY_TG_PY, ...args], {
      cwd: ROOT,
      encoding: 'utf8',
      env: { ...process.env, ...env },
    });

  const body = [
    '<!-- arkclash-release-notes -->',
    '### 新增功能',
    '',
    '- 支持 `v0.7` 主题与 **3 档**光感 <script>x&y</script>',
    '- 查看 [说明](https://example.com/notes?a=1&b=2)',
    '',
    '<details>',
    '<summary>完整技术变更与校验方式</summary>',
    '',
    '- **ci:** 内部脚本变更',
    '</details>',
  ].join('\n');

  const dry = JSON.parse(
    runNotify(['--dry-run'], {
      TELEGRAM_CHAT_ID: '-1001234567890',
      TELEGRAM_TOPIC_ID: '42',
      RELEASE_TAG: 'v0.7.0',
      RELEASE_URL: 'https://github.com/VOD-Studio/ArkClash/releases/tag/v0.7.0',
      RELEASE_BODY: body,
      RELEASE_PRERELEASE: 'false',
    })
  );
  assert.equal(dry.chat_id, '-1001234567890');
  assert.equal(dry.message_thread_id, 42);
  assert.equal(dry.parse_mode, 'HTML');
  assert.equal(dry.link_preview_options?.is_disabled, true);
  assert.equal(dry.reply_markup?.inline_keyboard?.[0]?.[0]?.url, 'https://github.com/VOD-Studio/ArkClash/releases/tag/v0.7.0');
  assert.match(dry.text, /^<b>ArkClash v0\.7\.0 正式发布<\/b>/);
  assert.match(dry.text, /<b>新增功能<\/b>/);
  assert.match(dry.text, /<code>v0\.7<\/code>/);
  assert.match(dry.text, /<b>3 档<\/b>/);
  assert.match(dry.text, /&lt;script&gt;x&amp;y&lt;\/script&gt;/);
  assert.match(dry.text, /<a href="https:\/\/example\.com\/notes\?a=1&amp;b=2">说明<\/a>/);
  assert.doesNotMatch(dry.text, /内部脚本变更|arkclash-release-notes|<details>/);

  // 未配置凭证时安全跳过（退出码 0），不拖垮未配置的 fork。
  const skippedNoSecret = runNotify([], {
    TELEGRAM_BOT_TOKEN: '',
    TELEGRAM_CHAT_ID: '',
    RELEASE_TAG: 'v0.7.0',
    RELEASE_PRERELEASE: 'false',
  });
  assert.match(skippedNoSecret, /跳过 Telegram 通知/);

  // 关闭预发布通知时跳过 prerelease。
  const skippedPre = runNotify([], {
    TELEGRAM_BOT_TOKEN: 'dummy',
    TELEGRAM_CHAT_ID: '-1001',
    TELEGRAM_NOTIFY_PRERELEASE: 'false',
    RELEASE_TAG: 'v0.7.0-beta.1',
    RELEASE_PRERELEASE: 'true',
  });
  assert.match(skippedPre, /跳过 v0\.7\.0-beta\.1/);

  // 超长正文按整行安全截断，不超过 Telegram 4096 上限。
  const hugeBody = Array.from({ length: 200 }, (_, i) => `- 第 ${i} 条更新说明，包含足够长的内容用于验证截断边界`).join('\n');
  const truncated = JSON.parse(
    runNotify(['--dry-run'], {
      TELEGRAM_CHAT_ID: '-1001',
      TELEGRAM_TOPIC_ID: '',
      RELEASE_TAG: 'v0.7.0-beta.2',
      RELEASE_URL: 'https://github.com/VOD-Studio/ArkClash/releases/tag/v0.7.0-beta.2',
      RELEASE_BODY: hugeBody,
      RELEASE_PRERELEASE: 'true',
    })
  );
  assert.equal('message_thread_id' in truncated, false);
  assert.match(truncated.text, /^<b>ArkClash v0\.7\.0-beta\.2 预发布<\/b>/);
  assert.match(truncated.text, /完整更新日志请查看发布页/);
  assert.ok(truncated.text.length <= 4096);

  // changes.py 将 notify-telegram.py 归为非构建脚本，不触发 HAP 重编。
  assert.deepEqual(runChanges(['scripts/ci/notify-telegram.py', '.github/workflows/release.yml']), {
    core: false,
    ui: false,
    build: false,
    website: false,
    deps: false,
  });
});

test('gen-about-data.mjs 离线时保留已有 GitHub 账号与反馈统计，--strict 模式在拉取失败时报错', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'arkclash-about-'));
  try {
    const seed = {
      generatedAt: '2026-12-05',
      totalCommits: 10,
      totalIssues: 98,
      milestones: [],
      code: [{ name: 'mizuki', count: 10, color: '#F59E0B', firstAt: '2026-11-07', login: 'xunrua' }],
      issues: [{ name: 'xunrua', count: 80, color: '#F59E0B', login: 'xunrua', firstAt: '2026-11-07' }],
    };
    writeFileSync(path.join(dir, 'contributors.json'), JSON.stringify(seed, null, 2) + '\n', 'utf8');

    // 快速检查不检出子模块，用纯路径依赖让 Cargo 在离线环境中解析真实依赖图。
    const script = path.join(dir, 'scripts/tools/gen-about-data.mjs');
    mkdirSync(path.dirname(script), { recursive: true });
    writeFileSync(script, readFileSync(GEN_ABOUT_DATA_MJS));
    const crate = (location, name, license, dependencies = '') => {
      const root = path.join(dir, location);
      mkdirSync(path.join(root, 'src'), { recursive: true });
      writeFileSync(path.join(root, 'src/lib.rs'), '');
      writeFileSync(path.join(root, 'Cargo.toml'), `[package]
name = "${name}"
version = "1.0.0"
edition = "2021"
license = "${license}"
${dependencies}`);
    };
    crate('core/rust', 'arkclash-core', 'GPL-3.0-only', `[dependencies]
mahoro-core = { path = "../../mahoro-core" }
tokio = { path = "../../tokio" }
[dev-dependencies]
test-tool = { path = "../../test-tool" }
`);
    crate('mahoro-core', 'mahoro-core', 'GPL-3.0-only', `[dependencies]
tcpip = { path = "../tcpip" }
`);
    crate('tcpip', 'tcpip', 'MIT');
    crate('tokio', 'tokio', 'MIT');
    crate('test-tool', 'test-tool', 'MIT');
    execFileSync('cargo', ['generate-lockfile', '--offline'], { cwd: path.join(dir, 'core/rust') });
    writeFileSync(path.join(dir, 'oh-package.json5'), JSON.stringify({
      modelVersion: '6.0.0', dependencies: { '@example/ui': '^1.2.3' },
    }));
    mkdirSync(path.join(dir, 'oh_modules/@example/ui'), { recursive: true });
    writeFileSync(path.join(dir, 'oh_modules/@example/ui/oh-package.json5'), JSON.stringify({ license: 'ISC' }));
    mkdirSync(path.join(dir, 'entry/oh_modules/@module/image'), { recursive: true });
    writeFileSync(path.join(dir, 'entry/oh-package.json5'), JSON.stringify({
      name: 'entry', version: '1.0.0',
      dependencies: { '@module/image': '2.0.0', codec: '~3.4.5', '@example/ui': '^1.2.3', native: 'file:./types' },
      devDependencies: { harness: '1.0.0' }
    }));
    const image = path.join(dir, 'entry/oh_modules/@module/image/oh-package.json5');
    writeFileSync(image, JSON.stringify({ license: 'Apache-2.0' }));
    mkdirSync(path.join(dir, 'oh_modules/codec'));
    writeFileSync(path.join(dir, 'oh_modules/codec/oh-package.json5'), JSON.stringify({ license: 'BSD-3-Clause' }));
    // 与宿主检出深度、提交作者及 gh 登录状态无关；保留 Cargo 实际解析的依赖图。
    writeFileSync(path.join(dir, 'git'), `#!/bin/sh
case "$1" in
  rev-parse) echo "\${SHALLOW:-false}" ;;
  shortlog) printf '  3 mizuki\\n  2 robot[bot]\\n  1 new-author\\n' ;;
  log) printf 'mizuki\\t2026-09-01\\nnew-author\\t2026-12-01\\nmizuki\\t2026-12-02\\n' ;;
  *) exit 1 ;;
esac
`, { mode: 0o755 });
    writeFileSync(path.join(dir, 'gh'), `#!/bin/sh
case "$*" in
  */commits*) test "$ONLINE" != no || exit 1
    echo '[[{"commit":{"author":{"name":"new-author"}},"author":{"login":"online"}}]]' ;;
  */issues*) test "$ONLINE" = yes || exit 1
    echo '[[{"user":{"login":"reporter"},"created_at":"2026-12-02"}],[{"pull_request":{}},{"user":{"login":"reporter"},"created_at":"2026-10-01"}]]' ;;
  *) exit 1 ;;
esac
`, { mode: 0o755 });
    const offlineEnv = {
      PATH: `${dir}:${process.env.PATH}`, HOME: process.env.HOME, ONLINE: 'no', CARGO_NET_OFFLINE: 'true',
    };
    const offline = spawnSync(process.execPath, [script, '--out-dir', dir], {
      cwd: ROOT,
      encoding: 'utf8',
      env: offlineEnv,
    });
    assert.equal(offline.status, 0, offline.stderr);
    const merged = JSON.parse(readFileSync(path.join(dir, 'contributors.json'), 'utf8'));
    assert.equal(merged.totalCommits, 4);
    assert.equal(merged.code.find(entry => entry.name === 'mizuki').firstAt, '2026-09-01');
    assert.equal(merged.totalIssues, 98);
    assert.deepEqual(merged.issues, seed.issues);
    assert.equal(merged.code.find((entry) => entry.name === 'mizuki')?.login, 'xunrua');

    const oss = JSON.parse(readFileSync(path.join(dir, 'oss-licenses.json'), 'utf8'));
    assert.deepEqual(oss.map(item => [item.name, item.license]).sort(), [
      ['@example/ui', 'ISC'],
      ['@module/image', 'Apache-2.0'],
      ['CodeMirror 6', 'MIT'],
      ['Mahoro', 'GPL-3.0-only'],
      ['codec', 'BSD-3-Clause'],
      ['quickjs-ng', 'MIT'],
      ['tcpip', 'MIT'],
      ['tokio', 'MIT'],
    ]);

    const strict = env => spawnSync(process.execPath, [script, '--strict', '--out-dir', dir], {
      cwd: dir, encoding: 'utf8', env: { ...offlineEnv, ONLINE: 'yes', ...env },
    });
    for (const [env, reason] of [[{ SHALLOW: 'true' }, /浅克隆/], [{ ONLINE: 'no' }, /拉取 GitHub commits/],
      [{ ONLINE: 'commits' }, /拉取 GitHub issues/]]) {
      const refused = strict(env);
      assert.equal(refused.status, 1);
      assert.match(refused.stderr, reason);
      assert.deepEqual(JSON.parse(readFileSync(path.join(dir, 'contributors.json'))), merged);
    }
    const refreshed = strict({});
    assert.equal(refreshed.status, 0, refreshed.stderr);
    const fresh = JSON.parse(readFileSync(path.join(dir, 'contributors.json')));
    assert.equal(fresh.code.find(entry => entry.name === 'new-author').login, 'online');
    assert.equal(fresh.totalIssues, 2);
    assert.deepEqual(fresh.issues.map(entry => [entry.login, entry.count, entry.firstAt]), [['reporter', 2, '2026-10-01']]);
    rmSync(image);
    const missingModule = strict({});
    assert.equal(missingModule.status, 1);
    assert.match(missingModule.stderr, /缺少许可证信息.*@module\/image/);
    assert.deepEqual(JSON.parse(readFileSync(path.join(dir, 'oss-licenses.json'))), oss);
    rmSync(path.join(dir, 'oh_modules/@example/ui/oh-package.json5'));
    const missing = strict({});
    assert.equal(missing.status, 1);
    assert.match(missing.stderr, /缺少许可证信息.*@example\/ui/);
    assert.deepEqual(JSON.parse(readFileSync(path.join(dir, 'oss-licenses.json'))), oss);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('override-release-version.py 精确改写发版 PR 文件与标题正文并保留历史版本段', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'arkclash-ver-'));
  try {
    mkdirSync(path.join(dir, 'AppScope'), { recursive: true });
    writeFileSync(path.join(dir, '.release-please-manifest.json'), '{\n  ".": "0.8.0"\n}\n', 'utf8');
    writeFileSync(
      path.join(dir, 'AppScope/app.json5'),
      '{\n  "app": {\n    "versionName": "0.8.0", // x-release-please-version\n  }\n}\n',
      'utf8'
    );
    writeFileSync(
      path.join(dir, 'CHANGELOG.md'),
      [
        '# Changelog',
        '',
        '## [0.8.0](https://github.com/VOD-Studio/ArkClash/compare/v0.7.0...v0.8.0) (2026-12-10)',
        '',
        '### 新增功能',
        '',
        '* 示例改动',
        '',
        '## [0.7.0](https://github.com/VOD-Studio/ArkClash/compare/v0.6.9...v0.7.0) (2026-12-08)',
        '',
      ].join('\n'),
      'utf8'
    );
    const bodyIn = path.join(dir, 'body-in.md');
    const bodyOut = path.join(dir, 'body-out.md');
    const metaOut = path.join(dir, 'meta.json');
    writeFileSync(
      bodyIn,
      ':robot: I have created a release *beep* *boop*\n---\n\n\n## [0.8.0](https://github.com/VOD-Studio/ArkClash/compare/v0.7.0...v0.8.0) (2026-12-10)\n\n* 示例改动\n',
      'utf8'
    );

    execFileSync(
      'python3',
      [
        OVERRIDE_VER_PY,
        '--version',
        'v0.7.1',
        '--root',
        dir,
        '--pr-title',
        'chore(main): release 0.8.0',
        '--pr-body-in',
        bodyIn,
        '--pr-body-out',
        bodyOut,
        '--meta-out',
        metaOut,
      ],
      { cwd: ROOT, encoding: 'utf8' }
    );

    const meta = JSON.parse(readFileSync(metaOut, 'utf8'));
    assert.deepEqual(meta, {
      oldVersion: '0.8.0',
      newVersion: '0.7.1',
      changed: true,
      prTitle: 'chore(main): release 0.7.1',
    });
    assert.deepEqual(JSON.parse(readFileSync(path.join(dir, '.release-please-manifest.json'), 'utf8')), { '.': '0.7.1' });
    assert.match(readFileSync(path.join(dir, 'AppScope/app.json5'), 'utf8'), /"versionName": "0\.7\.1", \/\/ x-release-please-version/);
    const changelog = readFileSync(path.join(dir, 'CHANGELOG.md'), 'utf8');
    assert.match(changelog, /## \[0\.7\.1\]\(https:\/\/github\.com\/VOD-Studio\/ArkClash\/compare\/v0\.7\.0\.\.\.v0\.7\.1\) \(2026-12-10\)/);
    assert.match(changelog, /## \[0\.7\.0\]\(https:\/\/github\.com\/VOD-Studio\/ArkClash\/compare\/v0\.6\.9\.\.\.v0\.7\.0\)/);
    assert.match(readFileSync(bodyOut, 'utf8'), /## \[0\.7\.1\]\(.*compare\/v0\.7\.0\.\.\.v0\.7\.1\)/);

    // 同版本再次执行应为 no-op（changed=false）。
    execFileSync('python3', [OVERRIDE_VER_PY, '--version', '0.7.1', '--root', dir, '--meta-out', metaOut], {
      cwd: ROOT,
      encoding: 'utf8',
    });
    assert.equal(JSON.parse(readFileSync(metaOut, 'utf8')).changed, false);

    // 非法版本号应被拒绝。
    assert.throws(
      () => execFileSync('python3', [OVERRIDE_VER_PY, '--version', 'bad version', '--root', dir], {
        cwd: ROOT,
        encoding: 'utf8',
        stdio: 'pipe',
      }),
      /版本号不合法/
    );

    // changes.py 将 override-release-version.py 归为轻量 CI 脚本，不触发 HAP 重编。
    assert.deepEqual(runChanges(['scripts/ci/override-release-version.py']), {
      core: false,
      ui: false,
      build: false,
      website: false,
      deps: false,
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

function sandbox(t) {
  const dir = mkdtempSync(path.join(tmpdir(), 'arkclash-ci-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const run = (command, args, env = {}) => spawnSync(command, args, {
    cwd: dir, encoding: 'utf8', timeout: 5000,
    env: { HOME: dir, RUNNER_TEMP: dir, PATH: `${dir}:${process.env.PATH}`, ...env },
  });
  return { dir, run };
}

function writeArchive(file, entries) {
  execFileSync('python3', ['-c', `
import json, sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w') as archive:
    for name, data in json.load(sys.stdin).items():
        archive.writestr(name, data)
`, file], { input: JSON.stringify(entries) });
}

test('分卷工具链校验后保留两套 SDK 的 previewer，损坏卷不能进入缓存', t => {
  const { dir, run } = sandbox(t);
  const assets = path.join(dir, 'assets');
  mkdirSync(assets);
  writeFileSync(path.join(dir, 'gh'), `#!/bin/sh
while [ "$1" != "-D" ]; do shift || exit 1; done
cp assets/* "$2/"
`, { mode: 0o755 });
  const archive = path.join(dir, 'tools.zip');
  writeArchive(archive, {
    'release/clt/sdk/default/openharmony/previewer/module': 'ohos',
    'release/clt/sdk/default/hms/previewer/module': 'hms',
    'release/clt/bin/hvigorw': '#!/bin/sh\nprintf ready',
    'release/clt/emulator/data': 'extra',
  });
  const data = readFileSync(archive);
  const digest = createHash('sha256').update(data).digest('hex');
  writeFileSync(path.join(assets, 'SHA256'), `${digest}  example.zip\n`);
  const part = path.join(assets, 'commandline-tools-linux-x64-test.zip.part-');
  writeFileSync(`${part}ab`, data.subarray(57));
  writeFileSync(`${part}aa`, data.subarray(0, 57));
  const extract = dest => run('bash', [path.join(ROOT, 'scripts/ci/fetch-harmonyos-tools.sh'), 'fixture/clt', 'test', dest],
    { LC_ALL: 'C.UTF-8' });
  const good = extract('tools');
  assert.equal(good.status, 0, good.stderr);
  const home = path.resolve(dir, good.stdout.trim());
  for (const [sdk, module] of [['openharmony', 'ohos'], ['hms', 'hms']]) {
    const file = path.join(home, `sdk/default/${sdk}/previewer/module`);
    assert.ok(existsSync(file), `${sdk} 的 previewer 必须随 SDK 一起交付`);
    assert.equal(readFileSync(file, 'utf8'), module);
  }
  assert.equal(run(path.join(home, 'bin/hvigorw'), []).stdout, 'ready');
  writeFileSync(`${part}aa`, data.subarray(0, 56));
  const bad = extract('damaged');
  assert.equal(bad.status, 1);
  assert.match(bad.stderr, new RegExp(`校验失败.*${digest}.*[a-f0-9]{64}`));
  assert.ok(!existsSync(path.join(dir, 'damaged')));
});

function lintSandbox(t) {
  const fixture = sandbox(t);
  mkdirSync(path.join(fixture.dir, 'scripts'));
  for (const file of ['env.sh', 'lint.sh']) {
    writeFileSync(path.join(fixture.dir, 'scripts', file), readFileSync(path.join(ROOT, 'scripts', file)));
  }
  return fixture;
}

test('脚本检查拒绝裸变量紧跟中文，后续检查成功不能抹去前面的错误', t => {
  const { dir, run } = lintSandbox(t);
  mkdirSync(path.join(dir, '.github'));
  writeFileSync(path.join(dir, 'Makefile'), '');
  writeFileSync(path.join(dir, 'shellcheck'), '#!/bin/sh\nexit "$CHECK_STATUS"\n', { mode: 0o755 });
  const check = (input, status = '0') => {
    writeFileSync(path.join(dir, '.github', 'fixture.yml'), `run: echo "${input}"\n`);
    return run('bash', ['scripts/lint.sh', 'shell'], { DEVECO_HOME: dir, CHECK_STATUS: status });
  };
  for (const suffix of ['。', '，错误', '（无效）', '失败']) {
    assert.equal(check('${RUN_URL}' + suffix).status, 0);
    const invalid = check('$RUN_URL' + suffix);
    assert.equal(invalid.status, 1);
    assert.match(invalid.stderr, /fixture\.yml/);
  }
  assert.equal(check('${RUN_URL}。', '2').status, 1);
});

test('ArkTS 门禁既拒绝被启动脚本吞掉的错误位，也保留工具执行失败，只放行警告和建议', t => {
  const { dir, run } = lintSandbox(t);
  writeFileSync(path.join(dir, 'codelinter'), `#!/bin/sh
printf '%s\\n' "$REPORT"
exit "$RESULT"
`, { mode: 0o755 });
  const summary = errors => `-Defects: ${errors + 3}; Errors: ${errors}; Warns: 2; Suggestions: 1;`;
  const lint = (report, result = 0) => {
    const check = run('bash', ['scripts/lint.sh', 'arkts'], {
      HARMONYOS_TOOLS_HOME: dir, REPORT: report, RESULT: String(result)
    });
    assert.ok(check.stdout.includes(report), check.stderr);
    return check.status;
  };
  assert.equal(lint(summary(0)), 0);
  for (const count of [1, 10, 101]) assert.equal(lint(summary(count)), 1);
  for (const status of [1, 4, 127]) assert.equal(lint(summary(0), status), 1);
  const clean = 'No defects found in your code.';
  const interrupted = 'Some error occurred during linting. This may cause incomplete report results.';
  assert.equal(lint(clean), 0);
  for (const end of [clean, summary(0)]) assert.equal(lint(`${interrupted}\n${end}`), 1);
});

test('机器人分支只清理等待批准的重复运行，派发失败保留原运行', t => {
  const { dir, run } = sandbox(t);
  const deleted = path.join(dir, 'deleted');
  writeFileSync(path.join(dir, 'gh'), `#!/bin/sh
case "$1 $2" in
  'workflow run') exit "$DISPATCH_EXIT" ;;
  'run list')
    case "$*" in
      *'--branch bot/test'*'--event pull_request'*'--status action_required'*) printf '21\\n23\\n' ;;
      *) printf '21\\n22\\n23\\n' ;;
    esac ;;
  'api -X') test "$3" = DELETE && echo "$4" >> deleted ;;
  *) exit 2 ;;
esac
`, { mode: 0o755 });
  const dispatch = status => run('bash', ['-c', 'sleep() { :; }; source "$1" example/repo bot/test', 'fixture',
    path.join(ROOT, 'scripts/ci/dispatch-bot-ci.sh')], { DISPATCH_EXIT: status });
  assert.notEqual(dispatch('1').status, 0);
  assert.ok(!existsSync(deleted));
  const good = dispatch('0');
  assert.equal(good.status, 0, good.stderr);
  assert.deepEqual(readFileSync(deleted, 'utf8').trim().split('\n'), [
    'repos/example/repo/actions/runs/21', 'repos/example/repo/actions/runs/23',
  ]);
});

test('HAP 验包拒绝缺失贡献或许可数据，平板包不能带手机专用权限', t => {
  const { dir, run } = sandbox(t);
  const hap = path.join(dir, 'fixture.hap');
  const resources = ['contributors.json', 'oss-licenses.json', 'licenses/quickjs.txt', 'geo/geoip.metadb.zip',
    'geo/geosite.dat.zip', 'geo/GeoIP.dat.zip', 'geo/ASN.mmdb.zip', 'geo/VERSION', 'script-editor/index.html',
    'script-editor/style.css', 'script-editor/editor.js', 'script-editor/third-party.txt'];
  const libs = ['libclash', 'libarkclash', 'libarkstore', 'libarkstore_impl', 'libc++_shared'];
  const check = (omit, permission) => {
    const files = { 'ets/modules.abc': 'abc', 'module.json': JSON.stringify({ module: {
      deviceTypes: ['tablet', '2in1'],
      abilities: [{ name: 'EntryAbility', backgroundModes: ['taskKeeping', 'dataTransfer', 'audioPlayback', 'location'] }],
      requestPermissions: permission ? [{ name: permission }] : [],
    } }) };
    for (const resource of resources) {
      if (resource !== omit) files[`resources/rawfile/${resource}`] = '{}';
    }
    for (const lib of libs) files[`libs/arm64-v8a/${lib}.so`] = lib;
    writeArchive(hap, files);
    return run('python3', [path.join(ROOT, 'scripts/ci/check-hap.py'), hap, '--variant', 'tablet-pc']);
  };
  const valid = check();
  assert.equal(valid.status, 0, valid.stderr);
  for (const name of ['contributors.json', 'oss-licenses.json']) {
    const missing = check(name);
    assert.equal(missing.status, 1);
    assert.ok(missing.stderr.includes(`resources/rawfile/${name}`));
  }
  for (const permission of ['ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM', 'ohos.permission.USE_FRAUD_APP_PICKER']) {
    const invalid = check(undefined, permission);
    assert.equal(invalid.status, 1);
    assert.ok(invalid.stderr.includes(permission));
  }
});

test('build-hap 引用的客户端宿主单测名称均存在于 scripts/tests', () => {
  const action = readFileSync(path.join(ROOT, '.github/actions/build-hap/action.yml'), 'utf8');
  const matches = [...action.matchAll(/make test TESTS="([^"$]+)"/g)];
  assert.ok(matches.length > 0, 'build-hap 应包含静态宿主单测列表');
  for (const match of matches) {
    for (const suite of match[1].trim().split(/\s+/)) {
      const target = path.join(ROOT, 'scripts/tests', `${suite}.test.mjs`);
      assert.equal(existsSync(target), true, `build-hap 引用的宿主用例不存在：${suite}`);
    }
  }
});
