#!/usr/bin/env node
// 生成关于页所需的真实贡献者与开源组件清单，写入 rawfile 供离线秒开展示。
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const RAWFILE_DIR = path.join(ROOT, 'entry', 'src', 'main', 'resources', 'rawfile');

const AVATAR_COLORS = [
  '#0A59F7', '#2563EB', '#0EA5E9', '#14B8A6', '#16A34A',
  '#F59E0B', '#E8701F', '#EC4899', '#8B5CF6', '#6366F1'
];

function colorFor(name) {
  let hash = 0;
  for (let i = 0; i < name.length; i++) {
    hash = (hash * 31 + name.charCodeAt(i)) >>> 0;
  }
  return AVATAR_COLORS[hash % AVATAR_COLORS.length];
}

// 提交者名字对应的 GitHub 账号：取最近的提交里 author.name → author.login。查不到就留空，应用里用首字母头像。
function collectCommitLogins() {
  const map = new Map();
  try {
    const raw = execFileSync(
      'gh',
      ['api', '--paginate', '--slurp', 'repos/VOD-Studio/ArkClash/commits?per_page=100'],
      { cwd: ROOT, encoding: 'utf8', timeout: 30000, maxBuffer: 32 * 1024 * 1024 }
    );
    const pages = JSON.parse(raw);
    for (const item of Array.isArray(pages) ? pages.flat() : []) {
      const name = item.commit?.author?.name;
      const login = item.author?.login;
      if (name && login && !map.has(name)) { map.set(name, login); }
    }
  } catch {
    // 没有网络或没登录 gh 时不影响其余数据
  }
  return map;
}

// 每位提交者第一次提交的日期（YYYY-MM-DD）。
function collectFirstCommitDates() {
  const raw = execFileSync('git', ['log', '--reverse', '--format=%an%x09%as', 'HEAD'], { cwd: ROOT, encoding: 'utf8' });
  const first = new Map();
  for (const line of raw.split('\n')) {
    const [name, date] = line.split('\t');
    if (name && date && !first.has(name)) { first.set(name, date); }
  }
  return first;
}

function collectCodeContributors() {
  const raw = execFileSync('git', ['shortlog', '-sn', 'HEAD'], { cwd: ROOT, encoding: 'utf8' });
  const logins = collectCommitLogins();
  const firstDates = collectFirstCommitDates();
  const list = [];
  let totalCommits = 0;
  for (const line of raw.split('\n')) {
    const match = /^\s*(\d+)\s+(.+)$/.exec(line);
    if (!match) { continue; }
    const count = Number(match[1]);
    const name = match[2].trim();
    if (!name || name.toLowerCase().includes('[bot]') || name.toLowerCase().includes('release-please')) {
      continue;
    }
    totalCommits += count;
    const entry = { name, count, color: colorFor(name), firstAt: firstDates.get(name) ?? '' };
    const login = logins.get(name);
    if (login) { entry.login = login; }
    list.push(entry);
  }
  // 同一个账号只认提交最多的那位：邮箱绑定到同一账号的几个名字里，其余的账号不可信，留空用首字母头像。
  const owner = new Map();
  for (const entry of list) {
    if (entry.login && (!owner.has(entry.login) || owner.get(entry.login).count < entry.count)) { owner.set(entry.login, entry); }
  }
  for (const entry of list) {
    if (entry.login && owner.get(entry.login) !== entry) { delete entry.login; }
  }
  return { code: list, totalCommits };
}

function collectIssueContributors() {
  try {
    const raw = execFileSync(
      'gh',
      ['api', '--paginate', '--slurp', 'repos/VOD-Studio/ArkClash/issues?state=all&per_page=100'],
      { cwd: ROOT, encoding: 'utf8', timeout: 20000, maxBuffer: 16 * 1024 * 1024 }
    );
    const pages = JSON.parse(raw);
    const items = Array.isArray(pages) ? pages.flat() : [];
    const counts = new Map();
    const firstSeen = new Map();
    let totalIssues = 0;
    for (const item of items) {
      if (item.pull_request) { continue; }
      totalIssues++;
      const login = item.user?.login;
      if (!login || login.toLowerCase().includes('[bot]')) { continue; }
      counts.set(login, (counts.get(login) ?? 0) + 1);
      const day = String(item.created_at ?? '').slice(0, 10);
      if (day && (!firstSeen.has(login) || day < firstSeen.get(login))) { firstSeen.set(login, day); }
    }
    const issues = Array.from(counts.entries())
      .map(([name, count]) => ({ name, count, color: colorFor(name), login: name, firstAt: firstSeen.get(name) ?? '' }))
      .sort((a, b) => b.count - a.count || a.name.localeCompare(b.name));
    return { issues, totalIssues };
  } catch {
    return { issues: [], totalIssues: 0 };
  }
}

function collectOssComponents() {
  const items = [
    { name: 'mihomo (Clash Meta)', license: 'GPL-3.0', url: 'https://github.com/MetaCubeX/mihomo' },
    { name: 'gVisor', license: 'Apache-2.0', url: 'https://github.com/google/gvisor' },
    { name: 'quickjs-ng', license: 'MIT', url: 'https://github.com/quickjs-ng/quickjs' },
    { name: 'CodeMirror 6', license: 'MIT', url: 'https://codemirror.net' }
  ];
  const seen = new Set(items.map(i => i.name.toLowerCase()));
  const goModPath = path.join(ROOT, 'core', 'go.mod');
  if (fs.existsSync(goModPath)) {
    const text = fs.readFileSync(goModPath, 'utf8');
    let inRequire = false;
    for (const rawLine of text.split('\n')) {
      const line = rawLine.trim();
      if (line.startsWith('require (')) { inRequire = true; continue; }
      if (inRequire && line === ')') { inRequire = false; continue; }
      if (!inRequire || line === '' || line.startsWith('//') || line.includes('// indirect')) { continue; }
      const parts = line.split(/\s+/);
      if (parts.length < 2) { continue; }
      const mod = parts[0];
      if (seen.has(mod.toLowerCase())) { continue; }
      seen.add(mod.toLowerCase());
      items.push({ name: mod, license: parts[1], url: `https://${mod}` });
    }
  }
  const ohPkgPath = path.join(ROOT, 'oh-package.json5');
  if (fs.existsSync(ohPkgPath)) {
    const text = fs.readFileSync(ohPkgPath, 'utf8');
    for (const match of text.matchAll(/"(@[^"]+|[^"]+)":\s*"([\^~]?\d[^"]*)"/g)) {
      const pkg = match[1];
      if (pkg === 'modelVersion' || seen.has(pkg.toLowerCase())) { continue; }
      seen.add(pkg.toLowerCase());
      items.push({ name: pkg, license: match[2], url: '' });
    }
  }
  return items;
}

fs.mkdirSync(RAWFILE_DIR, { recursive: true });
const { code, totalCommits } = collectCodeContributors();
const { issues, totalIssues } = collectIssueContributors();
const contributorsPayload = {
  generatedAt: new Date().toISOString().slice(0, 10),
  totalCommits,
  totalIssues,
  milestones: [
    { progress: 0.0, label: '首个原型 · 原生鸿蒙起步' },
    { progress: 0.25, label: 'TUN 内核与多配置管理' },
    { progress: 0.5, label: '访问控制与实况窗保活' },
    { progress: 0.75, label: '实时连接、DNS 与诊断体系' },
    { progress: 0.9, label: '工具 v3 全面重构' }
  ],
  code,
  issues
};
fs.writeFileSync(
  path.join(RAWFILE_DIR, 'contributors.json'),
  JSON.stringify(contributorsPayload, null, 2) + '\n',
  'utf8'
);

const ossPayload = collectOssComponents();
fs.writeFileSync(
  path.join(RAWFILE_DIR, 'oss-licenses.json'),
  JSON.stringify(ossPayload, null, 2) + '\n',
  'utf8'
);

console.log(`Generated contributors.json (code=${code.length}, issues=${issues.length}, commits=${totalCommits}, issuesTotal=${totalIssues}) and oss-licenses.json (${ossPayload.length} items)`);
