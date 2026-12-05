import { common } from '@kit.AbilityKit';
import { Connection, connection } from '../../client/Connection';
import { peekVpnNetworkSettings, readVpnNetworkSettings, saveVpnNetworkSettings } from '../../client/VpnNetworkSettings';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { DestinationTitle } from '../../components/DestinationTitle';
import { InlineExpand } from '../../components/InlineExpand';
import { ListRow } from '../../components/ListRow';
import { ScrollDestination } from '../../components/ScrollDestination';
import { PAGE_GUTTER } from '../../components/Theme';
import {
  MAX_ROUTE_ENTRIES, MAX_TUN_MTU, minTunMtu, TUN_CONGESTION_CONTROLLERS, TUN_STACKS, VpnNetworkSettings
} from '../../shared/VpnNetwork';
import { SettingsSection } from './SettingsSection';
import { SymbolIcon } from '../../components/SymbolIcon';

enum NetworkEditor {
  Mtu,
  Congestion,
  Routes,
  Exclusions
}

const STACK_OPTIONS: CapsuleSegOption[] = [
  { key: 'gvisor', label: 'gVisor' },
  { key: 'system', label: $r('app.string.network_stack_system') },
  { key: 'mixed', label: $r('app.string.network_stack_mixed') },
  { key: 'mips', label: 'MIPS' }
];

@ComponentV2
export struct NetworkPage {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = false;
  @Event onOpenAccessControl: () => void = (): void => {};
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private conn: Connection = connection;
  @Local private settings: VpnNetworkSettings = peekVpnNetworkSettings() ?? new VpnNetworkSettings();
  @Local private loading: boolean = peekVpnNetworkSettings() === undefined;
  @Local private loadFailed: boolean = false;
  @Local private saving: boolean = false;
  @Local private advancedOpen: boolean = false;
  @Local private editing: boolean = false;
  @Local private editKind: NetworkEditor = NetworkEditor.Mtu;
  @Local private draft: string = '';
  @Local private editError: ResourceStr = '';
  private active: boolean = false;

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(message: ResourceStr): void {
    if (this.active && this.foreground) {
      this.getUIContext().getPromptAction().showToast({ message: message });
    }
  }

  private async load(): Promise<void> {
    const cached = peekVpnNetworkSettings();
    const silent = cached !== undefined;
    if (cached !== undefined) {
      this.settings = cached;
    } else {
      this.loading = true;
    }
    try {
      const loaded = await readVpnNetworkSettings(this.context());
      this.settings = loaded;
      this.loadFailed = false;
    } catch (_error) {
      if (!silent) {
        this.loadFailed = true;
      }
    } finally {
      this.loading = false;
    }
  }

  private editable(): boolean {
    return !this.loading && !this.loadFailed && !this.saving && !this.conn.busy;
  }

  private stackIndex(): number {
    const idx = TUN_STACKS.indexOf(this.settings.stack);
    return idx >= 0 ? idx : 0;
  }

  private async changeVpn(isOn: boolean): Promise<void> {
    try {
      if (isOn) {
        await this.conn.connect(this.context());
      } else {
        await this.conn.disconnect(this.context());
      }
    } catch (error) {
      this.toast((error as Error).message);
    }
  }

  private async save(next: VpnNetworkSettings, inEditor: boolean): Promise<void> {
    if (!this.editable()) {
      return;
    }
    const previous = this.settings;
    this.saving = true;
    if (!inEditor) {
      this.settings = next;
    }
    try {
      await saveVpnNetworkSettings(this.context(), next);
      this.settings = next;
      if (inEditor) {
        this.editing = false;
      }
      this.toast(this.conn.connected ? $r('app.string.network_reconnect') : $r('app.string.network_saved'));
    } catch (error) {
      const message = this.errorText((error as Error).message);
      if (inEditor) {
        this.editError = message;
      } else {
        this.settings = previous;
        this.toast(message);
      }
    } finally {
      this.saving = false;
    }
  }

  private errorText(reason: string): ResourceStr {
    switch (reason) {
      case 'invalid_mtu': return $r('app.string.network_mtu_range', minTunMtu(this.settings.ipv6), MAX_TUN_MTU);
      case 'invalid_cidr': return $r('app.string.network_invalid_cidr');
      case 'too_many_entries': return $r('app.string.network_route_limit', MAX_ROUTE_ENTRIES);
      case 'too_many_routes': return $r('app.string.network_route_expansion');
      case 'empty_trusted_apps': return $r('app.string.access_control_empty_trusted');
      default: return $r('app.string.network_save_failed');
    }
  }

  private accessControlSummary(): ResourceStr {
    if (this.settings.appAccessMode === 'trusted') {
      return $r('app.string.access_control_summary_trusted', this.settings.trustedApplications.length);
    }
    if (this.settings.appAccessMode === 'blocked') {
      return $r('app.string.access_control_summary_blocked', this.settings.excludedApplications.length);
    }
    return $r('app.string.access_control_mode_off');
  }

  private selectStack(index: number): void {
    const stack = TUN_STACKS[index];
    if (stack === undefined || stack === this.settings.stack || !this.editable()) {
      return;
    }
    const next = this.settings.copy();
    next.stack = stack;
    this.save(next, false);
  }

  private setIPv6(isOn: boolean): void {
    const next = this.settings.copy();
    next.ipv6 = isOn;
    next.mtu = Math.max(next.mtu, minTunMtu(isOn));
    this.save(next, false);
  }

  private setDnsHijacking(isOn: boolean): void {
    const next = this.settings.copy();
    next.dnsHijacking = isOn;
    this.save(next, false);
  }

  private setBypassPrivateRoute(isOn: boolean): void {
    const next = this.settings.copy();
    next.bypassPrivateRoute = isOn;
    this.save(next, false);
  }

  private editorTitle(): ResourceStr {
    switch (this.editKind) {
      case NetworkEditor.Congestion: return $r('app.string.network_congestion');
      case NetworkEditor.Mtu: return 'MTU';
      case NetworkEditor.Routes: return $r('app.string.network_routes');
      case NetworkEditor.Exclusions: return $r('app.string.network_exclusions');
    }
  }

  private openEditor(kind: NetworkEditor, draft: string = ''): void {
    this.editKind = kind;
    this.draft = draft;
    this.editError = '';
    this.editing = true;
  }

  private chooseCongestion(option: string): void {
    const next = this.settings.copy();
    next.congestionController = option;
    this.save(next, true);
  }

  private saveEditor(): void {
    const next = this.settings.copy();
    if (this.editKind === NetworkEditor.Mtu) {
      next.mtu = /^\d{3,4}$/.test(this.draft.trim()) ? Number(this.draft) : 0;
    } else {
      const entries = this.draft.split(/\s+/).filter((entry: string): boolean => entry !== '');
      if (this.editKind === NetworkEditor.Routes) {
        next.routeAddress = entries;
      } else {
        next.routeExcludeAddress = entries;
      }
    }
    this.save(next, true);
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.network_title') })
  }

  @Builder
  Rule() {
    Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
  }

  @Builder
  VpnSwitch() {
    NetworkToggleRow({
      label: $r('app.string.network_vpn'),
      checked: this.conn.intent === 'started' || this.conn.vpnCreated,
      available: !this.conn.busy && !this.saving &&
        (this.conn.intent === 'started' || this.conn.vpnCreated || (!this.loading && !this.loadFailed)),
      onToggle: (isOn: boolean): void => { this.changeVpn(isOn); }
    })
  }

  // 依 ADR-0020 隐藏 HarmonyOS VpnConfig 不支持的系统代理与绕过域名占位行。
  @Builder
  VpnRows() {
    NetworkToggleRow({
      label: $r('app.string.network_bypass_private'),
      checked: this.settings.bypassPrivateRoute,
      available: this.editable(),
      onToggle: (isOn: boolean): void => this.setBypassPrivateRoute(isOn)
    })
    this.Rule()
    NetworkToggleRow({
      label: $r('app.string.network_ipv6'),
      checked: this.settings.ipv6,
      available: this.editable(),
      onToggle: (isOn: boolean): void => this.setIPv6(isOn)
    })
    this.Rule()
    NetworkToggleRow({
      label: $r('app.string.network_dns_hijacking'),
      checked: this.settings.dnsHijacking,
      available: this.editable(),
      onToggle: (isOn: boolean): void => this.setDnsHijacking(isOn)
    })
    this.Rule()
    ListRow({
      title: $r('app.string.access_control_title'),
      value: this.accessControlSummary(),
      onTap: (): void => this.onOpenAccessControl()
    })
    .enabled(!this.saving)
  }

  @Builder
  TunAdvancedRows() {
    this.Rule()
    ListRow({
      title: 'MTU',
      value: this.settings.mtu.toString(),
      onTap: (): void => this.openEditor(NetworkEditor.Mtu, this.settings.mtu.toString())
    })
    .enabled(this.editable())
    if (this.settings.stack === 'mips') {
      this.Rule()
      ListRow({
        title: $r('app.string.network_congestion'),
        value: this.settings.congestionController,
        onTap: (): void => this.openEditor(NetworkEditor.Congestion)
      })
      .enabled(this.editable())
    }
    this.Rule()
    ListRow({
      title: $r('app.string.network_routes'),
      value: this.settings.routeAddress.length > 0 ?
        this.settings.routeAddress.length.toString() : $r('app.string.network_value_default'),
      onTap: (): void => this.openEditor(NetworkEditor.Routes, this.settings.routeAddress.join('\n'))
    })
    .enabled(this.editable())
    this.Rule()
    ListRow({
      title: $r('app.string.network_exclusions'),
      value: this.settings.routeExcludeAddress.length > 0 ?
        this.settings.routeExcludeAddress.length.toString() : $r('app.string.network_value_none'),
      onTap: (): void => this.openEditor(NetworkEditor.Exclusions, this.settings.routeExcludeAddress.join('\n'))
    })
    .enabled(this.editable())
  }

  @Builder
  TunRows() {
    Column({ space: 10 }) {
      Text($r('app.string.network_stack'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
      CapsuleSeg({
        options: STACK_OPTIONS,
        selectedIndex: this.stackIndex(),
        reduceMotion: this.reduceMotion,
        onSelect: (index: number): void => this.selectStack(index)
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .enabled(this.editable())

    this.Rule()
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text($r('app.string.network_advanced'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .fontColor($r('sys.color.font_primary'))
          if (!this.advancedOpen) {
            Text($r('app.string.network_advanced_hint'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        SymbolIcon({ symbol: this.advancedOpen ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'), iconSize: 15, iconColor: $r('sys.color.icon_secondary') })
      }
      .width('100%')
      .constraintSize({ minHeight: 56 })
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(0)
    .borderRadius(0)
    .backgroundColor(Color.Transparent)
    .onClick((): void => { this.advancedOpen = !this.advancedOpen; })

    InlineExpand({
      expanded: this.advancedOpen,
      reduceMotion: this.reduceMotion,
      content: (): void => this.TunAdvancedRows()
    })
  }

  @Builder
  Editor() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.editKind === NetworkEditor.Congestion) {
          ForEach(TUN_CONGESTION_CONTROLLERS, (option: string) => {
            ListRow({
              title: option,
              chevron: false,
              trailingIcon: option === this.settings.congestionController ? $r('sys.symbol.checkmark') : undefined,
              onTap: (): void => this.chooseCongestion(option)
            })
            .enabled(this.editable())
          }, (option: string): string => option)
        } else {
          if (this.editKind === NetworkEditor.Mtu) {
            TextInput({
              text: this.draft,
              placeholder: $r('app.string.network_mtu_range', minTunMtu(this.settings.ipv6), MAX_TUN_MTU)
            })
              .type(InputType.Number)
              .maxLength(4)
              .onChange((input: string): void => { this.draft = input; this.editError = ''; })
          } else {
            Text($r('app.string.network_route_hint'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontColor($r('sys.color.font_secondary'))
            TextArea({ text: this.draft, placeholder: '192.0.2.0/24\n2001:db8::/32' })
              .maxLength(4096)
              .height(160)
              .onChange((input: string): void => { this.draft = input; this.editError = ''; })
          }
          Row({ space: 12 }) {
            Button($r('app.string.action_cancel'))
              .buttonStyle(ButtonStyleMode.NORMAL)
              .layoutWeight(1)
              .enabled(!this.saving)
              .onClick((): void => { this.editing = false; })
            Button($r('app.string.action_save'))
              .layoutWeight(1)
              .enabled(this.editable())
              .onClick((): void => this.saveEditor())
          }
          .width('100%')
        }
        if (this.editError !== '') {
          Text(this.editError)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .fontColor($r('app.color.status_error'))
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 12, bottom: 24 })
    }
    .align(Alignment.Top)
    .scrollBar(BarState.Auto)
  }

  build() {
    ScrollDestination({
      heading: (): void => this.HeaderTitle(),
      pageShown: (): void => { this.active = true; this.load(); },
      pageHidden: (): void => { this.active = false; }
    }) {
      Scroll() {
        Column({ space: 16 }) {
          if (this.loadFailed) {
            Button($r('app.string.network_load_retry'))
              .enabled(!this.loading)
              .onClick((): void => { this.load(); })
          }
          SettingsSection({ rows: (): void => this.VpnSwitch() })
          SettingsSection({
            heading: 'VPN',
            rows: (): void => this.VpnRows()
          })
          SettingsSection({
            heading: 'TUN',
            footer: $r('app.string.network_applies_on_connect'),
            rows: (): void => this.TunRows()
          })
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 16, bottom: 28 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
      .bindSheet($$this.editing, this.Editor, {
        title: { title: this.editorTitle() },
        height: this.editKind === NetworkEditor.Routes || this.editKind === NetworkEditor.Exclusions ?
          SheetSize.LARGE : SheetSize.MEDIUM,
        preferType: SheetType.BOTTOM,
        showClose: true,
        systemMaterial: this.appStyle.sheetMaterial()
      })
    }
  }
}

@ComponentV2
struct NetworkToggleRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require label: Resource;
  @Param checked: boolean = false;
  @Param available: boolean = true;
  @Event onToggle: (isOn: boolean) => void = () => {};

  build() {
    Row({ space: 12 }) {
      Text(this.label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontColor(this.available ? $r('sys.color.font_primary') : $r('sys.color.font_secondary'))
        .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.checked })
        .accessibilityText(this.label)
        .selectedColor(this.appStyle.palette.brand)
        .enabled(this.available)
        .onChange((isOn: boolean): void => this.onToggle(isOn))
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16 })
  }
}
