import { curves, LengthMetrics } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { appearanceFade } from '../../components/AppearancePalette';
import { AppIcon } from '../../components/AppIcon';
import { AMBIENT_FRAME_RATE } from '../../components/Motion';
import { PressLight } from '../../components/PressLight';
import { uiResourceText } from '../../components/ResourceText';
import { SETTLE_SPRING } from '../../components/SheetParts';

@ComponentV2
struct MitmMetricTile {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require label: ResourceStr;
  @Param @Require figure: string;
  @Param @Require detail: ResourceStr;
  @Param dotColor: ResourceColor | undefined = undefined;
  @Param pulseDot: boolean = false;
  @Param reduceMotion: boolean = true;
  @Param activePage: boolean = false;
  @Event onTap: () => void = (): void => {};
  @Local private pressed: boolean = false;
  @Local private lightX: number = 0;
  @Local private lightY: number = 0;
  @Local private boxW: number = 0;
  @Local private boxH: number = 0;
  @Local private pulseOpacity: number = 1;
  private pulseGen: number = 0;

  aboutToAppear(): void {
    this.syncPulse();
  }

  aboutToDisappear(): void {
    this.stopPulse();
  }

  @Monitor('pulseDot', 'reduceMotion', 'activePage')
  syncPulse(): void {
    if (this.pulseDot && !this.reduceMotion && this.activePage) {
      const gen = ++this.pulseGen;
      this.getUIContext().animateTo({
        duration: 900,
        curve: Curve.EaseInOut,
        iterations: -1,
        playMode: PlayMode.Alternate,
        expectedFrameRateRange: AMBIENT_FRAME_RATE
      }, (): void => {
        if (gen === this.pulseGen) {
          this.pulseOpacity = 0.3;
        }
      });
    } else {
      this.stopPulse();
    }
  }

  private stopPulse(): void {
    ++this.pulseGen;
    if (this.pulseOpacity !== 1) {
      this.getUIContext().animateTo({ duration: 0 }, (): void => {
        this.pulseOpacity = 1;
      });
    }
  }

  @Builder
  private pressOverlay() {
    PressLight({
      on: this.pressed,
      pointX: this.lightX,
      pointY: this.lightY,
      cornerRadius: 14,
      reduceMotion: this.reduceMotion,
      boxWidth: this.boxW,
      boxHeight: this.boxH
    })
  }

  build() {
    Column({ space: 4 }) {
      Row({ space: 5 }) {
        if (this.dotColor !== undefined) {
          Row()
            .width(7)
            .height(7)
            .borderRadius(3.5)
            .backgroundColor(this.dotColor)
            .opacity(this.pulseOpacity)
        }
        Text(this.label)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .lineHeight(16)
          .fontWeight(500)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(VerticalAlign.Center)

      Text(this.figure)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(20)
        .lineHeight(25)
        .fontWeight(600)
        .fontFeature('"tnum" on')
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Text(this.detail)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(11.5)
        .lineHeight(15)
        .fontFeature('"tnum" on')
        .fontColor($r('sys.color.font_tertiary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(14)
    .backgroundColor(this.appStyle.palette.surfaceBlock)
    .clip(true)
    .onSizeChange((_old: SizeOptions, next: SizeOptions): void => {
      this.boxW = Number(next.width);
      this.boxH = Number(next.height);
    })
    .overlay(this.pressOverlay())
    .scale(this.pressed && !this.reduceMotion ? { x: 0.97, y: 0.97 } : { x: 1, y: 1 })
    .animation(this.reduceMotion ? { duration: 0 } : { curve: curves.springMotion(0.4, 0.7) })
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && event.touches.length > 0) {
        this.lightX = event.touches[0].x;
        this.lightY = event.touches[0].y;
        this.pressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick((): void => this.onTap())
  }
}

/** MITM 总览顶部状态主卡：24vp 圆角、启用态轻柔品牌微光、主开关与 3 格实时可点击指标。 */
@ComponentV2
export struct MitmStatusCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param coreReady: boolean = false;
  @Param mitmRuntimeOn: boolean = false;
  @Param managedOn: boolean = false;
  @Param saving: boolean = false;
  @Param captureOn: boolean = false;
  @Param needsScope: boolean = false;
  @Param recording: boolean = false;
  @Param captureCount: number = 0;
  @Param rewriteCount: number = 0;
  @Param rewriteHits: number = 0;
  @Param moduleCount: number = 0;
  @Param scriptCount: number = 0;
  @Param activePage: boolean = false;
  @Param reduceMotion: boolean = true;
  @Event onToggleManaged: (isOn: boolean) => void = (_isOn: boolean): void => {};
  @Event onOpenCaptures: () => void = (): void => {};
  @Event onOpenRewrites: () => void = (): void => {};
  @Event onOpenModules: () => void = (): void => {};

  private isVisuallyActive(): boolean {
    return this.mitmRuntimeOn || this.captureOn || (this.managedOn && !this.coreReady);
  }

  private statusLabel(): ResourceStr {
    if (!this.coreReady) {
      return this.managedOn ? $r('app.string.mitm_state_pending_core') : $r('app.string.mitm_state_offline');
    }
    if (this.needsScope) { return $r('app.string.mitm_scope_pending'); }
    if (this.mitmRuntimeOn) {
      return $r('app.string.mitm_state_running');
    }
    if (this.captureOn) {
      return $r('app.string.mitm_state_http_only');
    }
    return $r('app.string.mitm_state_off');
  }

  private statusDotColor(): ResourceColor {
    if (!this.coreReady) {
      return this.managedOn ? $r('app.color.warning') : $r('app.color.status_idle');
    }
    if (this.needsScope) { return $r('app.color.warning'); }
    if (this.mitmRuntimeOn || this.captureOn) {
      return $r('app.color.status_connected');
    }
    return $r('app.color.status_idle');
  }

  private statusSubtitle(): ResourceStr {
    if (!this.coreReady) {
      return this.managedOn ? $r('app.string.mitm_sub_pending_core') : $r('app.string.mitm_sub_offline');
    }
    if (this.mitmRuntimeOn) {
      return this.managedOn ? $r('app.string.mitm_sub_managed_active') : $r('app.string.mitm_sub_profile_active');
    }
    return $r('app.string.mitm_sub_inactive');
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 启用态柔和径向品牌光晕，关闭时淡出，严格跟随主题色板与明暗模式。
      Column()
        .width('100%')
        .height(140)
        .radialGradient({
          center: ['12%', '0%'],
          radius: '92%',
          colors: [
            [this.appStyle.palette.brandSoft, 0],
            [appearanceFade(this.appStyle.palette.brand), 1]
          ]
        })
        .opacity(this.isVisuallyActive() ? 1 : 0)
        .animation(this.reduceMotion ? { duration: 0 } : { duration: 320, curve: Curve.EaseOut })
        .hitTestBehavior(HitTestMode.None)

      Column({ space: 14 }) {
        Row({ space: 14 }) {
          Stack() {
            AppIcon({
              name: 'encrypted',
              iconSize: 24,
              solid: this.isVisuallyActive(),
              iconColor: this.isVisuallyActive() ? this.appStyle.palette.brand : $r('sys.color.icon_secondary')
            })
          }
          .width(48)
          .height(48)
          .borderRadius(16)
          .backgroundColor(this.isVisuallyActive() ?
            this.appStyle.palette.brandSoft : this.appStyle.palette.tileBackground)
          .animation(this.reduceMotion ? { duration: 0 } : { curve: SETTLE_SPRING })

          Column({ space: 3 }) {
            Flex({
              wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
              space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(3) }
            }) {
              Text($r('app.string.mitm_hero_title'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(18)
                .lineHeight(24)
                .fontWeight(600)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Row({ space: 5 }) {
                Row()
                  .width(6)
                  .height(6)
                  .borderRadius(3)
                  .backgroundColor(this.statusDotColor())
                Text(this.statusLabel())
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(11.5)
                  .fontWeight(600)
                  .fontColor(this.isVisuallyActive() && this.coreReady && !this.needsScope ?
                    $r('app.color.success_foreground') : $r('sys.color.font_secondary'))
                  .maxLines(1)
              }
              .height(22)
              .padding({ left: 8, right: 8 })
              .borderRadius(11)
              .backgroundColor(this.isVisuallyActive() && this.coreReady && !this.needsScope ?
                $r('app.color.success_soft') : this.appStyle.palette.surfaceBlock)
            }
            .width('100%')

            Text(this.statusSubtitle())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .lineHeight(18)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          // 固定槽位避免切换中开关与转圈替换引起布局抖动。
          Stack({ alignContent: Alignment.Center }) {
            if (this.saving) {
              LoadingProgress()
                .width(22)
                .height(22)
                .color(this.appStyle.palette.brand)
            } else {
              Toggle({ type: ToggleType.Switch, isOn: this.managedOn })
                .selectedColor(this.appStyle.palette.brand)
                .accessibilityText(uiResourceText(this.getUIContext(), $r('app.string.mitm_hero_title')))
                .onChange((isOn: boolean): void => {
                  if (isOn !== this.managedOn && !this.saving) {
                    this.onToggleManaged(isOn);
                  }
                })
            }
          }
          .width(48)
          .height(32)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 8 }) {
          MitmMetricTile({
            label: $r('app.string.mitm_metric_captures'),
            figure: this.coreReady && this.captureOn ? `${this.captureCount}` : '—',
            detail: this.coreReady && this.captureOn ?
              (!this.recording ? $r('app.string.mitm_paused') :
                (this.needsScope ? $r('app.string.mitm_scope_pending') : $r('app.string.mitm_recording'))) :
              $r('app.string.mitm_state_off'),
            dotColor: this.coreReady && this.captureOn ?
              (this.needsScope ? $r('app.color.warning') :
                (this.recording ? $r('app.color.status_error') : $r('app.color.status_idle'))) : undefined,
            pulseDot: this.coreReady && this.captureOn && this.recording && !this.needsScope,
            reduceMotion: this.reduceMotion,
            activePage: this.activePage,
            onTap: (): void => this.onOpenCaptures()
          })
            .layoutWeight(1)

          MitmMetricTile({
            label: $r('app.string.mitm_metric_rewrites'),
            figure: this.coreReady ? `${this.rewriteHits}` : '—',
            detail: $r('app.string.mitm_rules_count_short', this.rewriteCount),
            reduceMotion: this.reduceMotion,
            activePage: this.activePage,
            onTap: (): void => this.onOpenRewrites()
          })
            .layoutWeight(1)

          MitmMetricTile({
            label: $r('app.string.mitm_metric_extensions'),
            figure: this.coreReady ? `${this.moduleCount} · ${this.scriptCount}` : '—',
            detail: $r('app.string.mitm_mod_script_short'),
            reduceMotion: this.reduceMotion,
            activePage: this.activePage,
            onTap: (): void => this.onOpenModules()
          })
            .layoutWeight(1)
        }
        .width('100%')
      }
      .width('100%')
      .padding(16)
    }
    .width('100%')
    .borderRadius(24)
    .clip(true)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .shadow({ radius: 12, offsetY: 2, color: $r('app.color.dashboard_shadow') })
  }
}
