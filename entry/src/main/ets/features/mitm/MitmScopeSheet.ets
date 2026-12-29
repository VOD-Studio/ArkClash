import { MitmScope } from '../../client/MitmScope';
import { MitmSettings } from '../../client/MitmSettings';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ListRow } from '../../components/ListRow';
import { ScrollSheet } from '../../components/ScrollSheet';
import { NoteCard, SHEET_CARD_RADIUS } from '../../components/SheetParts';
import { PAGE_GUTTER } from '../../components/Theme';
import { MitmEditKind } from './MitmEditor';

@ComponentV2
export struct MitmScopeSheet {
  @Param @Require scope: MitmScope;
  @Param @Require settings: MitmSettings;
  @Event onEdit: (kind: MitmEditKind) => void = (_kind: MitmEditKind): void => {};
  @Event onOverview: () => void = (): void => {};
  @Event onClose: () => void = (): void => {};
  @Local private appStyle: AppearanceState = appAppearance;
  private readonly scroller: Scroller = new Scroller();

  private status(enabled: boolean, targets: boolean, ports: string[]): ResourceStr {
    if (!enabled) { return $r('app.string.tools_state_off'); }
    if (ports.length === 0) { return $r('app.string.mitm_scope_no_ports'); }
    if (!targets) { return $r('app.string.mitm_scope_unset'); }
    return $r('app.string.mitm_scope_ports', ports.join(', '));
  }

  private filterStatus(): ResourceStr {
    if (this.scope.filterEmpty) { return $r('app.string.mitm_scope_filter_empty'); }
    return this.scope.filterActive ? $r('app.string.mitm_scope_filtered') : $r('app.string.mitm_scope_all');
  }

  build() {
    ScrollSheet({
      heading: $r('app.string.mitm_scope_title'), scroller: this.scroller,
      dragBar: false, showClose: true, onClose: (): void => this.onClose()
    }) {
      Scroll(this.scroller) {
        Column({ space: 12 }) {
          Column() {
            ListRow({
              title: $r('app.string.mitm_domains_title'), icon: $r('sys.symbol.link'),
              subtitle: this.status(this.scope.tlsEnabled, this.scope.tlsTargets, this.scope.tlsPorts),
              onTap: (): void => this.onEdit('domains')
            })
            Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
            ListRow({
              title: $r('app.string.mitm_cfg_tls_title'), icon: $r('sys.symbol.lock_shield'),
              value: this.scope.tlsEnabled ? $r('app.string.mitm_state_on') : $r('app.string.tools_state_off'),
              onTap: (): void => this.onEdit('tls')
            })
            Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
            ListRow({
              title: $r('app.string.mitm_cfg_http_title'), iconName: 'network',
              subtitle: this.scope.httpTargets && !this.scope.includePlaintext ?
                $r('app.string.mitm_scope_skip_http') :
                this.status(this.scope.httpEnabled, this.scope.httpTargets, this.scope.httpPorts),
              onTap: (): void => this.onEdit('httpEngine')
            })
            Divider().color(this.appStyle.palette.divider).margin({ left: 54 })
            ListRow({
              title: $r('app.string.mitm_cfg_capture_title'), iconName: 'memory', subtitle: this.filterStatus(),
              onTap: (): void => this.onEdit('capture')
            })
          }
          .width('100%')
          .backgroundColor(this.appStyle.palette.cardBackground)
          .borderRadius(SHEET_CARD_RADIUS)
          .clip(true)
          NoteCard({ icon: $r('sys.symbol.info_circle'), text: this.settings.enabled ?
            $r('app.string.mitm_scope_hint') : $r('app.string.mitm_scope_unmanaged') })
          ListRow({
            title: $r('app.string.mitm_scope_overview'), icon: $r('sys.symbol.lock_shield'),
            onTap: (): void => this.onOverview()
          })
            .backgroundColor(this.appStyle.palette.cardBackground)
            .borderRadius(SHEET_CARD_RADIUS)
            .clip(true)
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, bottom: 28 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }
}
