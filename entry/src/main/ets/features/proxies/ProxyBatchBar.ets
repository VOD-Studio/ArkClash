import { DEFAULT_SPEED_TEST_MAX_BYTES } from '../../client/SpeedTest';
import { showConfirmSheet } from '../../components/ActionSheet';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { AppGlyph } from '../../components/AppGlyph';
import { displayNodeText } from '../../components/NodeRegion';
import { PAGE_GUTTER } from '../../components/Theme';
import { ProxyBrowser } from './Proxies';
import { formatProxySpeed } from './ProxyLogic';

/** 代理页底部悬浮条：多选测速操作栏与下载测速实时进度条共用同一占位容器，避免布局抖动。 */
@ComponentV2
export struct ProxyBatchBar {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require browser: ProxyBrowser;
  @Param gutter: number = PAGE_GUTTER;
  @Param bottomInset: number = 12;
  @Param active: boolean = true;

  private confirmDownload(): void {
    this.browser.speedTestPicked((count: number, start: () => void): void => {
      const perNode = DEFAULT_SPEED_TEST_MAX_BYTES / (1024 * 1024);
      showConfirmSheet(this.getUIContext(), {
        title: $r('app.string.proxy_speed_test_node'),
        message: $r('app.string.proxy_speed_batch_confirm', count, perNode, count * perNode),
        actions: [{ label: $r('app.string.proxy_speed_start'), role: 'primary', action: start }],
        cancelLabel: $r('app.string.action_cancel')
      });
    });
  }

  private speedProgressLabel(): ResourceStr {
    const current = Math.min(this.browser.speedTotal, this.browser.speedDone + 1);
    if (this.browser.speedTotal > 1) {
      return $r('app.string.proxy_speed_progress_multi', current, this.browser.speedTotal);
    }
    return $r('app.string.proxy_speed_testing');
  }

  private liveSpeedText(): ResourceStr {
    return this.browser.speedCurrentBps > 0 ?
      formatProxySpeed(this.browser.speedCurrentBps) : $r('app.string.proxy_speed_connecting');
  }

  private selectAllLabel(): ResourceStr {
    return this.browser.pickedCount > 0 && this.browser.allVisiblePicked() ?
      $r('app.string.proxy_multi_clear') : $r('app.string.proxy_multi_select_all');
  }

  build() {
    if (this.browser.speedTesting || this.browser.selecting) {
      Row() {
        Row({ space: 8 }) {
          if (this.browser.speedTesting) {
            Column({ space: 2 }) {
              Row({ space: 8 }) {
                Text(this.speedProgressLabel())
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(14)
                  .lineHeight(18)
                  .fontWeight(600)
                  .fontColor($r('sys.color.font_primary'))
                  .fontFeature('"tnum" on')
                  .maxLines(1)
                Text(this.liveSpeedText())
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(14)
                  .lineHeight(18)
                  .fontWeight(700)
                  .fontColor(this.appStyle.palette.brand)
                  .fontFeature('"tnum" on')
                  .maxLines(1)
              }
              if (this.browser.speedCurrentName !== '') {
                Text(displayNodeText(this.browser.speedCurrentName))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .lineHeight(16)
                  .fontColor($r('sys.color.font_secondary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Button({ type: ButtonType.Capsule, stateEffect: true }) {
              Text($r('app.string.proxy_speed_stop'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('app.color.status_error'))
            }
            .height(36)
            .padding({ left: 16, right: 16 })
            .backgroundColor($r('app.color.error_soft'))
            .enabled(this.active)
            .onClick((): void => {
              if (this.active) {
                this.browser.stopSpeedTest();
              }
            })
          } else {
            Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
              Column({ space: 2 }) {
                Text($r('app.string.proxy_multi_count', this.browser.pickedCount))
                  .fontFamily(this.appStyle.fontFamily)
                  .minFontSize(10)
                  .maxFontSize(13)
                  .lineHeight(17)
                  .fontWeight(600)
                  .fontColor($r('sys.color.font_primary'))
                  .fontFeature('"tnum" on')
                  .maxLines(1)
                Text(this.selectAllLabel())
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(13)
                  .lineHeight(17)
                  .fontWeight(600)
                  .fontColor(this.appStyle.palette.brand)
                  .maxLines(1)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }
            .layoutWeight(1)
            .height(40)
            .padding(0)
            .borderRadius(12)
            .enabled(this.active)
            .onClick((): void => {
              if (this.active) {
                this.browser.toggleSelectAllVisible();
              }
            })

            Button({ type: ButtonType.Capsule, stateEffect: true }) {
              Text($r('app.string.proxy_multi_delay'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor(this.appStyle.palette.brand)
                .maxLines(1)
            }
            .height(36)
            .padding({ left: 12, right: 12 })
            .backgroundColor(this.appStyle.palette.brandSoft)
            .enabled(this.active && this.browser.pickedCount > 0 && this.browser.online)
            .opacity(this.browser.pickedCount > 0 && this.browser.online ? 1 : 0.4)
            .onClick((): void => {
              if (this.active) {
                this.browser.testPickedDelays();
              }
            })

            Button({ type: ButtonType.Capsule, stateEffect: true }) {
              Text($r('app.string.proxy_multi_download'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('sys.color.font_on_primary'))
                .maxLines(1)
            }
            .height(36)
            .padding({ left: 12, right: 12 })
            .backgroundColor(this.appStyle.palette.brand)
            .enabled(this.active && this.browser.pickedCount > 0 && this.browser.online)
            .opacity(this.browser.pickedCount > 0 && this.browser.online ? 1 : 0.4)
            .onClick((): void => {
              if (this.active) {
                this.confirmDownload();
              }
            })

            Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
              AppGlyph({ name: 'close', iconSize: 18, iconColor: $r('sys.color.icon_secondary') })
            }
            .width(34)
            .height(34)
            .accessibilityText($r('app.string.proxy_multi_cancel'))
            .enabled(this.active)
            .onClick((): void => {
              if (this.active) {
                this.browser.exitMultiSelect();
              }
            })
          }
        }
        .width('100%')
        .constraintSize({ minHeight: 56, maxWidth: 560 })
        .padding({ left: 16, right: 10, top: 8, bottom: 8 })
        .borderRadius(28)
        .backgroundColor(this.appStyle.palette.cardBackground)
        .border({ width: 0.5, color: this.appStyle.palette.divider })
        .shadow({ radius: 18, offsetY: 4, color: $r('app.color.dashboard_shadow') })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ left: this.gutter, right: this.gutter, bottom: this.bottomInset })
      .hitTestBehavior(HitTestMode.Transparent)
    }
  }
}
