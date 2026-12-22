import { accessibility } from '@kit.AccessibilityKit';
import { ComponentContent, promptAction, UIContext } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from './AppearanceState';
import { uiResourceText } from './ResourceText';
import { PAGE_GUTTER } from './Theme';
import { SymbolIcon } from './SymbolIcon';

export type ConfirmSheetActionRole = 'primary' | 'danger' | 'normal';

export interface ConfirmSheetAction {
  label: ResourceStr;
  role?: ConfirmSheetActionRole;
  action: () => void;
}

export interface ConfirmSheetOptions {
  title?: ResourceStr;
  message?: ResourceStr;
  actions: ConfirmSheetAction[];
  cancelLabel: ResourceStr;
  onCancel?: () => void;
  onDidDisappear?: () => void;
}

interface ConfirmDialogParams {
  title: ResourceStr;
  message: ResourceStr;
  actions: ConfirmSheetAction[];
  cancelLabel: ResourceStr;
  onSelect: (item: ConfirmSheetAction) => void;
  onCancel: () => void;
}

@ComponentV2
struct ConfirmActionDialog {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require params: ConfirmDialogParams;

  private buttonBg(role: ConfirmSheetActionRole | undefined): ResourceColor {
    if (role === 'primary') {
      return this.appStyle.palette.brand;
    }
    if (role === 'danger') {
      return $r('app.color.error_soft');
    }
    return $r('sys.color.comp_background_tertiary');
  }

  private buttonFg(role: ConfirmSheetActionRole | undefined): ResourceColor {
    if (role === 'primary') {
      return Color.White;
    }
    if (role === 'danger') {
      return $r('app.color.status_error');
    }
    return $r('sys.color.font_primary');
  }

  private buttonWeight(role: ConfirmSheetActionRole | undefined): FontWeight {
    return role === 'primary' || role === 'danger' ? FontWeight.Bold : FontWeight.Medium;
  }

  @Builder
  private ActionPill(item: ConfirmSheetAction) {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Text(item.label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontWeight(this.buttonWeight(item.role))
        .fontColor(this.buttonFg(item.role))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(48)
    .backgroundColor(this.buttonBg(item.role))
    .onClick((): void => { this.params.onSelect(item); })
  }

  @Builder
  private CancelPill() {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Text(this.params.cancelLabel)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(48)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    .onClick((): void => { this.params.onCancel(); })
  }

  build() {
    Column() {
      if (this.params.title !== '') {
        Text(this.params.title)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(20)
          .lineHeight(26)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .textAlign(TextAlign.Center)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      if (this.params.message !== '') {
        Text(this.params.message)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .lineHeight(20)
          .fontColor($r('sys.color.font_secondary'))
          .textAlign(TextAlign.Center)
          .width('100%')
          .margin({ top: this.params.title !== '' ? 8 : 0 })
      }
      if (this.params.actions.length === 1) {
        Row({ space: 10 }) {
          Column() { this.CancelPill() }.layoutWeight(1)
          Column() { this.ActionPill(this.params.actions[0]) }.layoutWeight(1)
        }
        .width('100%')
        .margin({ top: 22 })
      } else {
        Column({ space: 10 }) {
            ForEach(this.params.actions, (item: ConfirmSheetAction): void => {
              this.ActionPill(item)
            }, (_item: ConfirmSheetAction, index: number): string => index.toString())
          this.CancelPill()
        }
        .width('100%')
        .margin({ top: 20 })
      }
    }
    .width('88%')
    .constraintSize({ maxWidth: 340 })
    .padding({ left: 22, right: 22, top: 24, bottom: 20 })
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(28)
    .shadow(ShadowStyle.OUTER_DEFAULT_LG)
    .systemMaterial(this.appStyle.sheetMaterial())
  }
}

@Builder
function buildConfirmDialog(params: ConfirmDialogParams) {
  ConfirmActionDialog({ params: params })
}

/**
 * 居中确认弹窗：用于未保存修改离开确认与破坏性操作确认，规避 API 26 showActionSheet 无图标行高异常且避免使用底部抽屉。
 */
export function showConfirmSheet(context: UIContext, options: ConfirmSheetOptions): void {
  let settled = false;
  let closed = false;
  let content: ComponentContent<ConfirmDialogParams> | undefined = undefined;
  const close = (): void => {
    if (closed || content === undefined) {
      return;
    }
    closed = true;
    context.getPromptAction().closeCustomDialog(content).catch((): void => {});
  };
  const params: ConfirmDialogParams = {
    title: options.title ?? '',
    message: options.message ?? '',
    actions: options.actions,
    cancelLabel: options.cancelLabel,
    onSelect: (item: ConfirmSheetAction): void => {
      if (settled) {
        return;
      }
      settled = true;
      item.action();
      close();
    },
    onCancel: (): void => {
      if (!settled) {
        settled = true;
        options.onCancel?.();
      }
      close();
    }
  };
  let reduceMotion = false;
  try {
    reduceMotion = accessibility.isAnimationReduceEnabledSync();
  } catch (_error) {
    reduceMotion = false;
  }
  content = new ComponentContent<ConfirmDialogParams>(context, wrapBuilder(buildConfirmDialog), params);
  // BaseDialogOptions.transition 会连整屏蒙层一起缩放位移，导致四周露白边；常规态留空走系统原生弹窗与全屏淡入蒙层，减弱动态仅关闭动效。
  const dialogOptions: promptAction.BaseDialogOptions = {
    alignment: DialogAlignment.Center,
    offset: { dx: 0, dy: 0 },
    autoCancel: true,
    isModal: true,
    dialogTransition: reduceMotion ? TransitionEffect.IDENTITY : undefined,
    maskTransition: reduceMotion ? TransitionEffect.IDENTITY : undefined,
    onWillDismiss: (action: DismissDialogAction): void => { action.dismiss(); },
    onDidDisappear: (): void => {
      closed = true;
      if (!settled) {
        settled = true;
        options.onCancel?.();
      }
      options.onDidDisappear?.();
      content?.dispose();
      content = undefined;
    }
  };
  context.getPromptAction().openCustomDialog(content, dialogOptions).catch((): void => {
    if (!settled) {
      settled = true;
      options.onCancel?.();
    }
    options.onDidDisappear?.();
    content?.dispose();
    content = undefined;
  });
}

export interface SheetActionItem {
  key: string;
  label: ResourceStr;
  icon: Resource;
  danger?: boolean;
}

export interface SheetObjectHeader {
  badgeText?: string;
  badgeIcon?: Resource;
  badgeTint?: 'brand' | 'error' | 'warning' | 'neutral';
  title: ResourceStr;
  subtitle?: ResourceStr;
}

// 底部对象动作表：顶部展示操作对象摘要，下方按常规与危险操作分组呈现。
@ComponentV2
export struct ObjectActionSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param header: SheetObjectHeader | undefined = undefined;
  @Param actions: SheetActionItem[] = [];
  @Param dangerActions: SheetActionItem[] = [];
  @BuilderParam details: () => void = this.EmptyDetails;
  @Event onAction: (key: string) => void = () => {};

  @Builder
  private EmptyDetails() {}

  private badgeBg(tint: string | undefined): ResourceColor {
    if (tint === 'error') {
      return $r('app.color.error_soft');
    }
    if (tint === 'warning') {
      return $r('app.color.warning_soft');
    }
    if (tint === 'neutral') {
      return this.appStyle.palette.surfaceBlock;
    }
    return this.appStyle.palette.brandSoft;
  }

  private badgeFg(tint: string | undefined): ResourceColor {
    if (tint === 'error') {
      return $r('app.color.status_error');
    }
    if (tint === 'warning') {
      return $r('app.color.warning');
    }
    if (tint === 'neutral') {
      return $r('sys.color.font_secondary');
    }
    return this.appStyle.palette.brand;
  }

  @Builder
  private ActionGroup(items: SheetActionItem[]) {
    Column() {
      ForEach(items, (item: SheetActionItem, index: number) => {
        if (index > 0) {
          Divider()
            .color(this.appStyle.palette.divider)
            .margin({ left: 52, right: 16 })
        }
        Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          Row({ space: 14 }) {
            SymbolIcon({ symbol: item.icon, iconSize: 22, iconColor: item.danger === true ? $r('app.color.status_error') : $r('sys.color.icon_primary') })
            Text(item.label)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(item.danger === true ? $r('app.color.status_error') : $r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .textAlign(TextAlign.Start)
          }
          .width('100%')
          .constraintSize({ minHeight: 54 })
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding(0)
        .borderRadius(0)
        .backgroundColor(Color.Transparent)
        .accessibilityText(uiResourceText(this.getUIContext(), item.label))
        .onClick((): void => { this.onAction(item.key); })
      }, (item: SheetActionItem): string => item.key)
    }
    .width('100%')
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(16)
    .clip(true)
  }

  build() {
    Column({ space: 12 }) {
      if (this.header !== undefined) {
        Row({ space: 12 }) {
          Stack() {
            if (this.header.badgeIcon !== undefined) {
              SymbolIcon({ symbol: this.header.badgeIcon, iconSize: 20, iconColor: this.badgeFg(this.header.badgeTint) })
            } else {
              Text(this.header.badgeText ?? '')
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(15)
                .fontWeight(600)
                .fontColor(this.badgeFg(this.header.badgeTint))
            }
          }
          .width(40)
          .height(40)
          .borderRadius(12)
          .backgroundColor(this.badgeBg(this.header.badgeTint))
          .flexShrink(0)

          Column({ space: 2 }) {
            Text(this.header.title)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(16)
              .fontWeight(600)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            if (this.header.subtitle !== undefined && this.header.subtitle !== '') {
              Text(this.header.subtitle)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontColor($r('sys.color.font_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        .backgroundColor(this.appStyle.palette.cardBackground)
        .borderRadius(16)
        .alignItems(VerticalAlign.Center)
      }

      this.details()

      if (this.actions.length > 0) {
        this.ActionGroup(this.actions)
      }
      if (this.dangerActions.length > 0) {
        this.ActionGroup(this.dangerActions)
      }
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 16, bottom: 28 })
  }
}

/** 导出方式选择抽屉（脱敏 / 原文）：内核诊断、日志导出与 MITM HAR 导出共用。 */
@ComponentV2
export struct DiagnosticExportSheet {
  @Param titleText: ResourceStr = $r('app.string.logs_export_diagnostics');
  @Param subtitleText: ResourceStr = $r('app.string.kernel_diag_hint');
  @Event onSelect: (redact: boolean) => void = (): void => {};

  build() {
    ObjectActionSheet({
      header: {
        badgeIcon: $r('sys.symbol.doc_plaintext'),
        badgeTint: 'brand',
        title: this.titleText,
        subtitle: this.subtitleText
      } as SheetObjectHeader,
      actions: [
        { key: 'redacted', label: $r('app.string.logs_export_redacted'), icon: $r('sys.symbol.checkmark_shield') },
        { key: 'raw', label: $r('app.string.logs_export_raw'), icon: $r('sys.symbol.doc_plaintext') }
      ] as SheetActionItem[],
      onAction: (key: string): void => {
        this.onSelect(key !== 'raw');
      }
    })
  }
}
