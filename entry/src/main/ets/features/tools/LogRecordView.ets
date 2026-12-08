import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { uiResourceText } from '../../components/ResourceText';
import { PAGE_GUTTER } from '../../components/Theme';
import { EventValue } from '../../shared/EventLog';
import { logErrorChain, logTextPairs, LogTextPair } from './LogDetailFormat';
import { eventFieldTitle, eventValueLabel } from './LogEventLabels';
import { appEventDuration } from './LogEvents';
import { LogListRow } from './LogHistory';
import { logDialReasonLabel, logHasDns, logHasRoute, logLevelLabel, logTimestamp } from './LogLabels';

interface LogDetailField {
  key: string;
  title: ResourceStr;
  text: ResourceStr;
  copyText: string;
}

export function logLevelInk(level: string, brand: number): ResourceColor {
  if (level === 'error') { return $r('app.color.status_error'); }
  if (level === 'warning') { return $r('app.color.warning'); }
  if (level === 'info') { return brand; }
  return $r('sys.color.font_secondary');
}

export function logLevelSurface(level: string, brandSoft: number, neutralSurface: number): ResourceColor {
  if (level === 'error') { return $r('app.color.error_soft'); }
  if (level === 'warning') { return $r('app.color.warning_soft'); }
  if (level === 'info') { return brandSoft; }
  return neutralSurface;
}

function appendLogField(fields: LogDetailField[], key: string, title: ResourceStr, text: string): void {
  if (text !== '') {
    fields.push({ key: key, title: title, text: text, copyText: text });
  }
}

function eventValueCopy(value: EventValue): string {
  return typeof value === 'string' ? value : `${value}`;
}

function buildLogDetailFields(row: LogListRow): LogDetailField[] {
  const record = row.record;
  const fields: LogDetailField[] = [];
  const timeText = logTimestamp(record.time);
  fields.push({ key: 'time', title: $r('app.string.diagnostics_time'), text: timeText, copyText: timeText });
  const event = record.appEvent;
  if (event !== undefined) {
    // 运行事件逐字段排版：键名和常见取值本地化，复制得到原始取值。
    appendLogField(fields, 'source', $r('app.string.diagnostics_source'), record.tag ?? '');
    appendLogField(fields, 'code', $r('app.string.logs_field_code'), event.ev);
    if (event.ms !== undefined) {
      appendLogField(fields, 'ms', $r('app.string.logs_field_duration'), appEventDuration(event.ms));
    }
    appendLogField(fields, 'run', $r('app.string.logs_field_run'), event.run ?? '');
    if (event.pid !== undefined) {
      appendLogField(fields, 'pid', $r('app.string.logs_field_pid'), `${event.pid}`);
    }
    const values = event.kv;
    if (values !== undefined) {
      Object.keys(values).forEach((key: string): void => {
        const value = values[key];
        fields.push({ key: `kv.${key}`, title: eventFieldTitle(key), text: eventValueLabel(key, value),
          copyText: eventValueCopy(value) });
      });
    }
    return fields;
  }
  appendLogField(fields, 'tag', $r('app.string.logs_field_tag'), record.tag ?? '');
  if (row.summary !== record.message && row.summary !== '') {
    appendLogField(fields, 'event', $r('app.string.logs_field_event'), row.summary);
  }
  appendLogField(fields, 'target', $r('app.string.diagnostics_target'), record.target ?? '');
  appendLogField(fields, 'rule', $r('app.string.diagnostics_rule'), record.rule ?? '');
  appendLogField(fields, 'proxy', $r('app.string.diagnostics_exit'), record.proxy ?? '');
  appendLogField(fields, 'source', $r('app.string.diagnostics_source'), record.source ?? '');
  appendLogField(fields, 'detail', $r('app.string.logs_field_detail'), record.detail ?? '');
  // 正文里的 key=value 单独成行，不再挤在原文里读。
  logTextPairs(record.message).forEach((pair: LogTextPair): void => {
    fields.push({ key: `pair.${pair.key}`, title: pair.key, text: pair.value, copyText: pair.value });
  });
  return fields;
}

export function logLevelLetter(level: string): string {
  if (level === 'error') { return 'E'; }
  if (level === 'warning') { return 'W'; }
  if (level === 'info') { return 'I'; }
  if (level === 'debug') { return 'D'; }
  return 'L';
}

@ReusableV2
@ComponentV2
export struct LogRecordItem {
  @Param @Require row: LogListRow;
  @Param active: boolean = true;
  @Param expanded: boolean = false;
  @Param reduceMotion: boolean = true;
  @Local private appStyle: AppearanceState = appAppearance;
  @Event onOpen: () => void = () => {};
  @Event onActions: () => void = () => {};
  @Event onFilterLevel: (level: string) => void = () => {};
  @Local private levelLetter: string = 'I';
  @Local private levelText: Resource = $r('app.string.general_log_info');
  @Local private tagText: string = '';
  @Local private clockText: string = '';
  @Local private routeMode: boolean = false;
  @Local private dnsMode: boolean = false;
  @Local private isFailure: boolean = false;
  @Local private targetText: string = '';
  @Local private ruleText: string = '';
  @Local private proxyText: string = '';
  @Local private sourceText: string = '';
  @Local private failureText: string = '';
  @Local private dnsSubtitle: string = '';
  @Local private bodyText: string = '';
  @Local private rawMessage: string = '';
  @Local private detailText: string = '';
  private consumed: boolean = false;

  aboutToAppear(): void { this.present(); }
  aboutToReuse(): void { this.consumed = false; this.present(); }
  aboutToRecycle(): void { this.consumed = false; }

  @Monitor('row')
  updatePresentation(): void { this.present(); }

  private present(): void {
    const record = this.row.record;
    this.levelLetter = logLevelLetter(record.level);
    this.levelText = logLevelLabel(record.level);
    this.tagText = record.tag ?? '';
    this.clockText = this.row.clock;
    this.routeMode = logHasRoute(record);
    this.dnsMode = !this.routeMode && logHasDns(record);
    this.isFailure = record.event === 'dial_failed' || record.event === 'dns_failed' || record.level === 'error';
    this.targetText = record.target ?? '';
    this.ruleText = record.rule ?? '';
    this.proxyText = record.proxy ?? '';
    this.sourceText = record.source ?? '';
    this.rawMessage = record.message;
    const detail = record.detail ?? '';
    if (record.event === 'dial_failed') {
      this.failureText = detail !== '' && detail !== record.reason ? `${this.row.summary} · ${detail}` : this.row.summary;
    } else {
      this.failureText = '';
    }
    if (this.dnsMode) {
      this.dnsSubtitle = detail !== '' ? `${this.row.summary} · ${detail}` : this.row.summary;
    } else {
      this.dnsSubtitle = '';
    }
    let body = this.row.summary !== '' ? this.row.summary : record.message;
    const tagPrefix = this.tagText !== '' ? `[${this.tagText}] ` : '';
    if (tagPrefix !== '' && body.startsWith(tagPrefix)) {
      body = body.slice(tagPrefix.length);
    }
    this.bodyText = body;
    this.detailText = !this.routeMode && !this.dnsMode && detail !== '' && detail !== this.bodyText ? detail : '';
  }

  private displayHeadline(): string {
    if (this.expanded && this.rawMessage !== '') {
      return this.rawMessage;
    }
    if (this.routeMode) {
      const parts: string[] = [];
      if (this.tagText !== '') { parts.push(`[${this.tagText}]`); }
      if (this.targetText !== '') { parts.push(this.targetText); }
      if (this.failureText !== '') { parts.push(this.failureText); }
      else if (this.ruleText !== '' || this.proxyText !== '') {
        parts.push([this.ruleText, this.proxyText].filter((part: string): boolean => part !== '').join(' → '));
      }
      return parts.join(' ');
    }
    if (this.dnsMode) {
      const parts: string[] = [];
      if (this.tagText !== '') { parts.push(`[${this.tagText}]`); }
      if (this.targetText !== '') { parts.push(this.targetText); }
      if (this.dnsSubtitle !== '') { parts.push(this.dnsSubtitle); }
      return parts.join(' ');
    }
    return this.tagText !== '' ? `[${this.tagText}] ${this.bodyText}` : this.bodyText;
  }

  build() {
    Row({ space: 12 }) {
      Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
        Text(this.levelLetter)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontWeight(600)
          .fontColor(logLevelInk(this.row.record.level, this.appStyle.palette.brand))
      }
      .width(32)
      .height(32)
      .padding(0)
      .borderRadius(10)
      .backgroundColor(logLevelSurface(this.row.record.level, this.appStyle.palette.brandSoft,
        this.appStyle.palette.surfaceBlock))
      .flexShrink(0)
      .accessibilityText(uiResourceText(this.getUIContext(), this.levelText))
      .onClick((): void => {
        if (this.active) { this.onFilterLevel(this.row.record.level); }
      })

      Column({ space: 4 }) {
        Text(this.displayHeadline())
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .lineHeight(20)
          .fontColor($r('sys.color.font_primary'))
          .wordBreak(WordBreak.BREAK_WORD)
          .maxLines(this.expanded ? 40 : 2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        if (this.expanded && this.detailText !== '' && this.detailText !== this.rawMessage) {
          Text(this.detailText)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .lineHeight(18)
            .fontColor(this.isFailure ? logLevelInk(this.row.record.level, this.appStyle.palette.brand) :
              $r('sys.color.font_secondary'))
            .wordBreak(WordBreak.BREAK_WORD)
            .width('100%')
        }

        Row({ space: 8 }) {
          Text(this.clockText)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .fontFeature('"tnum" on')
          if (this.sourceText !== '') {
            Text(this.sourceText)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor(this.expanded ? this.appStyle.palette.selectionTonal : this.appStyle.palette.cardBackground)
    .borderRadius(16)
    .animation(this.reduceMotion ? { duration: 0 } : { duration: 180, curve: Curve.EaseOut })
    .id('logs-item-' + this.row.id)
    .enabled(this.active)
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) { this.consumed = false; }
    })
    .onClick((): void => {
      if (this.active && !this.consumed) { this.onOpen(); }
    })
    .gesture(LongPressGesture({ repeat: false }).onAction((): void => {
      if (!this.active) { return; }
      this.consumed = true;
      this.onActions();
    }))
  }
}

@ComponentV2
export struct LogRecordDetails {
  @Param @Require row: LogListRow;
  @Local private appStyle: AppearanceState = appAppearance;
  @Event onCopy: () => void = () => {};
  @Event onCopyValue: (text: string) => void = () => {};
  @Event onShowRun: (run: string) => void = () => {};

  @Computed
  get detailFields(): LogDetailField[] {
    return buildLogDetailFields(this.row);
  }

  // 运行事件只展示错误正文；内核日志展示原文。两者都按「: 」拆成逐层原因，最后一层是根因。
  @Computed
  get messageText(): string {
    const event = this.row.record.appEvent;
    return event !== undefined ? event.msg ?? '' : this.row.record.message;
  }

  @Computed
  get messageTitle(): ResourceStr {
    return this.row.record.appEvent !== undefined ? $r('app.string.logs_field_error') : $r('app.string.logs_raw_message');
  }

  @Computed
  get messageChain(): string[] {
    return logErrorChain(this.messageText);
  }

  @Computed
  get runId(): string {
    return this.row.record.appEvent?.run ?? '';
  }

  @Computed
  get headline(): string {
    const target = this.row.record.target ?? '';
    return target !== '' ? target : this.row.summary;
  }

  @Computed
  get reasonLabel(): ResourceStr {
    const reason = this.row.record.reason ?? '';
    return reason !== '' ? logDialReasonLabel(reason) : '';
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        Column({ space: 10 }) {
          Row({ space: 8 }) {
            Text(logLevelLabel(this.row.record.level))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(logLevelInk(this.row.record.level, this.appStyle.palette.brand))
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .borderRadius(10)
              .backgroundColor(logLevelSurface(this.row.record.level, this.appStyle.palette.brandSoft,
                this.appStyle.palette.surfaceBlock))
            if ((this.row.record.tag ?? '') !== '') {
              Text(this.row.record.tag ?? '')
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('sys.color.font_secondary'))
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .borderRadius(10)
                .backgroundColor(this.appStyle.palette.surfaceBlock)
            }
          }
          .width('100%')
          Text(this.headline)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(17)
            .lineHeight(24)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_WORD)
          if (this.reasonLabel !== '') {
            Text(this.reasonLabel)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontColor(logLevelInk(this.row.record.level, this.appStyle.palette.brand))
              .width('100%')
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .backgroundColor(this.appStyle.palette.cardBackground)
        .borderRadius(22)

        if (this.detailFields.length > 0) {
          Column() {
            ForEach(this.detailFields, (field: LogDetailField, index: number) => {
              if (index > 0) {
                Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
              }
              Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                Row({ space: 16 }) {
                  Text(field.title)
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(15)
                    .lineHeight(20)
                    .fontColor($r('sys.color.font_primary'))
                    .constraintSize({ maxWidth: '40%' })
                  Text(field.text)
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(14)
                    .lineHeight(20)
                    .fontColor($r('sys.color.font_secondary'))
                    .textAlign(TextAlign.End)
                    .wordBreak(WordBreak.BREAK_WORD)
                    .layoutWeight(1)
                }
                .width('100%')
                .constraintSize({ minHeight: 50 })
                .alignItems(VerticalAlign.Center)
                .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              }
              .width('100%')
              .padding(0)
              .onClick((): void => { this.onCopyValue(field.copyText); })
            }, (field: LogDetailField): string => field.key)
          }
          .width('100%')
          .backgroundColor(this.appStyle.palette.cardBackground)
          .borderRadius(22)
          .clip(true)
        }

        if (this.messageChain.length > 0) {
          Column({ space: 10 }) {
            Text(this.messageTitle)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_secondary'))
            ForEach(this.messageChain, (line: string, index: number) => {
              Row({ space: 6 }) {
                if (index > 0) {
                  Text('↳')
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(13)
                    .lineHeight(20)
                    .fontColor($r('sys.color.font_tertiary'))
                }
                Text(line)
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(14)
                  .lineHeight(20)
                  .fontWeight(index > 0 && index === this.messageChain.length - 1 ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(index > 0 && index === this.messageChain.length - 1 ?
                    logLevelInk(this.row.record.level, this.appStyle.palette.brand) : $r('sys.color.font_primary'))
                  .wordBreak(WordBreak.BREAK_WORD)
                  .copyOption(CopyOptions.LocalDevice)
                  .textSelectable(TextSelectableMode.SELECTABLE_UNFOCUSABLE)
                  .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
              .padding({ left: Math.min(index, 3) * 10 })
            }, (line: string, index: number): string => `${index}:${line}`)
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(16)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .borderRadius(22)
        }

        if (this.runId !== '') {
          Button($r('app.string.logs_same_run'), { type: ButtonType.Capsule })
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .backgroundColor(this.appStyle.palette.surfaceBlock)
            .width('100%')
            .height(48)
            .id('logs-same-run')
            .onClick((): void => { this.onShowRun(this.runId); })
        }

        Button($r('app.string.logs_copy_record'), { type: ButtonType.Capsule })
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.appStyle.palette.onBrand)
          .backgroundColor(this.appStyle.palette.brand)
          .width('100%')
          .height(48)
          .id('logs-copy-record')
          .onClick(this.onCopy)
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 8, bottom: 28 })
    }
    .align(Alignment.TopStart)
    .width('100%')
    .height('100%')
  }
}
