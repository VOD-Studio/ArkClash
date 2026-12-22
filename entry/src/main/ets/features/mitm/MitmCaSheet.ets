import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { IllustratedEmpty } from '../../components/IllustratedEmpty';
import { ScrollSheet } from '../../components/ScrollSheet';
import {
  ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, SecondaryButton, sectionTransition,
  SHEET_CARD_RADIUS, SheetHeader, SheetOptionCard, SheetOptionItem
} from '../../components/SheetParts';
import { SymbolIcon } from '../../components/SymbolIcon';
import { PAGE_GUTTER } from '../../components/Theme';
import { MitmPinningBypass, MitmPinningEvent } from '../../client/Mitm';
import { formatCaptureClock, formatGroupedFingerprint, formatRemainingSeconds, formatShortFingerprint } from './MitmLabels';

/** Root CA 证书导出、指纹核对与鸿蒙安装指引抽屉。 */
@ComponentV2
export struct MitmCaSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param fingerprint: string | null = null;
  @Param leafCacheSize: number = 0;
  @Param canExport: boolean = false;
  @Param canRegenerate: boolean = false;
  @Param busy: boolean = false;
  @Param reduceMotion: boolean = true;
  @Event onCopyFingerprint: () => void = (): void => {};
  @Event onExport: (format: 'pem' | 'der') => void = (_format: 'pem' | 'der'): void => {};
  @Event onRegenerate: () => void = (): void => {};
  @Event onClose: () => void = (): void => {};
  @Local private entered: boolean = false;
  @Local private copied: boolean = false;
  @Local private copyTick: number = 0;
  @Local private confirmRotate: boolean = false;
  private readonly scroller: Scroller = new Scroller();
  private readonly copyEffect: ReplaceSymbolEffect = new ReplaceSymbolEffect(EffectScope.WHOLE);
  private copyTimer: number = -1;

  aboutToAppear(): void {
    this.entered = this.reduceMotion;
  }

  aboutToDisappear(): void {
    if (this.copyTimer !== -1) {
      clearTimeout(this.copyTimer);
      this.copyTimer = -1;
    }
  }

  private triggerCopy(): void {
    if (this.fingerprint === null || this.fingerprint === '') {
      return;
    }
    this.onCopyFingerprint();
    if (!this.copied) {
      this.copied = true;
      if (!this.reduceMotion) { this.copyTick++; }
    }
    if (this.copyTimer !== -1) { clearTimeout(this.copyTimer); }
    this.copyTimer = setTimeout((): void => {
      this.copyTimer = -1;
      if (this.copied) {
        this.copied = false;
        if (!this.reduceMotion) { this.copyTick++; }
      }
    }, 1600);
  }

  private exportOptions(): SheetOptionItem[] {
    const items: SheetOptionItem[] = [
      {
        key: 'pem',
        title: $r('app.string.mitm_ca_export_pem'),
        subtitle: $r('app.string.mitm_ca_export_pem_hint'),
        icon: $r('sys.symbol.doc_plaintext')
      },
      {
        key: 'der',
        title: $r('app.string.mitm_ca_export_der'),
        subtitle: $r('app.string.mitm_ca_export_der_hint'),
        icon: $r('sys.symbol.doc_text')
      }
    ];
    if (this.canRegenerate) {
      items.push({
        key: 'rotate',
        title: $r('app.string.mitm_ca_regenerate'),
        subtitle: $r('app.string.mitm_ca_regenerate_hint'),
        icon: $r('sys.symbol.arrow_2_circlepath'),
        danger: true
      });
    }
    return items;
  }

  @Builder
  private StepRow(step: string, text: ResourceStr) {
    Row({ space: 12 }) {
      Stack() {
        Text(step)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontWeight(700)
          .fontFeature('"tnum" on')
          .fontColor(this.appStyle.palette.brand)
      }
      .width(24)
      .height(24)
      .borderRadius(12)
      .backgroundColor(this.appStyle.palette.brandSoft)

      Text(text)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(14)
        .lineHeight(20)
        .fontColor($r('sys.color.font_primary'))
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  build() {
    ScrollSheet({
      heading: $r('app.string.mitm_ca_title'),
      subheading: this.fingerprint !== null ? `SHA-256 · ${formatShortFingerprint(this.fingerprint)}` : '',
      dragBar: false,
      showClose: true,
      closable: !this.busy,
      scroller: this.scroller,
      onClose: (): void => this.onClose()
    }) {
      Scroll(this.scroller) {
        Column({ space: 14 }) {
          // 指纹与状态卡
          Column({ space: 10 }) {
            Row({ space: 10 }) {
              Text($r('app.string.mitm_ca_fingerprint_label'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('sys.color.font_secondary'))
                .layoutWeight(1)
              if (this.fingerprint !== null && this.fingerprint !== '') {
                Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                  Row({ space: 5 }) {
                    SymbolGlyph(this.copied ? $r('sys.symbol.checkmark') : $r('sys.symbol.rectangle_on_rectangle'))
                      .fontSize(14)
                      .fontColor([this.copied ? $r('app.color.status_connected') : this.appStyle.palette.brand])
                      .symbolEffect(this.copyEffect, this.copyTick)
                    Text(this.copied ? $r('app.string.copied') : $r('app.string.mitm_action_copy'))
                      .fontFamily(this.appStyle.fontFamily)
                      .fontSize(12.5)
                      .fontWeight(600)
                      .fontColor(this.copied ? $r('app.color.status_connected') : this.appStyle.palette.brand)
                  }
                  .padding({ left: 10, right: 10 })
                }
                .height(28)
                .backgroundColor(this.copied ? $r('app.color.success_soft') : this.appStyle.palette.brandSoft)
                .onClick((): void => this.triggerCopy())
              }
            }
            .width('100%')

            Text(formatGroupedFingerprint(this.fingerprint))
              .fontFamily('monospace')
              .fontSize(13)
              .lineHeight(20)
              .fontColor($r('sys.color.font_primary'))
              .width('100%')
              .padding(12)
              .borderRadius(12)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .onClick((): void => this.triggerCopy())

            Text($r('app.string.mitm_ca_cache_meta', this.leafCacheSize))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12.5)
              .fontFeature('"tnum" on')
              .fontColor($r('sys.color.font_secondary'))
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .borderRadius(SHEET_CARD_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .opacity(this.entered ? 1 : 0)
          .translate({ y: this.entered ? 0 : ENTER_OFFSET })
          .animation(enterMotion(!this.reduceMotion, 0))

          // 导出与重置选项卡
          Column({ space: 10 }) {
            if (this.canExport) {
              SheetOptionCard({
                options: this.exportOptions(),
                interactive: !this.busy,
                onSelect: (key: string): void => {
                  if (key === 'pem') {
                    this.onExport('pem');
                  } else if (key === 'der') {
                    this.onExport('der');
                  } else if (key === 'rotate') {
                    this.confirmRotate = true;
                  }
                }
              })
            } else {
              NoteCard({
                icon: $r('sys.symbol.info_circle'),
                text: $r('app.string.mitm_ca_enable_first')
              })
            }

            if (this.confirmRotate) {
              Column({ space: 10 }) {
                NoteCard({
                  icon: $r('sys.symbol.exclamationmark_triangle'),
                  text: $r('app.string.mitm_ca_regenerate_confirm'),
                  error: true
                })
                Row({ space: 10 }) {
                  SecondaryButton({
                    label: $r('app.string.action_cancel'),
                    available: !this.busy,
                    onPress: (): void => { this.confirmRotate = false; }
                  })
                    .layoutWeight(1)
                  PrimaryButton({
                    label: $r('app.string.mitm_ca_regenerate_action'),
                    busyLabel: $r('app.string.mitm_ca_regenerating'),
                    danger: true,
                    busy: this.busy,
                    onPress: (): void => {
                      this.onRegenerate();
                      this.confirmRotate = false;
                    }
                  })
                    .layoutWeight(1)
                }
                .width('100%')
              }
              .width('100%')
              .transition(sectionTransition(!this.reduceMotion))
            }
          }
          .width('100%')
          .opacity(this.entered ? 1 : 0)
          .translate({ y: this.entered ? 0 : ENTER_OFFSET })
          .animation(enterMotion(!this.reduceMotion, 1))

          // 鸿蒙安装指引三步卡
          Column({ space: 12 }) {
            Text($r('app.string.mitm_ca_guide_title'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontWeight(600)
              .fontColor($r('sys.color.font_primary'))
            this.StepRow('1', $r('app.string.mitm_ca_step_1'))
            this.StepRow('2', $r('app.string.mitm_ca_step_2'))
            this.StepRow('3', $r('app.string.mitm_ca_step_3'))
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .borderRadius(SHEET_CARD_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .opacity(this.entered ? 1 : 0)
          .translate({ y: this.entered ? 0 : ENTER_OFFSET })
          .animation(enterMotion(!this.reduceMotion, 2))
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
      .onAppear((): void => {
        this.entered = true;
      })
    }
  }
}

/** 证书固定（TLS Pinning）绕过与事件抽屉。 */
@ComponentV2
export struct MitmPinningSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param bypasses: MitmPinningBypass[] = [];
  @Param events: MitmPinningEvent[] = [];
  @Param reduceMotion: boolean = true;
  @Event onClose: () => void = (): void => {};
  private readonly scroller: Scroller = new Scroller();

  build() {
    ScrollSheet({
      heading: $r('app.string.mitm_pinning_title'),
      subheading: $r('app.string.mitm_pinning_subtitle', this.bypasses.length, this.events.length),
      dragBar: false,
      showClose: true,
      scroller: this.scroller,
      onClose: (): void => this.onClose()
    }) {
      Scroll(this.scroller) {
        Column({ space: 14 }) {
          if (this.bypasses.length === 0 && this.events.length === 0) {
            IllustratedEmpty({
              kind: 'empty',
              motion: !this.reduceMotion,
              heading: $r('app.string.mitm_pinning_empty_title'),
              hint: $r('app.string.mitm_pinning_empty_hint')
            })
          } else {
            if (this.bypasses.length > 0) {
              Text($r('app.string.mitm_pinning_active_bypasses'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('sys.color.font_secondary'))
                .padding({ left: 4 })
              Column() {
                ForEach(this.bypasses, (item: MitmPinningBypass, index: number): void => {
                  if (index > 0) {
                    Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
                  }
                  Row({ space: 10 }) {
                    SymbolIcon({ symbol: $r('sys.symbol.key_shield'), iconSize: 18, iconColor: $r('app.color.warning') })
                    Column({ space: 2 }) {
                      Text(item.host)
                        .fontFamily('monospace')
                        .fontSize(14)
                        .fontWeight(600)
                        .fontColor($r('sys.color.font_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(item.client_ip)
                        .fontFamily('monospace')
                        .fontSize(12)
                        .fontColor($r('sys.color.font_secondary'))
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    Text(formatRemainingSeconds(item.remaining_secs))
                      .fontFamily(this.appStyle.fontFamily)
                      .fontSize(12)
                      .fontWeight(600)
                      .fontFeature('"tnum" on')
                      .fontColor($r('app.color.warning'))
                      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                      .borderRadius(10)
                      .backgroundColor($r('app.color.warning_soft'))
                  }
                  .width('100%')
                  .padding({ left: 16, right: 16, top: 12, bottom: 12 })
                  .alignItems(VerticalAlign.Center)
                }, (item: MitmPinningBypass, index: number): string => `${index}:${item.host}:${item.client_ip}`)
              }
              .width('100%')
              .borderRadius(SHEET_CARD_RADIUS)
              .clip(true)
              .backgroundColor(this.appStyle.palette.cardBackground)
            }

            if (this.events.length > 0) {
              Text($r('app.string.mitm_pinning_recent_events'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('sys.color.font_secondary'))
                .padding({ left: 4, top: 4 })
              Column() {
                ForEach(this.events, (ev: MitmPinningEvent, index: number): void => {
                  if (index > 0) {
                    Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
                  }
                  Column({ space: 4 }) {
                    Row({ space: 8 }) {
                      Text(ev.host)
                        .fontFamily('monospace')
                        .fontSize(14)
                        .fontWeight(600)
                        .fontColor($r('sys.color.font_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                      Text(formatCaptureClock(ev.timestamp_unix_secs * 1000))
                        .fontFamily(this.appStyle.fontFamily)
                        .fontSize(12)
                        .fontFeature('"tnum" on')
                        .fontColor($r('sys.color.font_tertiary'))
                    }
                    .width('100%')

                    Row({ space: 8 }) {
                      Text(ev.alert)
                        .fontFamily(this.appStyle.fontFamily)
                        .fontSize(12.5)
                        .fontColor($r('sys.color.font_secondary'))
                        .maxLines(2)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                      if (ev.bypass_activated) {
                        Text($r('app.string.mitm_pinning_bypassed'))
                          .fontFamily(this.appStyle.fontFamily)
                          .fontSize(11)
                          .fontWeight(600)
                          .fontColor($r('app.color.warning'))
                          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                          .borderRadius(8)
                          .backgroundColor($r('app.color.warning_soft'))
                      }
                    }
                    .width('100%')
                  }
                  .width('100%')
                  .alignItems(HorizontalAlign.Start)
                  .padding({ left: 16, right: 16, top: 12, bottom: 12 })
                }, (ev: MitmPinningEvent, index: number): string => `${index}:${ev.timestamp_unix_secs}:${ev.host}`)
              }
              .width('100%')
              .borderRadius(SHEET_CARD_RADIUS)
              .clip(true)
              .backgroundColor(this.appStyle.palette.cardBackground)
            }
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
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

export { SheetHeader };
