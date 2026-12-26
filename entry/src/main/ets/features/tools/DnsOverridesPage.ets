import { common } from '@kit.AbilityKit';
import { LengthMetrics, UIUtils } from '@kit.ArkUI';
import {
  DnsOverrideSettings, DnsOverrideValue, DnsPolicyRow, dnsPolicyText, emptyDnsOverrides, isDnsOverrideEnabled,
  parseDnsPolicyText, readDnsOverrides, saveDnsOverrides
} from '../../client/DnsOverrides';
import { cloneGeneralSettings, GeneralSettingsState, generalSettingsState } from '../../client/GeneralSettings';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { DelayedBusy } from '../../components/DelayedBusy';
import { DestinationTitle } from '../../components/DestinationTitle';
import { ExpandChevron } from '../../components/InlineExpand';
import { INTERACTIVE_FRAME_RATE } from '../../components/Motion';
import { ScrollDestination } from '../../components/ScrollDestination';
import { EmptyState } from '../../components/EmptyState';
import { ListRow } from '../../components/ListRow';
import { ValueDropdownRow } from '../../components/ValueDropdown';
import { uiResourceText } from '../../components/ResourceText';
import {
  PrimaryButton, SecondaryButton, sectionTransition, SETTLE_SPRING, SHEET_CARD_RADIUS, SheetIconButton, SheetTitleBar
} from '../../components/SheetParts';
import { HEADER_GAP, HEADER_ICON_SIZE, PAGE_GUTTER } from '../../components/Theme';
import { adaptiveSheet, sheetKeyboardBottom, WindowInsets, windowInsets } from '../../components/WindowInsets';
import { DNS_OVERRIDE_SECTIONS, DnsFieldKind, DnsOverrideField, DnsOverrideSection } from './DnsOverrideFields';
import { registerMemoryTrimmer } from '../../shared/MemoryTrim';
import { SettingsSection } from './SettingsSection';
import { SymbolIcon } from '../../components/SymbolIcon';

const DNS_MODE_OPTIONS: CapsuleSegOption[] = [
  { key: 'fake-ip', label: 'Fake-IP' },
  { key: 'normal', label: $r('app.string.dns_mode_real_ip') }
];

const QUICK_DNS_SERVERS: string[] = [
  '223.5.5.5', '119.29.29.29', 'https://dns.alidns.com/dns-query', 'tls://1.1.1.1'
];

function formatHostsText(hosts: Record<string, string[]> | null): string {
  if (hosts === null) {
    return '';
  }
  const lines: string[] = [];
  for (const domain of Object.keys(hosts)) {
    lines.push(`${domain} ${hosts[domain].join(' ')}`);
  }
  return lines.join('\n');
}

function parseHostsText(raw: string): Record<string, string[]> | null {
  const hosts: Record<string, string[]> = {};
  let count = 0;
  for (const line of raw.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (trimmed === '' || trimmed.startsWith('#')) {
      continue;
    }
    const parts = trimmed.split(/[\s,]+/);
    const domain = parts[0].toLowerCase();
    if (parts.length < 2 || domain === '__proto__' || Object.keys(hosts).includes(domain)) {
      throw new Error('general_settings_invalid');
    }
    hosts[domain] = parts.slice(1);
    count++;
  }
  return count === 0 ? null : hosts;
}

const SHEET_NESTED_SCROLL: NestedScrollOptions = {
  scrollForward: NestedScrollMode.PARENT_FIRST,
  scrollBackward: NestedScrollMode.SELF_FIRST
};

function dnsKindLabel(kind: DnsFieldKind): Resource {
  switch (kind) {
    case 'toggle': return $r('app.string.dns_override_kind_toggle');
    case 'choice': return $r('app.string.dns_override_kind_choice');
    case 'number': return $r('app.string.dns_override_kind_number');
    case 'list': return $r('app.string.dns_override_kind_list');
    case 'policy': return $r('app.string.dns_override_kind_policy');
    default: return $r('app.string.dns_override_kind_text');
  }
}

let cachedDnsOverrides: DnsOverrideSettings | undefined = undefined;
let dnsOverridesTrimmerRegistered: boolean = false;

function enhancedModeIndexOf(entries: Record<string, DnsOverrideValue>): number {
  const mode = entries['enhanced-mode'];
  return mode === 'normal' || mode === 'redir-host' ? 1 : 0;
}

function serverListOf(entries: Record<string, DnsOverrideValue>, key: string): string[] {
  const value = entries[key];
  return Array.isArray(value) ? (value as string[]) : [];
}

function sameStringArray(a: string[], b: string[]): boolean {
  if (a === b) {
    return true;
  }
  if (a.length !== b.length) {
    return false;
  }
  for (let index = 0; index < a.length; index++) {
    if (a[index] !== b[index]) {
      return false;
    }
  }
  return true;
}

function countAvailableFields(entries: Record<string, DnsOverrideValue>): number {
  let count = 0;
  for (const section of DNS_OVERRIDE_SECTIONS) {
    for (const field of section.fields) {
      if (entries[field.key] === undefined) {
        count++;
      }
    }
  }
  return count;
}

function sameOverrideEntries(a: Record<string, DnsOverrideValue>, b: Record<string, DnsOverrideValue>): boolean {
  if (a === b) {
    return true;
  }
  const keysA = Object.keys(a);
  const keysB = Object.keys(b);
  if (keysA.length !== keysB.length) {
    return false;
  }
  for (const key of keysA) {
    if (b[key] === undefined) {
      return false;
    }
    const left = a[key];
    const right = b[key];
    if (left !== right) {
      if (typeof left !== 'object' || typeof right !== 'object' || JSON.stringify(left) !== JSON.stringify(right)) {
        return false;
      }
    }
  }
  return true;
}

function initialDnsOverrides(): DnsOverrideSettings {
  return cachedDnsOverrides ?? emptyDnsOverrides();
}

function setCachedDnsOverrides(settings: DnsOverrideSettings): void {
  cachedDnsOverrides = settings;
  if (!dnsOverridesTrimmerRegistered) {
    dnsOverridesTrimmerRegistered = true;
    registerMemoryTrimmer('dns-overrides-page', (): void => { cachedDnsOverrides = undefined; });
  }
}

@ComponentV2
export struct DnsOverridesPage {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = true;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private insets: WindowInsets = windowInsets();
  @Local private general: GeneralSettingsState = generalSettingsState;
  // 非响应式基准快照：仅在真正保存或加载后更新，避免 revision 变更触发全页重绘。
  private persistedSettings: DnsOverrideSettings = initialDnsOverrides();
  @Local private overrideOn: boolean = isDnsOverrideEnabled(initialDnsOverrides());
  @Local private enhancedMode: number = enhancedModeIndexOf(initialDnsOverrides().entries);
  @Local private upstreamServers: string[] = serverListOf(initialDnsOverrides().entries, 'nameserver');
  @Local private fallbackServers: string[] = serverListOf(initialDnsOverrides().entries, 'fallback');
  @Local private entryCount: number = Object.keys(initialDnsOverrides().entries).length;
  @Local private availableCount: number = countAvailableFields(initialDnsOverrides().entries);
  @Local private overrideEntries: Record<string, DnsOverrideValue> = initialDnsOverrides().entries;
  @Local private loading: boolean = cachedDnsOverrides === undefined;
  @Local private loadFailed: boolean = false;
  @Local private saving: boolean = false;
  @Local private savingKey: string = '';
  @Local private moreOpen: boolean = false;
  @Local private serverSheetOpen: boolean = false;
  @Local private serverListKey: string = 'nameserver';
  @Local private serverDraft: string = '';
  @Local private serverError: ResourceStr = '';
  @Local private hostsSheetOpen: boolean = false;
  @Local private hostsDraft: string = '';
  @Local private hostsError: ResourceStr = '';
  @Local private pickerShown: boolean = false;
  @Local private pickerQuery: string = '';
  @Local private pickerSection: number = -1;
  @Local private editorShown: boolean = false;
  @Local private field?: DnsOverrideField;
  @Local private draft: string = '';
  @Local private editorError: ResourceStr = '';
  private pendingEditor?: DnsOverrideField;
  private pendingMasterToggle: boolean | undefined = undefined;
  private loadInFlight: boolean = false;
  private mounted: boolean = false;
  private shown: boolean = false;
  private savingIndicator: DelayedBusy = new DelayedBusy();

  aboutToAppear(): void {
    this.mounted = true;
    // 在进入过渡期间提前读盘，冷启或低内存清缓存后不再等 pageShown 结束才弹出顶部加号。
    this.load();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.savingIndicator.reset();
  }

  @Monitor('saving')
  onSavingChange(): void {
    this.savingIndicator.sync(this.saving);
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private syncViewFromEntries(entries: Record<string, DnsOverrideValue>): void {
    const mode = enhancedModeIndexOf(entries);
    if (this.enhancedMode !== mode) {
      this.enhancedMode = mode;
    }
    const upstream = serverListOf(entries, 'nameserver');
    if (!sameStringArray(this.upstreamServers, upstream)) {
      this.upstreamServers = upstream;
    }
    const fallback = serverListOf(entries, 'fallback');
    if (!sameStringArray(this.fallbackServers, fallback)) {
      this.fallbackServers = fallback;
    }
    const count = Object.keys(entries).length;
    if (this.entryCount !== count) {
      this.entryCount = count;
    }
    const available = countAvailableFields(entries);
    if (this.availableCount !== available) {
      this.availableCount = available;
    }
    if (!sameOverrideEntries(this.overrideEntries, entries)) {
      this.overrideEntries = entries;
    }
  }

  private syncViewFromSettings(settings: DnsOverrideSettings): void {
    this.persistedSettings = settings;
    const enabled = isDnsOverrideEnabled(settings);
    if (this.overrideOn !== enabled) {
      this.overrideOn = enabled;
      if (!enabled) {
        this.moreOpen = false;
      }
    }
    this.syncViewFromEntries(settings.entries);
  }

  private runPanelAnimation(apply: () => void): void {
    if (this.mounted && this.shown && this.foreground && !this.reduceMotion) {
      this.getUIContext().animateTo({
        curve: SETTLE_SPRING,
        expectedFrameRateRange: INTERACTIVE_FRAME_RATE
      }, (): void => {
        apply();
        UIUtils.flushUIUpdates();
      });
    } else {
      apply();
    }
  }

  private async load(force: boolean = false): Promise<void> {
    if (this.loadInFlight || (this.saving && !force)) {
      return;
    }
    this.loadInFlight = true;
    const silent = cachedDnsOverrides !== undefined;
    if (!silent) {
      this.loading = true;
    }
    try {
      const loaded = await readDnsOverrides(this.context().filesDir);
      setCachedDnsOverrides(loaded);
      if (!this.mounted || (this.saving && !force)) {
        return;
      }
      this.syncViewFromSettings(loaded);
      this.loadFailed = false;
      this.general.load(this.context()).catch((): void => {});
    } catch (_error) {
      if (this.mounted && !silent) {
        this.loadFailed = true;
      }
    } finally {
      this.loadInFlight = false;
      if (this.mounted) {
        this.loading = false;
      }
    }
  }

  private toast(message: ResourceStr): void {
    if (this.mounted && this.shown && this.foreground) {
      this.getUIContext().getPromptAction().showToast({ message: message });
    }
  }

  private errorText(error: Error): ResourceStr {
    switch (error.message) {
      case 'dns_override_invalid': return $r('app.string.dns_override_invalid');
      case 'dns_override_conflict': return $r('app.string.dns_override_conflict');
      case 'dns_override_listen_failed': return $r('app.string.dns_override_listen_failed');
      case 'dns_override_unavailable': return $r('app.string.dns_override_unavailable');
      case 'dns_override_proxy_servers_required': return $r('app.string.dns_override_proxy_servers_required');
      default: return $r('app.string.dns_override_save_failed');
    }
  }

  private entry(key: string): DnsOverrideValue | undefined {
    return this.overrideEntries[key];
  }

  private fields(section: DnsOverrideSection, added: boolean): DnsOverrideField[] {
    return section.fields.filter((field: DnsOverrideField): boolean => (this.entry(field.key) !== undefined) === added);
  }

  private filteredPickerFields(section: DnsOverrideSection, sectionIndex: number): DnsOverrideField[] {
    if (this.pickerSection >= 0 && this.pickerSection !== sectionIndex) {
      return [];
    }
    const available = this.fields(section, false);
    const query = this.pickerQuery.trim().toLowerCase();
    if (query === '') {
      return available;
    }
    const ui = this.getUIContext();
    return available.filter((field: DnsOverrideField): boolean => {
      const label = uiResourceText(ui, field.label).toLowerCase();
      return label.includes(query) || field.key.toLowerCase().includes(query);
    });
  }

  private hasPickerMatches(): boolean {
    return DNS_OVERRIDE_SECTIONS.some((section: DnsOverrideSection, index: number): boolean =>
      this.filteredPickerFields(section, index).length > 0);
  }

  private showHeaderAdd(): boolean {
    return !this.loading && !this.loadFailed && this.overrideOn;
  }

  private openPicker(): void {
    if (!this.showHeaderAdd() || this.availableCount <= 0) {
      return;
    }
    this.pickerQuery = '';
    this.pickerSection = -1;
    this.pickerShown = true;
  }

  private summary(field: DnsOverrideField): ResourceStr {
    const entry = this.entry(field.key);
    if (Array.isArray(entry)) {
      return $r('app.string.dns_override_count', entry.length);
    }
    if (typeof entry === 'number') { return entry.toString(); }
    return typeof entry === 'string' && entry !== '' ? entry : $r('app.string.dns_override_empty_value');
  }

  private serverList(key: string): string[] {
    return key === 'fallback' ? this.fallbackServers : this.upstreamServers;
  }

  private hostsCount(): number {
    const hosts = this.general.saved.hosts;
    return hosts === null ? 0 : Object.keys(hosts).length;
  }

  private drainPendingMasterToggle(): void {
    if (this.saving || this.pendingMasterToggle === undefined) {
      return;
    }
    const queued = this.pendingMasterToggle;
    this.pendingMasterToggle = undefined;
    if (queued !== isDnsOverrideEnabled(this.persistedSettings)) {
      this.persistMasterToggle(queued);
    } else if (this.mounted) {
      this.syncViewFromSettings(this.persistedSettings);
    }
  }

  private async saveEntries(entries: Record<string, DnsOverrideValue>, enabled?: boolean): Promise<boolean> {
    if (this.loading || this.loadFailed || this.saving) {
      return false;
    }
    this.saving = true;
    const previous = this.persistedSettings;
    const nextEnabled = enabled !== undefined ? enabled : this.overrideOn;
    let conflict = false;
    try {
      const saved = await saveDnsOverrides(this.context(), previous.revision, entries, nextEnabled);
      setCachedDnsOverrides(saved);
      this.persistedSettings = saved;
      if (this.mounted && this.pendingMasterToggle === undefined) {
        this.syncViewFromSettings(saved);
      }
      return true;
    } catch (error) {
      const failure = error as Error;
      conflict = failure.message === 'dns_override_conflict';
      if (conflict) {
        this.pendingMasterToggle = undefined;
      }
      if (this.mounted && this.pendingMasterToggle === undefined) {
        this.syncViewFromSettings(previous);
      }
      this.toast(this.errorText(failure));
      return false;
    } finally {
      this.saving = false;
      if (conflict && this.mounted) {
        this.load(true);
      } else {
        this.drainPendingMasterToggle();
      }
    }
  }

  private cloneEntries(excludeKey?: string): Record<string, DnsOverrideValue> {
    const copy: Record<string, DnsOverrideValue> = {};
    for (const key of Object.keys(this.persistedSettings.entries)) {
      if (key !== excludeKey) {
        copy[key] = this.persistedSettings.entries[key];
      }
    }
    return copy;
  }

  private toggleOverrideMaster(isOn: boolean): void {
    // 幂等守卫：过滤首次加载、冲突重载或失败回滚导致的 Toggle.onChange 回流。
    if (this.loading || this.loadFailed || isOn === this.overrideOn) {
      return;
    }
    const seededEmpty = isOn && Object.keys(this.overrideEntries).length === 0;
    this.runPanelAnimation((): void => {
      this.overrideOn = isOn;
      if (!isOn) {
        this.moreOpen = false;
      }
      if (seededEmpty) {
        const seeded: Record<string, DnsOverrideValue> = { 'enhanced-mode': 'fake-ip' };
        this.syncViewFromEntries(seeded);
      }
    });
    if (this.saving) {
      this.pendingMasterToggle = isOn;
      return;
    }
    this.persistMasterToggle(isOn);
  }

  // 串行持久化总开关的乐观变更，并在快速连续切换时合并到最终目标状态。
  private async persistMasterToggle(initialTarget: boolean): Promise<void> {
    this.saving = true;
    let target: boolean | undefined = initialTarget;
    let conflict = false;
    try {
      while (target !== undefined) {
        const currentTarget = target;
        target = undefined;
        const previous = this.persistedSettings;
        const entries = this.cloneEntries();
        if (currentTarget && Object.keys(entries).length === 0) {
          entries['enhanced-mode'] = 'fake-ip';
        }
        const saved = await saveDnsOverrides(this.context(), previous.revision, entries, currentTarget);
        setCachedDnsOverrides(saved);
        this.persistedSettings = saved;
        if (this.pendingMasterToggle !== undefined) {
          const queued = this.pendingMasterToggle;
          this.pendingMasterToggle = undefined;
          if (queued !== isDnsOverrideEnabled(saved)) {
            target = queued;
          }
        }
      }
    } catch (error) {
      this.pendingMasterToggle = undefined;
      const failure = error as Error;
      conflict = failure.message === 'dns_override_conflict';
      if (this.mounted) {
        const rollback = this.persistedSettings;
        this.runPanelAnimation((): void => {
          this.syncViewFromSettings(rollback);
        });
      }
      this.toast(this.errorText(failure));
    } finally {
      this.saving = false;
      if (conflict && this.mounted) {
        this.load(true);
      } else {
        this.drainPendingMasterToggle();
        if (!this.saving && this.mounted) {
          // 状态已在点击首帧对齐，仅作兜底校验；无差异时不触发任何 @Local 写入。
          this.syncViewFromSettings(this.persistedSettings);
        }
      }
    }
  }

  private selectDnsMode(index: number): void {
    if (this.saving || this.enhancedMode === index) {
      return;
    }
    const mode = index === 1 ? 'normal' : 'fake-ip';
    if (this.overrideEntries['enhanced-mode'] === mode) {
      return;
    }
    const entries = this.cloneEntries();
    entries['enhanced-mode'] = mode;
    this.saveEntries(entries, true);
  }

  private openAddServer(listKey: string): void {
    this.serverListKey = listKey;
    this.serverDraft = '';
    this.serverError = '';
    this.serverSheetOpen = true;
  }

  private async submitServer(): Promise<void> {
    const candidate = this.serverDraft.trim();
    if (candidate === '') {
      return;
    }
    const current = this.serverList(this.serverListKey);
    if (current.includes(candidate)) {
      this.serverSheetOpen = false;
      return;
    }
    const entries = this.cloneEntries();
    entries[this.serverListKey] = current.concat([candidate]);
    const ok = await this.saveEntries(entries, true);
    if (ok) {
      this.serverSheetOpen = false;
    } else {
      this.serverError = $r('app.string.dns_override_invalid');
    }
  }

  private removeServer(listKey: string, server: string): void {
    const current = this.serverList(listKey).filter((item: string): boolean => item !== server);
    const entries = current.length === 0 ? this.cloneEntries(listKey) : this.cloneEntries();
    if (current.length > 0) {
      entries[listKey] = current;
    }
    this.saveEntries(entries, this.overrideOn);
  }

  private openHostsEditor(): void {
    this.hostsDraft = formatHostsText(this.general.saved.hosts);
    this.hostsError = '';
    this.hostsSheetOpen = true;
  }

  private async saveHosts(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    try {
      const parsed = parseHostsText(this.hostsDraft);
      const draft = cloneGeneralSettings(this.general.saved);
      draft.hosts = parsed;
      await this.general.save(this.context(), draft);
      this.hostsSheetOpen = false;
    } catch (_error) {
      this.hostsError = $r('app.string.dns_hosts_invalid');
    } finally {
      this.saving = false;
      this.drainPendingMasterToggle();
    }
  }

  private async toggleAppendSystemDns(isOn: boolean): Promise<void> {
    if (this.saving || isOn === (this.general.saved.appendSystemDns === true)) {
      return;
    }
    this.saving = true;
    try {
      const draft = cloneGeneralSettings(this.general.saved);
      draft.appendSystemDns = isOn;
      await this.general.save(this.context(), draft);
    } catch (_error) {
      this.toast($r('app.string.network_save_failed'));
    } finally {
      this.saving = false;
      this.drainPendingMasterToggle();
    }
  }

  private async commit(field: DnsOverrideField, entry?: DnsOverrideValue): Promise<void> {
    if (this.loading || this.loadFailed || this.saving) {
      return;
    }
    const oldEntry = this.entry(field.key);
    if (oldEntry === entry || (Array.isArray(oldEntry) && Array.isArray(entry) &&
      JSON.stringify(oldEntry) === JSON.stringify(entry))) {
      this.editorShown = false;
      return;
    }
    this.saving = true;
    this.savingKey = field.key;
    const previous = this.persistedSettings;
    const entries: Record<string, DnsOverrideValue> = {};
    for (const key of Object.keys(previous.entries)) {
      if (key !== field.key) {
        entries[key] = previous.entries[key];
      }
    }
    if (entry !== undefined) {
      entries[field.key] = entry;
    }
    // 开关的系统控件先更新状态，失败时将旧值写回。
    if (typeof entry === 'boolean' && this.entry(field.key) !== undefined) {
      this.syncViewFromEntries(entries);
    }
    let conflict = false;
    try {
      const saved = await saveDnsOverrides(this.context(), previous.revision, entries, this.overrideOn);
      setCachedDnsOverrides(saved);
      this.persistedSettings = saved;
      if (!this.mounted) {
        return;
      }
      if (this.pendingMasterToggle === undefined) {
        if (this.shown && this.foreground && !this.reduceMotion) {
          this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, (): void => {
            this.syncViewFromSettings(saved);
            UIUtils.flushUIUpdates();
          });
        } else {
          this.syncViewFromSettings(saved);
        }
      }
      this.editorShown = false;
      if (this.pickerSection >= 0 && this.fields(DNS_OVERRIDE_SECTIONS[this.pickerSection], false).length === 0) {
        this.pickerSection = -1;
      }
      if (this.availableCount === 0) {
        this.pickerShown = false;
      }
    } catch (error) {
      const failure = error as Error;
      conflict = failure.message === 'dns_override_conflict';
      if (conflict) {
        this.pendingMasterToggle = undefined;
      }
      if (this.mounted && this.pendingMasterToggle === undefined) {
        this.syncViewFromSettings(previous);
      }
      if (this.editorShown) {
        this.editorError = this.errorText(failure);
      } else {
        this.toast(this.errorText(failure));
      }
    } finally {
      this.saving = false;
      this.savingKey = '';
      if (conflict && this.mounted) {
        this.load(true);
      } else {
        this.drainPendingMasterToggle();
      }
    }
  }

  private openEditor(field: DnsOverrideField): void {
    const source = this.entry(field.key) ?? field.initial;
    this.field = field;
    if (field.kind === 'policy') {
      this.draft = dnsPolicyText(source as DnsPolicyRow[]);
    } else {
      this.draft = Array.isArray(source) ? (source as string[]).join('\n') :
        typeof source === 'number' ? source.toString() : typeof source === 'string' ? source : '';
    }
    this.editorError = '';
    this.editorShown = true;
  }

  private addField(field: DnsOverrideField): void {
    if (field.kind === 'toggle') {
      this.commit(field, field.initial);
      return;
    }
    this.pendingEditor = field;
    this.pickerShown = false;
  }

  private openPendingEditor(): void {
    const pending = this.pendingEditor;
    this.pendingEditor = undefined;
    if (pending !== undefined && this.shown) { this.openEditor(pending); }
  }

  private textPlaceholder(field?: DnsOverrideField): ResourceStr {
    switch (field?.key) {
      case 'listen': return '127.0.0.1:1053';
      case 'fake-ip-range': return '198.18.0.1/16';
      case 'fake-ip-range6': return 'fdfe:dcba:9876::1/64';
      case 'fallback-filter.geoip-code': return 'CN';
      default: return '';
    }
  }

  private saveEditor(): void {
    const field = this.field;
    if (field === undefined) {
      return;
    }
    try {
      if (field.kind === 'policy') {
        this.commit(field, parseDnsPolicyText(this.draft));
      } else if (field.kind === 'list') {
        this.commit(field, this.draft.split(/\r?\n/).map((line: string): string => line.trim())
          .filter((line: string): boolean => line !== ''));
      } else if (field.kind === 'number') {
        const value = this.draft.trim();
        if (!/^\d+$/.test(value)) { throw new Error('dns_override_invalid'); }
        this.commit(field, Number(value));
      } else {
        this.commit(field, this.draft.trim());
      }
    } catch (error) { this.editorError = this.errorText(error as Error); }
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: 'DNS' })
  }

  @Builder
  HeaderMenus() {
    // 保持恒定的右侧按钮位并以 Visibility.Hidden 隐藏，避免系统玻璃材质动态卸载重挂载导致底色丢失与标题栏跳动。
    Row({ space: HEADER_GAP }) {
      SheetIconButton({
        icon: $r('sys.symbol.plus'),
        iconSize: HEADER_ICON_SIZE,
        iconColor: $r('sys.color.font_primary'),
        label: $r('app.string.dns_override_add'),
        available: this.showHeaderAdd() && this.availableCount > 0,
        motionEnabled: !this.reduceMotion,
        onPress: (): void => { this.openPicker(); }
      })
        .visibility(this.showHeaderAdd() ? Visibility.Visible : Visibility.Hidden)
        .accessibilityLevel(this.showHeaderAdd() ? 'auto' : 'no-hide-descendants')
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: PAGE_GUTTER })
  }

  @Builder
  DividerLine(left: number) {
    Divider().color(this.appStyle.palette.divider).margin({ left: left, right: 16 })
  }

  @Builder
  SettingRow(field: DnsOverrideField) {
    Row() {
      Button({ type: ButtonType.Circle }) {
        if (this.savingIndicator.visible && this.savingKey === field.key) {
          LoadingProgress().width(16).height(16).color(this.appStyle.palette.brand)
        } else {
          SymbolIcon({ symbol: $r('sys.symbol.minus'), iconSize: 16, iconColor: $r('app.color.status_error') })
        }
      }
      .width(40)
      .height(40)
      .buttonStyle(ButtonStyleMode.NORMAL)
      .accessibilityText($r('app.string.dns_override_remove'))
      .onClick((): void => { this.commit(field); })
      if (field.kind === 'toggle') {
        Text(field.label)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
          .padding({ left: 12 })
        Toggle({ type: ToggleType.Switch, isOn: this.entry(field.key) === true })
          .accessibilityText(uiResourceText(this.getUIContext(), field.label))
          .selectedColor(this.appStyle.palette.brand)
          .onChange((checked: boolean): void => {
            if (checked !== (this.entry(field.key) === true)) {
              this.commit(field, checked);
            }
          })
          .margin({ right: 16 })
      } else if (field.kind === 'choice' && field.choices.length <= 8) {
        ValueDropdownRow({
          title: field.label,
          options: field.choiceOptions,
          selectedKey: typeof this.entry(field.key) === 'string' ? this.entry(field.key) as string :
            String(field.initial),
          busy: this.savingKey === field.key,
          motionEnabled: !this.reduceMotion,
          onSelect: (choice: string): void => { this.commit(field, choice); }
        })
          .layoutWeight(1)
      } else {
        ListRow({ title: field.label, value: this.summary(field), onTap: (): void => this.openEditor(field) })
          .layoutWeight(1)
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 8 })
  }

  @Builder
  AddedSectionRows(section: DnsOverrideSection) {
    ForEach(this.fields(section, true), (field: DnsOverrideField, index: number) => {
      if (index > 0) {
        this.DividerLine(60)
      }
      this.SettingRow(field)
    }, (field: DnsOverrideField): string => field.key)
  }

  @Builder
  AddedSections() {
    Column({ space: 16 }) {
      ForEach(DNS_OVERRIDE_SECTIONS, (section: DnsOverrideSection) => {
        if (this.fields(section, true).length > 0) {
          SettingsSection({ heading: section.title, rows: (): void => this.AddedSectionRows(section) })
        }
      }, (section: DnsOverrideSection): string => section.fields[0].key)
    }
    .width('100%')
    .padding({ top: 16 })
  }

  @Builder
  PickerSectionRows(section: DnsOverrideSection) {
    ForEach(this.filteredPickerFields(section, DNS_OVERRIDE_SECTIONS.indexOf(section)),
      (field: DnsOverrideField, index: number) => {
        if (index > 0) {
          this.DividerLine(16)
        }
        DnsOverridePickerRow({
          field: field,
          busy: this.savingKey === field.key,
          interactive: !this.saving,
          onPick: (): void => this.addField(field)
        })
      }, (field: DnsOverrideField): string => field.key)
  }

  @Builder
  Picker() {
    Column() {
      Search({ value: this.pickerQuery, placeholder: $r('app.string.dns_override_search') })
        .textFont({ size: 15, family: this.appStyle.fontFamily })
        .placeholderFont({ size: 15, family: this.appStyle.fontFamily })
        .margin({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 4, bottom: 10 })
        .onChange((text: string): void => { this.pickerQuery = text; })

      Scroll() {
        Row({ space: 8 }) {
          DnsSectionChip({
            label: $r('app.string.dns_override_all_sections'),
            count: this.availableCount,
            selected: this.pickerSection === -1,
            onSelect: (): void => { this.pickerSection = -1; }
          })
          ForEach(DNS_OVERRIDE_SECTIONS, (section: DnsOverrideSection, index: number) => {
            if (this.fields(section, false).length > 0) {
              DnsSectionChip({
                label: section.title,
                count: this.fields(section, false).length,
                selected: this.pickerSection === index,
                onSelect: (): void => { this.pickerSection = index; }
              })
            }
          }, (section: DnsOverrideSection): string => section.fields[0].key)
        }
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 12 })
      }
      .width('100%')
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .align(Alignment.Start)

      if (this.hasPickerMatches()) {
        List({ space: 16 }) {
          ForEach(DNS_OVERRIDE_SECTIONS, (section: DnsOverrideSection, index: number) => {
            if (this.filteredPickerFields(section, index).length > 0) {
              ListItem() {
                SettingsSection({
                  heading: section.title,
                  rows: (): void => this.PickerSectionRows(section)
                })
              }
            }
          }, (section: DnsOverrideSection): string => section.fields[0].key)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
        .contentStartOffset(4)
        .contentEndOffset(24)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .nestedScroll(SHEET_NESTED_SCROLL)
      } else {
        EmptyState({
          kind: 'noMatch',
          title: $r('app.string.diagnostics_no_matches')
        })
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  Editor() {
    Scroll() {
      Column({ space: 14 }) {
        SheetTitleBar({
          heading: this.field?.label ?? 'DNS',
          subheading: this.field?.kind === 'policy' ? $r('app.string.dns_override_policy_hint') :
            this.field?.kind === 'list' ? $r('app.string.dns_override_list_hint') : '',
          closable: !this.saving,
          onClose: (): void => { this.editorShown = false; }
        })
        if (this.field?.kind === 'choice') {
          Column() {
            ForEach(this.field?.choices ?? [], (choice: string, index: number) => {
              if (index > 0) {
                Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
              }
              ListRow({
                title: choice,
                chevron: false,
                trailingIcon: this.draft === choice ? $r('sys.symbol.checkmark') : undefined,
                onTap: (): void => { if (this.field !== undefined) { this.commit(this.field, choice); } }
              })
            }, (choice: string): string => choice)
          }
          .width('100%')
          .backgroundColor(this.appStyle.palette.cardBackground)
          .borderRadius(SHEET_CARD_RADIUS)
          .clip(true)
        } else {
          if (this.field?.kind === 'text' || this.field?.kind === 'number') {
            TextInput({ text: this.draft, placeholder: this.textPlaceholder(this.field) })
              .id('dns-override-field-input')
              .defaultFocus(true)
              .type(this.field?.kind === 'number' ? InputType.Number : InputType.Normal)
              .maxLength(this.field?.kind === 'number' ? 10 : 320)
              .fontFamily('monospace')
              .fontSize(15)
              .height(48)
              .borderRadius(14)
              .backgroundColor(this.appStyle.palette.cardBackground)
              .caretColor(this.appStyle.palette.brand)
              .onAppear((): void => {
                this.getUIContext().getFocusController().requestFocus('dns-override-field-input');
              })
              .onChange((text: string): void => { this.draft = text; this.editorError = ''; })
              .onSubmit((): void => { this.saveEditor(); })
          } else {
            TextArea({ text: this.draft })
              .fontFamily('monospace')
              .fontSize(14)
              .height(180)
              .maxLength(40 * 1024)
              .borderRadius(SHEET_CARD_RADIUS)
              .backgroundColor(this.appStyle.palette.cardBackground)
              .caretColor(this.appStyle.palette.brand)
              .onChange((text: string): void => { this.draft = text; this.editorError = ''; })
          }
          Row({ space: 10 }) {
            SecondaryButton({
              label: $r('app.string.action_cancel'),
              onPress: (): void => { if (!this.saving) { this.editorShown = false; } }
            }).layoutWeight(1)
            PrimaryButton({
              label: $r('app.string.action_save'),
              busy: this.saving,
              onPress: (): void => this.saveEditor()
            }).layoutWeight(1)
          }
          .width('100%')
        }
        if (this.editorError !== '') {
          Text(this.editorError).fontSize(13).fontColor($r('app.color.status_error'))
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({
        left: PAGE_GUTTER,
        right: PAGE_GUTTER,
        top: 20,
        bottom: this.field?.kind === 'text' || this.field?.kind === 'number' ?
          sheetKeyboardBottom(this.getUIContext(), this.insets) : 24
      })
    }
    .width('100%')
    .height(this.field?.kind === 'list' || this.field?.kind === 'policy' ? '100%' : undefined)
    .align(Alignment.Top)
    .nestedScroll(SHEET_NESTED_SCROLL)
  }

  @Builder
  MasterRows() {
    Row({ space: 12 }) {
      Text($r('app.string.dns_override_master'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontColor($r('sys.color.font_primary'))
        .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.overrideOn })
        .accessibilityText(uiResourceText(this.getUIContext(), $r('app.string.dns_override_master')))
        .selectedColor(this.appStyle.palette.brand)
        .onChange((isOn: boolean): void => this.toggleOverrideMaster(isOn))
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16 })

    // 用原生 animateTo + sectionTransition 替代 InlineExpand 的逐帧 JS 高度回调，消除切换首帧 16ms 同步布局刷新。
    if (this.overrideOn) {
      Column() {
        this.ModeSegmentBody()
      }
      .width('100%')
      .transition(sectionTransition(!this.reduceMotion))
    }
  }

  @Builder
  ModeSegmentBody() {
    Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
    Column({ space: 10 }) {
      Text($r('app.string.dns_mode_title'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
      CapsuleSeg({
        options: DNS_MODE_OPTIONS,
        selectedIndex: this.enhancedMode,
        reduceMotion: this.reduceMotion,
        onSelect: (index: number): void => this.selectDnsMode(index)
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }

  @Builder
  ServerListRows(listKey: string) {
    ForEach(this.serverList(listKey), (server: string, index: number) => {
      if (index > 0) {
        Divider().color(this.appStyle.palette.divider).margin({ left: 66, right: 16 })
      }
      Row({ space: 12 }) {
        Stack() {
          SymbolIcon({ symbol: $r('sys.symbol.worldclock'), iconSize: 22, iconColor: this.appStyle.palette.brand })
        }
        .width(38)
        .height(38)
        .flexShrink(0)

        Text(server)
          .fontFamily('monospace')
          .fontSize(14)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          SymbolIcon({ symbol: $r('sys.symbol.minus'), iconSize: 16, iconColor: $r('sys.color.icon_secondary') })
        }
        .width(34)
        .height(34)
        .accessibilityText(uiResourceText(this.getUIContext(), $r('app.string.action_delete')))
        .onClick((): void => this.removeServer(listKey, server))
      }
      .width('100%')
      .constraintSize({ minHeight: 56 })
      .padding({ left: 14, right: 10, top: 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)
    }, (server: string): string => `${listKey}:${server}`)

    if (this.serverList(listKey).length > 0) {
      Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
    }
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 12 }) {
        SymbolIcon({ symbol: $r('sys.symbol.plus'), iconSize: 20, iconColor: this.appStyle.palette.brand })
        Text($r('app.string.dns_add_server'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.appStyle.palette.brand)
          .layoutWeight(1)
          .textAlign(TextAlign.Start)
      }
      .width('100%')
      .constraintSize({ minHeight: 54 })
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(0)
    .borderRadius(0)
    .backgroundColor(Color.Transparent)
    .onClick((): void => this.openAddServer(listKey))
  }

  @Builder
  HostsAndSystemRows() {
    ListRow({
      title: 'Hosts',
      value: this.hostsCount() > 0 ?
        $r('app.string.dns_override_count', this.hostsCount()) : $r('app.string.network_value_none'),
      onTap: (): void => this.openHostsEditor()
    })
    Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
    Row({ space: 12 }) {
      Text($r('app.string.dns_append_system'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontColor($r('sys.color.font_primary'))
        .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.general.saved.appendSystemDns === true })
        .accessibilityText(uiResourceText(this.getUIContext(), $r('app.string.dns_append_system')))
        .selectedColor(this.appStyle.palette.brand)
        .onChange((isOn: boolean): void => { this.toggleAppendSystemDns(isOn); })
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16 })
  }

  @Builder
  MoreOverridesHeader() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 12 }) {
        Text($r('app.string.dns_more_overrides'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
        Text($r('app.string.dns_override_count', this.entryCount))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
        ExpandChevron({ expanded: this.moreOpen, reduceMotion: this.reduceMotion, iconSize: 15 })
      }
      .width('100%')
      .constraintSize({ minHeight: 54 })
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(0)
    .borderRadius(0)
    .backgroundColor(Color.Transparent)
    .onClick((): void => {
      const next = !this.moreOpen;
      this.runPanelAnimation((): void => { this.moreOpen = next; });
    })
  }

  @Builder
  AddServerSheet() {
    Column({ space: 14 }) {
      Text(this.serverListKey === 'fallback' ? $r('app.string.dns_section_fallback') : $r('app.string.dns_section_upstream'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(19)
        .fontWeight(600)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
      TextInput({ text: this.serverDraft, placeholder: 'https://dns.alidns.com/dns-query' })
        .id('dns-override-server-input')
        .defaultFocus(true)
        .fontFamily('monospace')
        .fontSize(14)
        .height(46)
        .borderRadius(12)
        .backgroundColor(this.appStyle.palette.surfaceBlock)
        .onAppear((): void => {
          this.getUIContext().getFocusController().requestFocus('dns-override-server-input');
        })
        .onChange((value: string): void => {
          this.serverDraft = value;
          this.serverError = '';
        })
        .onSubmit((): void => { this.submitServer(); })
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
        ForEach(QUICK_DNS_SERVERS, (preset: string) => {
          Button(preset)
            .fontFamily('monospace')
            .fontSize(12)
            .height(30)
            .padding({ left: 10, right: 10 })
            .buttonStyle(ButtonStyleMode.NORMAL)
            .backgroundColor(this.appStyle.palette.surfaceBlock)
            .fontColor($r('sys.color.font_primary'))
            .onClick((): void => { this.serverDraft = preset; this.serverError = ''; })
        }, (preset: string): string => preset)
      }
      .width('100%')
      if (this.serverError !== '') {
        Text(this.serverError)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
      Row({ space: 10 }) {
        Button($r('app.string.theme_cancel'))
          .fontFamily(this.appStyle.fontFamily)
          .layoutWeight(1)
          .constraintSize({ minHeight: 44 })
          .buttonStyle(ButtonStyleMode.NORMAL)
          .onClick((): void => { this.serverSheetOpen = false; })
        Button($r('app.string.action_save'))
          .fontFamily(this.appStyle.fontFamily)
          .layoutWeight(1)
          .constraintSize({ minHeight: 44 })
          .backgroundColor(this.appStyle.palette.brand)
          .fontColor(this.appStyle.palette.onBrand)
          .enabled(this.serverDraft.trim() !== '')
          .onClick((): void => { this.submitServer(); })
      }
      .width('100%')
    }
    .width('100%')
    .padding({
      left: 20, right: 20, top: 20,
      bottom: sheetKeyboardBottom(this.getUIContext(), this.insets)
    })
  }

  @Builder
  HostsSheet() {
    Column({ space: 14 }) {
      Row() {
        Text('Hosts')
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(20)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
        Button($r('app.string.action_save'))
          .fontFamily(this.appStyle.fontFamily)
          .height(36)
          .padding({ left: 18, right: 18 })
          .backgroundColor(this.appStyle.palette.brand)
          .fontColor(this.appStyle.palette.onBrand)
          .onClick((): void => { this.saveHosts(); })
      }
      .width('100%')

      Text($r('app.string.dns_hosts_hint'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .width('100%')

      TextArea({ text: this.hostsDraft, placeholder: 'nas.home 192.168.1.2\nrouter.home 192.168.1.1' })
        .fontFamily('monospace')
        .fontSize(14)
        .layoutWeight(1)
        .width('100%')
        .borderRadius(14)
        .backgroundColor(this.appStyle.palette.surfaceBlock)
        .onChange((value: string): void => {
          this.hostsDraft = value;
          this.hostsError = '';
        })

      if (this.hostsError !== '') {
        Text(this.hostsError)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 20, bottom: 24 })
  }

  @Builder
  Content() {
    if (this.loading) {
      LoadingProgress().width(36).height(36).color(this.appStyle.palette.brand)
    } else if (this.loadFailed) {
      EmptyState({
        kind: 'failed', title: $r('app.string.dns_override_load_failed'),
        actionLabel: $r('app.string.dns_override_retry'), onAction: (): void => { this.load(); }
      })
    } else {
      Scroll() {
        Column({ space: 16 }) {
          SettingsSection({ rows: (): void => this.MasterRows() })
          if (this.overrideOn) {
            Column({ space: 16 }) {
              SettingsSection({
                heading: $r('app.string.dns_section_upstream'),
                rows: (): void => this.ServerListRows('nameserver')
              })
              SettingsSection({
                heading: $r('app.string.dns_section_fallback'),
                rows: (): void => this.ServerListRows('fallback')
              })
              SettingsSection({
                rows: (): void => this.HostsAndSystemRows()
              })
              Column() {
                SettingsSection({
                  rows: (): void => this.MoreOverridesHeader()
                })
                // 未展开时不挂载 AddedSections，避免开启总开关的首帧构造大量隐藏的 ValueDropdownRow 与 ListRow。
                if (this.moreOpen) {
                  Column() {
                    this.AddedSections()
                  }
                  .width('100%')
                  .transition(sectionTransition(!this.reduceMotion))
                }
              }
              .width('100%')
            }
            .width('100%')
            .transition(sectionTransition(!this.reduceMotion))
          }
          Text($r('app.string.dns_override_description'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .lineHeight(18)
            .fontColor($r('sys.color.font_secondary'))
            .width('100%')
            .padding({ left: 16, right: 16 })
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 16, bottom: 28 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
    }
  }

  build() {
    ScrollDestination({
      searchable: false,
      heading: (): void => this.HeaderTitle(),
      actions: (): void => this.HeaderMenus(),
      pageShown: (): void => { this.shown = true; if (!this.saving) { this.load(); } },
      pageHidden: (): void => { this.shown = false; }
    }) {
      Stack() {
        this.Content()
        Column()
          .bindSheet($$this.pickerShown, this.Picker, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            title: { title: $r('app.string.dns_override_add') }, height: SheetSize.LARGE,
            showClose: true, systemMaterial: this.appStyle.sheetMaterial(),
            onWillDismiss: (action: DismissSheetAction): void => { if (!this.saving) { action.dismiss(); } },
            onDisappear: (): void => this.openPendingEditor()
          }))
        Column()
          .bindSheet($$this.editorShown, this.Editor, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            height: this.field?.kind === 'list' || this.field?.kind === 'policy' ? SheetSize.LARGE : SheetSize.FIT_CONTENT,
            showClose: false,
            keyboardAvoidMode: this.field?.kind === 'text' || this.field?.kind === 'number' ?
              SheetKeyboardAvoidMode.NONE : SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
            systemMaterial: this.appStyle.sheetMaterial(),
            onWillDismiss: (action: DismissSheetAction): void => { if (!this.saving) { action.dismiss(); } }
          }))
        Column()
          .bindSheet($$this.serverSheetOpen, this.AddServerSheet, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            height: SheetSize.FIT_CONTENT, showClose: false,
            keyboardAvoidMode: SheetKeyboardAvoidMode.NONE,
            systemMaterial: this.appStyle.sheetMaterial(),
            backgroundColor: this.appStyle.palette.cardBackground
          }))
        Column()
          .bindSheet($$this.hostsSheetOpen, this.HostsSheet, adaptiveSheet({
            scrollSizeMode: ScrollSizeMode.CONTINUOUS,
            height: SheetSize.LARGE, showClose: false,
            keyboardAvoidMode: SheetKeyboardAvoidMode.RESIZE_ONLY,
            systemMaterial: this.appStyle.sheetMaterial(),
            backgroundColor: this.appStyle.palette.cardBackground
          }))
      }
      .width('100%')
      .height('100%')
    }
  }
}

@ComponentV2
struct DnsSectionChip {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require label: ResourceStr;
  @Param count: number = 0;
  @Param selected: boolean = false;
  @Event onSelect: () => void = (): void => {};

  build() {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 4 }) {
        Text(this.label)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontWeight(this.selected ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.selected ? this.appStyle.palette.brand : $r('sys.color.font_primary'))
        Text(`${this.count}`)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontColor(this.selected ? this.appStyle.palette.brand : $r('sys.color.font_secondary'))
      }
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
    }
    .buttonStyle(ButtonStyleMode.NORMAL)
    .backgroundColor(this.selected ? this.appStyle.palette.selectionTonal : this.appStyle.palette.surfaceBlock)
    .accessibilitySelected(this.selected)
    .onClick((): void => this.onSelect())
  }
}

@ComponentV2
struct DnsOverridePickerRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require field: DnsOverrideField;
  @Param busy: boolean = false;
  @Param interactive: boolean = true;
  @Event onPick: () => void = (): void => {};
  private indicator: DelayedBusy = new DelayedBusy();

  aboutToAppear(): void { this.indicator.sync(this.busy); }
  aboutToDisappear(): void { this.indicator.reset(); }
  @Monitor('busy') onBusyChange(): void { this.indicator.sync(this.busy); }

  build() {
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text(this.field.label)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.field.key)
          .fontFamily('monospace')
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text(dnsKindLabel(this.field.kind))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(11)
        .fontColor($r('sys.color.font_secondary'))
        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
        .borderRadius(8)
        .backgroundColor(this.appStyle.palette.surfaceBlock)

      if (this.indicator.visible) {
        LoadingProgress().width(20).height(20).color(this.appStyle.palette.brand)
      } else if (this.field.kind === 'toggle') {
        Stack() {
          SymbolIcon({ symbol: $r('sys.symbol.plus'), iconSize: 14, iconColor: this.appStyle.palette.brand })
        }
        .width(26)
        .height(26)
        .borderRadius(13)
        .backgroundColor(this.appStyle.palette.brandSoft)
      } else {
        SymbolIcon({ symbol: $r('sys.symbol.chevron_right'), iconSize: 16, iconColor: $r('sys.color.font_tertiary') })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 60 })
    .padding({ left: 16, right: 14, top: 10, bottom: 10 })
    .stateStyles({
      pressed: { .backgroundColor($r('sys.color.interactive_pressed')) },
      normal: { .backgroundColor(Color.Transparent) }
    })
    .enabled(this.interactive)
    .onClick((): void => this.onPick())
  }
}
