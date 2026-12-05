export type WidgetAction = 'open' | 'start' | 'stop' | 'refresh' | 'lanOn' | 'lanOff' | 'busy';

export function vpnControl(formId: string, state: string, vpnAction: string): WidgetAction {
  if (vpnAction === 'busy') {
    return 'busy';
  }
  if (formId === '' || vpnAction === 'open') {
    return 'open';
  }
  if (vpnAction === 'refresh') {
    return 'refresh';
  }
  if (state !== 'unknown' && (vpnAction === 'start' || vpnAction === 'stop')) {
    return vpnAction;
  }
  return 'open';
}

export function lanControl(formId: string, state: string, lan: string): WidgetAction {
  if (formId === '' || state === 'unknown') {
    return 'open';
  }
  switch (lan) {
    case 'on':
    case 'waiting':
      return 'lanOff';
    case 'off':
      return 'lanOn';
    default:
      return 'open';
  }
}

function actionLabel(action: WidgetAction, openLabel: Resource): Resource {
  switch (action) {
    case 'start': return $r('app.string.widget_vpn_start');
    case 'stop': return $r('app.string.widget_vpn_stop');
    case 'lanOn': return $r('app.string.widget_lan_enable');
    case 'lanOff': return $r('app.string.widget_lan_disable');
    case 'refresh': return $r('app.string.widget_refresh');
    case 'busy': return $r('app.string.widget_busy');
    default: return openLabel;
  }
}

function stateLabel(state: string): Resource {
  switch (state) {
    case 'off': return $r('app.string.status_disconnected');
    case 'on': return $r('app.string.status_connected');
    case 'busy': return $r('app.string.widget_busy');
    case 'paused': return $r('app.string.dash_paused');
    case 'proxy': return $r('app.string.widget_proxy_only');
    case 'failed': return $r('app.string.widget_failed');
    default: return $r('app.string.live_status_core_unknown');
  }
}

function stateColor(state: string): Resource {
  switch (state) {
    case 'on': return $r('app.color.status_connected');
    case 'failed': return $r('app.color.status_error');
    case 'busy':
    case 'paused': return $r('app.color.warning');
    case 'proxy': return $r('app.color.widget_brand');
    default: return $r('app.color.status_idle');
  }
}

@Component
export struct WidgetButton {
  @Prop formId: string = '';
  @Prop action: WidgetAction = 'open';
  @Prop available: boolean = true;
  @Prop primary: boolean = false;
  @Prop iconOnly: boolean = false;
  @Prop openLabel: Resource = $r('app.string.widget_open');

  private active(): boolean {
    return this.action === 'open' || (this.available && this.action !== 'busy' && this.formId !== '');
  }

  private activate(): void {
    if (!this.active()) {
      return;
    }
    if (this.action === 'open') {
      postCardAction(this, { action: 'router', abilityName: 'EntryAbility' });
    } else {
      postCardAction(this, {
        action: 'call',
        abilityName: 'WidgetActionAbility',
        params: { method: 'desktopWidget', formId: this.formId, command: this.action }
      });
    }
  }

  build() {
    Button({ type: this.iconOnly ? ButtonType.Circle : ButtonType.Capsule }) {
      if (this.iconOnly) {
        SymbolGlyph($r('sys.symbol.arrow_2_circlepath'))
          .fontSize(20)
          .fontColor([$r('app.color.widget_brand')])
      } else {
        Text(actionLabel(this.action, this.openLabel))
          .fontSize(14)
          .minFontSize(11)
          .maxFontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.primary ? $r('app.color.widget_on_brand') : $r('app.color.widget_brand'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width(this.iconOnly ? 36 : '100%')
    .height(36)
    .padding(this.iconOnly ? 0 : 6)
    .backgroundColor(this.iconOnly ? Color.Transparent :
      (this.primary ? $r('app.color.widget_brand') : $r('app.color.widget_tile')))
    .enabled(this.active())
    .accessibilityText(actionLabel(this.action, this.openLabel))
    .onClick((): void => { this.activate(); })
  }
}

@Component
export struct WidgetHeader {
  @Prop title: Resource = $r('app.string.dash_vpn');
  @Prop state: string = '';
  @Prop formId: string = '';
  @Prop refresh: boolean = false;

  build() {
    Row({ space: 6 }) {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 3 }) {
          Text(this.title)
            .fontSize(16)
            .minFontSize(12)
            .maxFontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(12)
            .fontColor([$r('sys.color.icon_secondary')])
        }
      }
      .height(36)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .accessibilityText($r('app.string.widget_open'))
      .onClick((): void => { postCardAction(this, { action: 'router', abilityName: 'EntryAbility' }); })
      Blank().layoutWeight(1)
      if (this.state !== '') {
        Text(stateLabel(this.state))
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .flexShrink(1)
      }
      if (this.refresh) {
        WidgetButton({ formId: this.formId, action: 'refresh', iconOnly: true })
      }
    }
    .width('100%')
  }
}

@Component
export struct WidgetControlCard {
  @Prop title: Resource = $r('app.string.dash_vpn');
  @Prop formId: string = '';
  @Prop vpn: WidgetAction = 'open';
  @Prop sharing: WidgetAction = 'open';
  @Prop state: string = '';
  @Prop showSharing: boolean = false;
  @Prop allowSharing: boolean = false;
  @Prop refresh: boolean = false;
  @BuilderParam content: () => void;

  build() {
    Column() {
      WidgetHeader({ title: this.title, state: this.state, formId: this.formId, refresh: this.refresh })
      this.content()
      Row({ space: 8 }) {
        if (this.showSharing) {
          WidgetButton({ action: this.sharing, formId: this.formId, available: this.allowSharing, primary: true,
            openLabel: $r('app.string.widget_manage_sharing') })
            .layoutWeight(1)
        }
        WidgetButton({ action: this.vpn, formId: this.formId, primary: !this.showSharing })
          .layoutWeight(1)
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: this.showSharing ? 16 : 12, right: this.showSharing ? 16 : 12, top: 8, bottom: 12 })
    .backgroundColor($r('app.color.widget_surface'))
  }
}

@Component
export struct WidgetVpnStatus {
  @Prop state: string = 'unknown';

  build() {
    Row({ space: 6 }) {
      Circle({ width: 7, height: 7 }).fill(stateColor(this.state))
      Text(stateLabel(this.state))
        .fontColor($r('sys.color.font_primary'))
        .fontSize(21)
        .minFontSize(14)
        .maxFontSize(21)
        .fontWeight(FontWeight.Bold)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
  }
}
