import { common } from '@kit.AbilityKit';
import { Connection, connection } from '../../client/Connection';
import { peekVpnNetworkSettings, readVpnNetworkSettings, saveVpnNetworkSettings } from '../../client/VpnNetworkSettings';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { DestinationTitle } from '../../components/DestinationTitle';
import { ExpandChevron, InlineExpand } from '../../components/InlineExpand';
import { ListRow } from '../../components/ListRow';
import { ScrollDestination } from '../../components/ScrollDestination';
import { PrimaryButton, SecondaryButton, SHEET_CARD_RADIUS, SheetTitleBar } from '../../components/SheetParts';
import { PAGE_GUTTER } from '../../components/Theme';
import { ValueDropdownOption, ValueDropdownRow } from '../../components/ValueDropdown';
import { adaptiveSheet, sheetKeyboardBottom, WindowInsets, windowInsets } from '../../components/WindowInsets';
import {
  DEFAULT_TUN_IPV4_CIDR, DEFAULT_TUN_IPV6_CIDR, MAX_ROUTE_ENTRIES, MAX_TUN_MTU, minTunMtu,
  TUN_CONGESTION_CONTROLLERS, VpnNetworkSettings
} from '../../shared/VpnNetwork';
import { SettingsSection } from './SettingsSection';

enum NetworkEditor {
  Mtu,
  Inet4Address,
  Inet6Address,
  Routes,
  Exclusions
}

const NETWORK_SINGLE_INPUT_ID = 'network-single-input';
const CONGESTION_OPTIONS: ValueDropdownOption[] = TUN_CONGESTION_CONTROLLERS.map(
  (algorithm: string): ValueDropdownOption => ({ key: algorithm, label: algorithm })
);

@ComponentV2
export struct NetworkPage {
  @Param foreground: boolean = true;
  @Param reduceMotion: boolean = false;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private insets: WindowInsets = windowInsets();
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
      this.settings = peekVpnNetworkSettings() ?? next;
      if (inEditor) {
        this.editing = false;
      }
      if (this.conn.connected) {
        this.toast($r('app.string.network_reconnect'));
      }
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
      case 'invalid_ipv4_address': return $r('app.string.network_invalid_ipv4_address');
      case 'invalid_ipv6_address': return $r('app.string.network_invalid_ipv6_address');
      case 'ipv4_address_no_room': return $r('app.string.network_ipv4_address_no_room');
      case 'ipv6_address_no_room': return $r('app.string.network_ipv6_address_no_room');
      case 'invalid_cidr': return $r('app.string.network_invalid_cidr');
      case 'too_many_entries': return $r('app.string.network_route_limit', MAX_ROUTE_ENTRIES);
      case 'too_many_routes': return $r('app.string.network_route_expansion');
      case 'empty_trusted_apps': return $r('app.string.access_control_empty_trusted');
      default: return $r('app.string.network_save_failed');
    }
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

  private selectCongestion(algorithm: string): void {
    if (algorithm === this.settings.congestionController || !this.editable()) {
      return;
    }
    const next = this.settings.copy();
    next.congestionController = algorithm;
    this.save(next, false);
  }

  private isSingleLineEditor(): boolean {
    return this.editKind === NetworkEditor.Mtu ||
      this.editKind === NetworkEditor.Inet4Address ||
      this.editKind === NetworkEditor.Inet6Address;
  }

  private editorTitle(): ResourceStr {
    switch (this.editKind) {
      case NetworkEditor.Mtu: return 'MTU';
      case NetworkEditor.Inet4Address: return $r('app.string.network_ipv4_address');
      case NetworkEditor.Inet6Address: return $r('app.string.network_ipv6_address');
      case NetworkEditor.Routes: return $r('app.string.network_routes');
      case NetworkEditor.Exclusions: return $r('app.string.network_exclusions');
    }
  }

  private editorSubheading(): ResourceStr {
    switch (this.editKind) {
      case NetworkEditor.Mtu: return '';
      case NetworkEditor.Inet4Address: return $r('app.string.network_address_hint', DEFAULT_TUN_IPV4_CIDR);
      case NetworkEditor.Inet6Address: return $r('app.string.network_address_hint', DEFAULT_TUN_IPV6_CIDR);
      case NetworkEditor.Routes:
      case NetworkEditor.Exclusions: return $r('app.string.network_route_hint');
    }
  }

  private editorPlaceholder(): ResourceStr {
    switch (this.editKind) {
      case NetworkEditor.Mtu: return $r('app.string.network_mtu_range', minTunMtu(this.settings.ipv6), MAX_TUN_MTU);
      case NetworkEditor.Inet4Address: return DEFAULT_TUN_IPV4_CIDR;
      case NetworkEditor.Inet6Address: return DEFAULT_TUN_IPV6_CIDR;
      default: return '';
    }
  }

  private openEditor(kind: NetworkEditor, draft: string = ''): void {
    this.editKind = kind;
    this.draft = draft;
    this.editError = '';
    this.editing = true;
  }

  private saveEditor(): void {
    const next = this.settings.copy();
    if (this.editKind === NetworkEditor.Mtu) {
      next.mtu = /^\d{3,4}$/.test(this.draft.trim()) ? Number(this.draft) : 0;
    } else if (this.editKind === NetworkEditor.Inet4Address) {
      next.inet4Address = this.draft.trim();
    } else if (this.editKind === NetworkEditor.Inet6Address) {
      next.inet6Address = this.draft.trim();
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
    ListRow({
      title: $r('app.string.network_ipv4_address'),
      value: this.settings.inet4Address !== '' ? this.settings.inet4Address : $r('app.string.network_value_default'),
      onTap: (): void => this.openEditor(NetworkEditor.Inet4Address, this.settings.inet4Address)
    })
    .enabled(this.editable())
    this.Rule()
    NetworkToggleRow({
      label: $r('app.string.network_ipv6'),
      checked: this.settings.ipv6,
      available: this.editable(),
      onToggle: (isOn: boolean): void => this.setIPv6(isOn)
    })
    this.Rule()
    ListRow({
      title: $r('app.string.network_ipv6_address'),
      value: this.settings.inet6Address !== '' ? this.settings.inet6Address : $r('app.string.network_value_default'),
      onTap: (): void => this.openEditor(NetworkEditor.Inet6Address, this.settings.inet6Address)
    })
    .opacity(this.settings.ipv6 ? 1 : 0.45)
    .enabled(this.editable() && this.settings.ipv6)
    this.Rule()
    NetworkToggleRow({
      label: $r('app.string.network_dns_hijacking'),
      checked: this.settings.dnsHijacking,
      available: this.editable(),
      onToggle: (isOn: boolean): void => this.setDnsHijacking(isOn)
    })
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
    ListRow({ title: $r('app.string.network_stack'), value: 'tcpip', chevron: false })
    this.Rule()
    ValueDropdownRow({
      title: $r('app.string.network_congestion'),
      options: CONGESTION_OPTIONS,
      selectedKey: this.settings.congestionController,
      available: this.editable(),
      motionEnabled: !this.reduceMotion,
      onSelect: (algorithm: string): void => this.selectCongestion(algorithm)
    })
    this.Rule()
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 12 }) {
        Text($r('app.string.network_advanced'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
        Text($r('app.string.network_advanced_hint'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
          .opacity(this.advancedOpen ? 0 : 1)
          .animation(this.reduceMotion ? { duration: 0 } : { duration: 160, curve: Curve.EaseOut })
        ExpandChevron({ expanded: this.advancedOpen, reduceMotion: this.reduceMotion, iconSize: 15 })
      }
      .width('100%')
      .constraintSize({ minHeight: 56 })
      .padding({ left: 16, right: 16 })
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
    Column({ space: 14 }) {
      SheetTitleBar({
        heading: this.editorTitle(),
        subheading: this.editorSubheading(),
        closable: !this.saving,
        onClose: (): void => { this.editing = false; }
      })
      if (this.isSingleLineEditor()) {
        TextInput({
          text: this.draft,
          placeholder: this.editorPlaceholder()
        })
          .id(NETWORK_SINGLE_INPUT_ID)
          .defaultFocus(true)
          .type(this.editKind === NetworkEditor.Mtu ? InputType.Number : InputType.Normal)
          .maxLength(this.editKind === NetworkEditor.Mtu ? 4 : 49)
          .fontFamily('monospace')
          .fontSize(16)
          .height(48)
          .borderRadius(14)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .caretColor(this.appStyle.palette.brand)
          .onAppear((): void => {
            this.getUIContext().getFocusController().requestFocus(NETWORK_SINGLE_INPUT_ID);
          })
          .onChange((input: string): void => { this.draft = input; this.editError = ''; })
          .onSubmit((): void => { this.saveEditor(); })
      } else {
        TextArea({ text: this.draft, placeholder: '192.0.2.0/24\n2001:db8::/32' })
          .fontFamily('monospace')
          .fontSize(14)
          .maxLength(4096)
          .height(180)
          .borderRadius(SHEET_CARD_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .caretColor(this.appStyle.palette.brand)
          .onChange((input: string): void => { this.draft = input; this.editError = ''; })
      }
      if (this.editError !== '') {
        Text(this.editError)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
      Row({ space: 10 }) {
        SecondaryButton({
          label: $r('app.string.action_cancel'),
          onPress: (): void => { if (!this.saving) { this.editing = false; } }
        }).layoutWeight(1)
        PrimaryButton({
          label: $r('app.string.action_save'),
          busy: this.saving,
          available: this.editable(),
          onPress: (): void => this.saveEditor()
        }).layoutWeight(1)
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({
      left: PAGE_GUTTER,
      right: PAGE_GUTTER,
      top: 20,
      bottom: this.isSingleLineEditor() ? sheetKeyboardBottom(this.getUIContext(), this.insets) : 24
    })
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
      .bindSheet($$this.editing, this.Editor, adaptiveSheet({
        scrollSizeMode: ScrollSizeMode.CONTINUOUS,
        height: SheetSize.FIT_CONTENT,
        showClose: false,
        keyboardAvoidMode: this.isSingleLineEditor() ?
          SheetKeyboardAvoidMode.NONE : SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
        systemMaterial: this.appStyle.sheetMaterial()
      }))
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
        .fontWeight(FontWeight.Medium)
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
