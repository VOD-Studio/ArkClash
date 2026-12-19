import BuildProfile from 'BuildProfile';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';

export interface ContributorEntry {
  name: string;
  count: number;
  color: string;
  // GitHub 账号，用来取头像；查不到时没有这个字段，界面用首字母头像。
  login?: string;
  // 第一次提交或反馈的日期（YYYY-MM-DD），回顾动画按它排登场顺序。
  firstAt?: string;
}

export interface ContributorTotals {
  commits: number;
  issues: number;
}

/** 同一个人在代码和反馈两份名单里只算一位（按 GitHub 账号合并）。 */
export interface ContributorPerson {
  key: string;
  name: string;
  login: string;
  codeCount: number;
  issueCount: number;
  firstAt: string;
  color: string;
}

export interface ContributorMilestone {
  progress: number;
  label: string;
}

export interface ContributorsBundle {
  generatedAt: string;
  totalCommits: number;
  totalIssues: number;
  milestones: ContributorMilestone[];
  code: ContributorEntry[];
  issues: ContributorEntry[];
}

export interface OssComponentEntry {
  name: string;
  license: string;
  url: string;
}

const FALLBACK_CONTRIBUTORS: ContributorsBundle = {
  generatedAt: '',
  totalCommits: 0,
  totalIssues: 0,
  milestones: [
    { progress: 0.0, label: '首个原型 · 原生鸿蒙起步' },
    { progress: 0.5, label: '核心功能持续完善' },
    { progress: 0.9, label: '工具 v3 全面重构' }
  ],
  code: [],
  issues: []
};

let cachedContributors: ContributorsBundle | undefined = undefined;
let cachedOss: OssComponentEntry[] | undefined = undefined;

export function contributorInitial(name: string): string {
  const clean = name.trim();
  return clean !== '' ? clean.slice(0, 1).toUpperCase() : '?';
}

function personKey(entry: ContributorEntry): string {
  const login = entry.login ?? '';
  return login !== '' ? `login:${login.toLowerCase()}` : `name:${entry.name.toLowerCase()}`;
}

function earlierDate(a: string, b: string): string {
  if (a === '') {
    return b;
  }
  if (b === '') {
    return a;
  }
  return a <= b ? a : b;
}

/** 合并两份名单：先出现的按首次日期排，没有日期的排最后，同日按贡献量从大到小。 */
export function buildContributorPeople(bundle: ContributorsBundle): ContributorPerson[] {
  const byKey = new Map<string, ContributorPerson>();
  const order: ContributorPerson[] = [];
  const add = (entry: ContributorEntry, isCode: boolean): void => {
    const key = personKey(entry);
    let person = byKey.get(key);
    if (person === undefined) {
      person = {
        key: key,
        name: entry.name,
        login: entry.login ?? '',
        codeCount: 0,
        issueCount: 0,
        firstAt: '',
        color: entry.color
      };
      byKey.set(key, person);
      order.push(person);
    }
    if (isCode) {
      person.codeCount += entry.count;
    } else {
      person.issueCount += entry.count;
    }
    person.firstAt = earlierDate(person.firstAt, entry.firstAt ?? '');
  };
  for (const item of bundle.code) {
    add(item, true);
  }
  for (const item of bundle.issues) {
    add(item, false);
  }
  return order.sort((a: ContributorPerson, b: ContributorPerson): number => {
    if (a.firstAt !== b.firstAt) {
      if (a.firstAt === '') {
        return 1;
      }
      if (b.firstAt === '') {
        return -1;
      }
      return a.firstAt < b.firstAt ? -1 : 1;
    }
    return (b.codeCount + b.issueCount) - (a.codeCount + a.issueCount);
  });
}

export function contributorsTotal(bundle: ContributorsBundle): number {
  return buildContributorPeople(bundle).length;
}

/** 累计的提交次数与反馈数：同一个人在两份名单里的数字按人合并后相加，总数不变。 */
export function contributorTotals(bundle: ContributorsBundle): ContributorTotals {
  let commits = 0;
  let issues = 0;
  for (const item of bundle.code) {
    commits += item.count;
  }
  for (const item of bundle.issues) {
    issues += item.count;
  }
  return { commits: commits, issues: issues };
}

export function personWeight(person: ContributorPerson): number {
  return person.codeCount + person.issueCount;
}

export async function loadContributors(context: common.UIAbilityContext): Promise<ContributorsBundle> {
  if (cachedContributors !== undefined) {
    return cachedContributors;
  }
  try {
    const bytes = await context.resourceManager.getRawFileContent('contributors.json');
    const decoder = util.TextDecoder.create('utf-8');
    const parsed = JSON.parse(decoder.decodeToString(bytes)) as ContributorsBundle;
    if (parsed !== null && Array.isArray(parsed.code) && Array.isArray(parsed.issues)) {
      cachedContributors = parsed;
      return parsed;
    }
  } catch (_error) {}
  return FALLBACK_CONTRIBUTORS;
}

export async function loadOssComponents(context: common.UIAbilityContext): Promise<OssComponentEntry[]> {
  if (cachedOss !== undefined) {
    return cachedOss;
  }
  try {
    const file = BuildProfile.MAHORO ? 'oss-licenses-mahoro.json' : 'oss-licenses.json';
    const bytes = await context.resourceManager.getRawFileContent(file);
    const decoder = util.TextDecoder.create('utf-8');
    const parsed = JSON.parse(decoder.decodeToString(bytes)) as OssComponentEntry[];
    if (Array.isArray(parsed)) {
      cachedOss = parsed;
      return parsed;
    }
  } catch (_error) {}
  return [];
}
