import { curves } from '@kit.ArkUI';
import { MitmCaptureRowItem } from '../../client/MitmCaptures';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { formatBytes } from '../../components/Format';
import { PressLight } from '../../components/PressLight';
import { PulseDots } from '../../components/PulseDots';
import { SymbolIcon } from '../../components/SymbolIcon';
import {
  extractUrlPath, formatCaptureClock, formatMillis, mitmMethodBadge, mitmStatusBadge
} from './MitmLabels';

/** 抓包列表单条卡片：与连接/请求记录卡统一采用 PressLight 点光源、0.97 弹性缩放与长按 1.015 弹起反馈。 */
@ReusableV2
@ComponentV2
export struct MitmCaptureRow {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require item: MitmCaptureRowItem;
  @Param activePage: boolean = false;
  @Param reduceMotion: boolean = true;
  @Event onOpen: (id: number) => void = (_id: number): void => {};
  @Event onActions: (item: MitmCaptureRowItem) => void = (_item: MitmCaptureRowItem): void => {};

  @Local private pressed: boolean = false;
  @Local private popped: boolean = false;
  @Local private lightX: number = 0;
  @Local private lightY: number = 0;
  @Local private cardW: number = 0;
  @Local private cardH: number = 0;
  private consumed: boolean = false;

  aboutToReuse(): void {
    this.consumed = false;
    this.pressed = false;
    this.popped = false;
  }

  aboutToRecycle(): void {
    this.consumed = false;
    this.pressed = false;
    this.popped = false;
  }

  private cardScale(): ScaleOptions {
    if (this.reduceMotion) {
      return { x: 1, y: 1 };
    }
    if (this.popped) {
      return { x: 1.015, y: 1.015 };
    }
    if (this.pressed) {
      return { x: 0.97, y: 0.97 };
    }
    return { x: 1, y: 1 };
  }

  private displayMethod(): string {
    const s = this.item.summary;
    if (s.ws_frame_count > 0 || s.response_status === 101) {
      return 'WS';
    }
    return (s.method || 'GET').toUpperCase();
  }

  private isRewritten(): boolean {
    const s = this.item.summary;
    return s.effective_url !== '' && s.original_url !== '' && s.effective_url !== s.original_url;
  }

  private isInProgress(): boolean {
    const s = this.item.summary;
    return s.status === 'in_progress' && s.response_status === null;
  }

  private protocolText(): string {
    const s = this.item.summary;
    if (s.ws_frame_count > 0 || s.response_status === 101) {
      return `WS · ${s.ws_frame_count}`;
    }
    const ver = (s.http_version || '').toUpperCase();
    if (ver === 'HTTP/2' || ver === 'H2') {
      return 'H2';
    }
    return s.is_tls ? 'HTTPS' : 'HTTP';
  }

  private statusText(): string {
    const s = this.item.summary;
    if (s.response_status !== null && s.response_status > 0) {
      return `${s.response_status}`;
    }
    if (s.status === 'error' || s.status === 'failed') {
      return 'ERR';
    }
    return '—';
  }

  private handleTap(): void {
    if (!this.activePage || this.consumed) {
      return;
    }
    this.onOpen(this.item.id);
  }

  private handleLongPress(): void {
    if (!this.activePage) {
      return;
    }
    this.consumed = true;
    this.pressed = false;
    if (!this.reduceMotion) {
      this.popped = true;
      setTimeout((): void => { this.popped = false; }, 160);
    }
    this.onActions(this.item);
  }

  @Builder
  private pressOverlay() {
    PressLight({
      on: this.pressed,
      pointX: this.lightX,
      pointY: this.lightY,
      cornerRadius: 16,
      reduceMotion: this.reduceMotion,
      boxWidth: this.cardW,
      boxHeight: this.cardH
    })
  }

  build() {
    Column({ space: 6 }) {
      // 第一行：HTTP 方法徽章 + 主机名 + 右侧等宽状态码胶囊（进行中原地显示 PulseDots）。
      Row({ space: 8 }) {
        Text(this.displayMethod())
          .fontFamily('monospace')
          .fontSize(11)
          .fontWeight(700)
          .fontColor(mitmMethodBadge(this.displayMethod(), this.appStyle.palette).ink)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(6)
          .backgroundColor(mitmMethodBadge(this.displayMethod(), this.appStyle.palette).tint)
          .flexShrink(0)

        Text(this.item.summary.host || this.item.summary.effective_url)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15.5)
          .lineHeight(21)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        Stack({ alignContent: Alignment.Center }) {
          if (this.isInProgress()) {
            PulseDots({ motionEnabled: !this.reduceMotion && this.activePage })
          } else {
            Text(this.statusText())
              .fontFamily('monospace')
              .fontSize(11.5)
              .fontWeight(700)
              .fontFeature('"tnum" on')
              .fontColor(mitmStatusBadge(this.item.summary.response_status, this.item.summary.status,
                this.appStyle.palette).ink)
          }
        }
        .constraintSize({ minWidth: 42 })
        .height(22)
        .padding({ left: 7, right: 7 })
        .borderRadius(11)
        .backgroundColor(mitmStatusBadge(this.item.summary.response_status, this.item.summary.status,
          this.appStyle.palette).tint)
        .flexShrink(0)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 第二行：请求路径 + 改写标记。
      Row({ space: 6 }) {
        Text(extractUrlPath(this.item.summary.effective_url || this.item.summary.original_url))
          .fontFamily('monospace')
          .fontSize(12.5)
          .lineHeight(17)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (this.isRewritten()) {
          Text($r('app.string.mitm_tag_rewritten'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(10.5)
            .fontWeight(600)
            .fontColor(this.appStyle.palette.brand)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(8)
            .backgroundColor(this.appStyle.palette.brandSoft)
            .flexShrink(0)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 第三行：协议、耗时、体积、时刻与规则标签胶囊。
      Row({ space: 8 }) {
        if (this.item.summary.is_tls) {
          SymbolIcon({ symbol: $r('sys.symbol.lock_shield'), iconSize: 11, iconColor: $r('sys.color.font_tertiary') })
        }
        Text(this.protocolText())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_tertiary'))
        Text('·')
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
        Text(formatMillis(this.item.summary.timings.total_ms))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_tertiary'))
        Text('·')
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
        Text(formatBytes(this.item.summary.response_body_size))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_tertiary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        if (this.item.summary.short_circuited) {
          Text($r('app.string.mitm_tag_local'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(10.5)
            .fontWeight(600)
            .fontColor($r('app.color.success_foreground'))
            .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
            .borderRadius(8)
            .backgroundColor($r('app.color.success_soft'))
        } else if (this.item.summary.replayed_from !== null) {
          Text($r('app.string.mitm_tag_replayed'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(10.5)
            .fontWeight(600)
            .fontColor($r('app.color.upload'))
            .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
            .borderRadius(8)
            .backgroundColor($r('app.color.upload_soft'))
        } else if (this.item.summary.rule_tags.length > 0) {
          Text(this.item.summary.rule_tags[0])
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(10.5)
            .fontWeight(600)
            .fontColor(this.appStyle.palette.brand)
            .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
            .borderRadius(8)
            .backgroundColor(this.appStyle.palette.brandSoft)
            .constraintSize({ maxWidth: 88 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        Text(formatCaptureClock(this.item.summary.started_at_unix_ms))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(11.5)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(16)
    .clip(true)
    .onSizeChange((_old: SizeOptions, next: SizeOptions): void => {
      this.cardW = Number(next.width);
      this.cardH = Number(next.height);
    })
    .overlay(this.pressOverlay())
    .scale(this.cardScale())
    .animation(this.reduceMotion ? { duration: 0 } : { curve: curves.springMotion(0.4, 0.7) })
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down && event.touches.length > 0) {
        this.consumed = false;
        this.lightX = event.touches[0].x;
        this.lightY = event.touches[0].y;
        this.pressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick((): void => this.handleTap())
    .gesture(LongPressGesture({ repeat: false }).onAction((): void => this.handleLongPress()))
  }
}
