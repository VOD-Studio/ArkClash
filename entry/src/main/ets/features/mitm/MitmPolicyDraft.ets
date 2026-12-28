import { MitmModuleWarning } from '../../client/Mitm';
import { MitmPolicyMapping, MitmSettings } from '../../client/MitmSettings';

@ObservedV2
export class MitmPolicyRow {
  readonly id: number;
  readonly missingSource: string;
  @Trace source: string;
  @Trace target: string;

  constructor(id: number, source: string, target: string) {
    this.id = id;
    this.source = source;
    this.target = target;
    this.missingSource = target === '' ? source : '';
  }
}

@ObservedV2
export class MitmPolicyDraft {
  readonly profile: string;
  readonly profileName: string;
  readonly moduleName: string;
  readonly revision: string;
  readonly managed: boolean;
  @Trace rows: MitmPolicyRow[] = [];
  @Trace groups: string[] = [];
  @Trace confirmDiscard: boolean = false;
  private nextId: number = 0;
  private readonly initial: MitmPolicyMapping[];

  constructor(profile: string, profileName: string, moduleName: string, settings: MitmSettings,
    warnings: MitmModuleWarning[]) {
    this.profile = profile;
    this.profileName = profileName;
    this.moduleName = moduleName;
    this.revision = settings.revision;
    this.managed = settings.enabled;
    this.initial = settings.policyMappings.filter((m: MitmPolicyMapping): boolean => this.inScope(m));
    for (const m of this.initial) {
      this.add(m.source, m.target);
    }
    for (const warning of warnings) {
      if (warning.reason === 'unknown_rule_policy' &&
        !this.rows.some((row: MitmPolicyRow): boolean => row.source === warning.directive || row.target === warning.directive)) {
        this.add(warning.directive);
      }
    }
    if (this.rows.length === 0) { this.add(); }
  }

  add(source: string = '', target: string = ''): void {
    this.rows.push(new MitmPolicyRow(this.nextId++, source, target));
  }

  remove(id: number): void {
    this.rows = this.rows.filter((row: MitmPolicyRow): boolean => row.id !== id);
  }

  @Computed
  private get uniqueGroupsByCase(): Map<string, string> {
    const groups = new Map<string, string>();
    for (const name of this.groups) {
      const key = name.toLowerCase();
      const previous = groups.get(key);
      // 不同组名折叠到同一个键后保留歧义标记，不按配置顺序挑选出口。
      groups.set(key, previous === undefined || previous === name ? name : '');
    }
    return groups;
  }

  recommendedGroup(row: MitmPolicyRow): string {
    if (row.target !== '' || row.missingSource === '' || row.source !== row.missingSource) { return ''; }
    const group = this.uniqueGroupsByCase.get(row.source.toLowerCase()) ?? '';
    return group === row.source ? '' : group;
  }

  useRecommendedGroup(row: MitmPolicyRow): void {
    const group = this.recommendedGroup(row);
    if (group !== '') { row.target = group; }
  }

  private inScope(mapping: MitmPolicyMapping): boolean {
    return mapping.profile === this.profile && mapping.module === this.moduleName;
  }

  updatedMappings(previous: MitmPolicyMapping[]): MitmPolicyMapping[] {
    const next = previous.filter((m: MitmPolicyMapping): boolean => !this.inScope(m));
    for (const row of this.rows) {
      const source = row.source.trim();
      const target = row.target.trim();
      // 未填目标的自动建议不参与提交，允许分次修复不同的缺失策略。
      if (target === '' && (source === '' || source === row.missingSource)) { continue; }
      next.push({ profile: this.profile, module: this.moduleName, source: source, target: target });
    }
    return next;
  }

  isDirty(): boolean {
    const next = this.updatedMappings([]);
    return next.length !== this.initial.length || next.some((m: MitmPolicyMapping, i: number): boolean =>
      m.source !== this.initial[i].source || m.target !== this.initial[i].target);
  }
}
