import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';

export interface ContributorEntry {
  name: string;
  count: number;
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

export function contributorsTotal(bundle: ContributorsBundle): number {
  const seen = new Set<string>();
  for (const item of bundle.code) {
    seen.add(item.name.toLowerCase());
  }
  for (const item of bundle.issues) {
    seen.add(item.name.toLowerCase());
  }
  return seen.size;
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
    const bytes = await context.resourceManager.getRawFileContent('oss-licenses.json');
    const decoder = util.TextDecoder.create('utf-8');
    const parsed = JSON.parse(decoder.decodeToString(bytes)) as OssComponentEntry[];
    if (Array.isArray(parsed)) {
      cachedOss = parsed;
      return parsed;
    }
  } catch (_error) {}
  return [];
}
