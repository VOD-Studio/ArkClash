import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { AppGlyph } from '../../components/AppGlyph';
import { LeafBadge } from '../../components/LeafBadge';
import { displayNodeText } from '../../components/NodeRegion';
import { HEADER_ICON_SIZE, PAGE_GUTTER } from '../../components/Theme';
import {
  proxyBadgeCode, proxyBadgeGlyph, proxyDelayText, proxyNodeProtocol, proxyNodeRestriction, proxySpeedText
} from './ProxyLabels';
import { isExportableProxyNode } from './ProxySaveToLibrary';
import { ProxyNodeView } from './ProxyView';

const ACTION_ROW_HEIGHT = 56;
// 分隔线从文字左缘起：左内边距 16 + 图标 24 + 间距 14。
const ACTION_TEXT_INSET = 54;

/** 长按节点弹出的动作表：上面是节点本身，下面是对它能做的事。 */
@ComponentV2
export struct ProxyNodeActions {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require node: ProxyNodeView;
  @Param groupType: string = '';
  @Param active: boolean = true;
  @Param allowMultiSelect: boolean = false;
  @Event onTest: () => void = (): void => {};
  @Event onSpeedTest: () => void = (): void => {};
  @Event onMultiSelect: () => void = (): void => {};
  @Event onChoose: () => void = (): void => {};
  @Event onLogin: () => void = (): void => {};
  @Event onSave: () => void = (): void => {};

  private selectable(): boolean {
    return this.groupType === 'Selector' || this.groupType === 'URLTest' || this.groupType === 'Fallback';
  }

  private chooseLabel(): ResourceStr {
    if (this.groupType === 'Selector') {
      return $r('app.string.proxy_select_node');
    }
    return this.node.pinned ? $r('app.string.proxy_clear_pin') : $r('app.string.proxy_pin_node');
  }

  private canLogin(): boolean {
    return this.node.type.toLowerCase() === 'tailscale' && this.node.online && !this.node.leafRetired;
  }

  @Builder
  private ActionRow(glyph: string, label: ResourceStr, available: boolean, divided: boolean, action: () => void) {
    Column() {
      if (divided) {
        Divider()
          .color(this.appStyle.palette.divider)
          .strokeWidth(0.5)
          .padding({ left: ACTION_TEXT_INSET })
      }
      Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL, stateEffect: true }) {
        Row({ space: 14 }) {
          AppGlyph({ name: glyph, iconSize: HEADER_ICON_SIZE, iconColor: $r('sys.color.font_secondary') })
          Text(label)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .fontColor($r('sys.color.font_primary'))
            .layoutWeight(1)
            .textAlign(TextAlign.Start)
        }
        .width('100%')
      }
      .width('100%')
      .constraintSize({ minHeight: ACTION_ROW_HEIGHT })
      .padding({ left: 16, right: 16 })
      .borderRadius(0)
      .enabled(available)
      .opacity(available ? 1 : 0.4)
      .onClick((): void => { action(); })
    }
    .width('100%')
  }

  build() {
    Column({ space: 16 }) {
      Row({ space: 12 }) {
        LeafBadge({ code: proxyBadgeCode(this.node.name), glyph: proxyBadgeGlyph(this.node.nested, this.node.type),
          leafSize: 40, codeSize: 12, active: false })
        Column({ space: 2 }) {
          Text(displayNodeText(this.node.name))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(17)
            .lineHeight(23)
            .fontWeight(600)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text() {
            Span(proxyNodeProtocol(this.node))
            Span(' · ')
            Span(proxyDelayText(this.node.delay))
            if (this.node.speedBps !== 0) {
              Span(' · ')
              Span(proxySpeedText(this.node.speedBps))
            }
          }
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .lineHeight(18)
          .fontColor($r('sys.color.font_secondary'))
          .fontFeature('"tnum" on')
          .maxLines(1)
          if (proxyNodeRestriction(this.node) !== '') {
            Text(proxyNodeRestriction(this.node))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .lineHeight(18)
              .fontColor($r('app.color.warning'))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 4, right: 4 })
      Column() {
        this.ActionRow('bolt', $r('app.string.proxy_test_node'),
          this.active && this.node.phase === 'idle' && (this.node.testable || !this.node.online), false,
          (): void => this.onTest())
        this.ActionRow('arrowDown', $r('app.string.proxy_speed_test_node'),
          this.active && this.node.speedPhase === 'idle' && (this.node.testable || !this.node.online), true,
          (): void => this.onSpeedTest())
        if (this.allowMultiSelect) {
          this.ActionRow('appsList', $r('app.string.proxy_multi_test'),
            this.active && this.node.testable, true, (): void => this.onMultiSelect())
        }
        if (this.selectable()) {
          this.ActionRow(this.groupType === 'Selector' ? 'check' : 'pin', this.chooseLabel(),
            this.active && this.node.selectable, true, (): void => this.onChoose())
        }
        if (this.canLogin()) {
          this.ActionRow('link', $r('app.string.proxy_tailscale_login'), this.active, true,
            (): void => this.onLogin())
        }
        if (isExportableProxyNode(this.node)) {
          this.ActionRow('save', $r('app.string.proxy_save_to_library'), this.active, true,
            (): void => this.onSave())
        }
      }
      .width('100%')
      .borderRadius(20)
      .backgroundColor(this.appStyle.palette.cardBackground)
      .clip(true)
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 24, bottom: 28 })
  }
}
