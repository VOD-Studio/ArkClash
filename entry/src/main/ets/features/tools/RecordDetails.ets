import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { DiagnosticConnection, DiagnosticDnsRecord } from '../../client/Diagnostics';
import { formatBytes, formatSpeed } from '../../components/Format';
import { uiResourceText } from '../../components/ResourceText';
import { PAGE_GUTTER } from '../../components/Theme';
import {
  connectionIsRejected, connectionRule, ConnectionRecordView, diagnosticEndpoint, recordHostOrIp
} from './RecordLogic';
import { recordColumnTitle, recordFacetText, recordInitiatorText } from './RecordLabels';

interface RecordDetailField {
  key: string;
  title: ResourceStr;
  text: ResourceStr;
  copyText: string;
  danger?: boolean;
}

interface DetailActionItem {
  key: string;
  label: ResourceStr;
  icon: Resource;
  danger?: boolean;
}

function appendRecordDetail(fields: RecordDetailField[], key: string, text: string): void {
  if (text !== '') {
    fields.push({ key: key, title: recordColumnTitle(key), text: text, copyText: text });
  }
}

function connectionCreationTime(start: string): string {
  const date = new Date(start);
  if (!Number.isFinite(date.getTime())) { return start; }
  const month = `${date.getMonth() + 1}`.padStart(2, '0');
  const day = `${date.getDate()}`.padStart(2, '0');
  return `${date.getFullYear()}-${month}-${day} ${date.toTimeString().slice(0, 8)}`;
}

function connectionDurationLabel(duration: number): string {
  const seconds = Math.max(0, Math.floor(duration / 1000));
  if (seconds < 60) { return `${seconds} s`; }
  if (seconds < 3600) { return `${Math.floor(seconds / 60)} min ${seconds % 60} s`; }
  return `${Math.floor(seconds / 3600)} h ${Math.floor(seconds / 60) % 60} min`;
}

function connectionRouteFields(record: DiagnosticConnection): RecordDetailField[] {
  const fields: RecordDetailField[] = [];
  appendRecordDetail(fields, 'rule', connectionRule(record));
  appendRecordDetail(fields, 'specialProxy', record.metadata.specialProxy);
  appendRecordDetail(fields, 'specialRules', record.metadata.specialRules);
  appendRecordDetail(fields, 'dnsMode', record.metadata.dnsMode);
  return fields;
}

function connectionTargetFields(record: DiagnosticConnection): RecordDetailField[] {
  const fields: RecordDetailField[] = [];
  const metadata = record.metadata;
  appendRecordDetail(fields, 'destination', diagnosticEndpoint(metadata.destinationIP, metadata.destinationPort));
  const geo = [metadata.destinationGeoIP.join(' '), metadata.destinationIPASN]
    .filter((part: string): boolean => part.trim() !== '')
    .join(' · ');
  if (geo !== '') {
    fields.push({ key: 'geo', title: $r('app.string.records_detail_location'), text: geo, copyText: geo });
  }
  appendRecordDetail(fields, 'source', diagnosticEndpoint(metadata.sourceIP, metadata.sourcePort));
  appendRecordDetail(fields, 'remoteDestination', metadata.remoteDestination);
  appendRecordDetail(fields, 'download', formatBytes(record.download));
  appendRecordDetail(fields, 'upload', formatBytes(record.upload));
  const start = connectionCreationTime(record.start);
  fields.push({ key: 'creationTime', title: $r('app.string.diagnostics_creation_time'), text: start, copyText: start });
  return fields;
}

function dnsResultFields(record: DiagnosticDnsRecord): RecordDetailField[] {
  const fields: RecordDetailField[] = [];
  if (record.answers.length > 0) {
    const joined = record.answers.join('\n');
    fields.push({ key: 'answers', title: recordColumnTitle('answers'), text: joined, copyText: joined });
  }
  if (record.error !== '') {
    fields.push({ key: 'error', title: recordColumnTitle('error'), text: record.error, copyText: record.error, danger: true });
  }
  appendRecordDetail(fields, 'type', record.type);
  if (record.rcode !== '') {
    fields.push({
      key: 'rcode',
      title: recordColumnTitle('rcode'),
      text: record.rcode,
      copyText: record.rcode,
      danger: record.rcode !== 'NOERROR'
    });
  }
  return fields;
}

function dnsQueryFields(record: DiagnosticDnsRecord): RecordDetailField[] {
  const fields: RecordDetailField[] = [];
  fields.push({
    key: 'upstream',
    title: recordColumnTitle('upstream'),
    text: record.upstream === '' ? '—' : record.upstream,
    copyText: record.upstream
  });
  fields.push({
    key: 'cache',
    title: recordColumnTitle('cache'),
    text: recordFacetText('cache', record.cached ? 'true' : 'false'),
    copyText: record.cached ? 'true' : 'false'
  });
  appendRecordDetail(fields, 'elapsed', `${record.delay} ms`);
  fields.push({
    key: 'initiator',
    title: recordColumnTitle('initiator'),
    text: recordInitiatorText(record.initiator),
    copyText: record.initiator
  });
  return fields;
}

@ComponentV2
struct DetailKvSection {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param titleText: ResourceStr = '';
  @Param fields: RecordDetailField[] = [];
  @Param chains: string[] | undefined = undefined;
  @Event onCopy: (text: string) => void = () => {};

  build() {
    Column({ space: 6 }) {
      if (this.titleText !== '') {
        Text(this.titleText)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontWeight(600)
          .fontColor($r('sys.color.font_secondary'))
          .width('100%')
          .padding({ left: 4, right: 4 })
      }
      Column() {
        ForEach(this.fields, (field: RecordDetailField, index: number) => {
          if (index > 0) {
            Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
          }
          Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
            Row({ space: 16 }) {
              Text(field.title)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(15)
                .fontColor($r('sys.color.font_secondary'))
                .constraintSize({ maxWidth: '42%' })
              Text(field.text)
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(15)
                .fontColor(field.danger === true ? $r('app.color.status_error') : $r('sys.color.font_primary'))
                .fontFeature('"tnum" on')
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
          .borderRadius(0)
          .backgroundColor(Color.Transparent)
          .onClick((): void => {
            if (field.copyText !== '') {
              this.onCopy(field.copyText);
            }
          })
        }, (field: RecordDetailField): string => field.key)

        if (this.chains !== undefined && this.chains.length > 0) {
          if (this.fields.length > 0) {
            Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
          }
          Row({ space: 16 }) {
            Text($r('app.string.diagnostics_exit'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(15)
              .fontColor($r('sys.color.font_secondary'))
              .constraintSize({ maxWidth: '35%' })
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End, alignItems: ItemAlign.Center }) {
              ForEach(this.chains, (hop: string, index: number) => {
                Row({ space: 4 }) {
                  if (index > 0) {
                    Text('→')
                      .fontFamily(this.appStyle.fontFamily)
                      .fontSize(12)
                      .fontColor($r('sys.color.font_tertiary'))
                  }
                  Text(hop)
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('sys.color.font_primary'))
                    .wordBreak(WordBreak.BREAK_WORD)
                    .flexShrink(1)
                }
                .constraintSize({ maxWidth: '100%' })
                .margin({ left: 4, top: 2, bottom: 2 })
              }, (hop: string, index: number): string => `${index}:${hop}`)
            }
            .layoutWeight(1)
          }
          .width('100%')
          .constraintSize({ minHeight: 50 })
          .alignItems(VerticalAlign.Center)
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
        }
      }
      .width('100%')
      .backgroundColor(this.appStyle.palette.cardBackground)
      .borderRadius(16)
      .clip(true)
    }
    .width('100%')
  }
}

@ComponentV2
struct DetailActionCard {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param items: DetailActionItem[] = [];
  @Event onTrigger: (key: string) => void = () => {};

  build() {
    Column() {
      ForEach(this.items, (item: DetailActionItem, index: number) => {
        if (index > 0) {
          Divider().color(this.appStyle.palette.divider).margin({ left: 52, right: 16 })
        }
        Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
          Row({ space: 14 }) {
            SymbolGlyph(item.icon)
              .fontSize(20)
              .fontColor([item.danger === true ? $r('app.color.status_error') : $r('sys.color.icon_primary')])
            Text(item.label)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(item.danger === true ? $r('app.color.status_error') : $r('sys.color.font_primary'))
              .layoutWeight(1)
              .textAlign(TextAlign.Start)
          }
          .width('100%')
          .constraintSize({ minHeight: 52 })
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding(0)
        .borderRadius(0)
        .backgroundColor(Color.Transparent)
        .accessibilityText(uiResourceText(this.getUIContext(), item.label))
        .onClick((): void => { this.onTrigger(item.key); })
      }, (item: DetailActionItem): string => item.key)
    }
    .width('100%')
    .backgroundColor(this.appStyle.palette.cardBackground)
    .borderRadius(16)
    .clip(true)
  }
}

@ComponentV2
export struct ConnectionRecordDetails {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param record: ConnectionRecordView | undefined = undefined;
  @Param live: boolean = true;
  @Param canClose: boolean = false;
  @Event onCopy: (text: string) => void = () => {};
  @Event onAddRule: (target: string) => void = () => {};
  @Event onRuleTest: (target: string) => void = () => {};
  @Event onCloseConnection: () => void = () => {};

  @Computed
  get routeFields(): RecordDetailField[] {
    return this.record === undefined ? [] : connectionRouteFields(this.record.connection);
  }

  @Computed
  get targetFields(): RecordDetailField[] {
    return this.record === undefined ? [] : connectionTargetFields(this.record.connection);
  }

  @Computed
  get chains(): string[] {
    return this.record?.connection.chains.slice().reverse() ?? [];
  }

  private targetHost(): string {
    return this.record === undefined ? '' : recordHostOrIp(this.record.connection);
  }

  private headerSubtitle(): string {
    if (this.record === undefined) { return ''; }
    const proto = this.record.connection.metadata.network.toUpperCase();
    if (this.live) {
      const dur = connectionDurationLabel(this.record.duration);
      return proto !== '' ? `${proto} · ${dur}` : dur;
    }
    return connectionCreationTime(this.record.connection.start);
  }

  private quickActions(): DetailActionItem[] {
    return [
      { key: 'rule', label: $r('app.string.records_action_add_rule'), icon: $r('sys.symbol.list_bullet') },
      { key: 'test', label: $r('app.string.records_action_test_address'), icon: $r('sys.symbol.scope') }
    ];
  }

  private closeActions(): DetailActionItem[] {
    return [
      { key: 'close', label: $r('app.string.diagnostics_close_one'), icon: $r('sys.symbol.xmark'), danger: true }
    ];
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        if (this.record !== undefined) {
          Column({ space: 4 }) {
            Text(this.targetHost() || $r('app.string.diagnostics_unknown'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(18)
              .fontWeight(600)
              .fontColor($r('sys.color.font_primary'))
              .wordBreak(WordBreak.BREAK_WORD)
              .width('100%')
            Text(this.headerSubtitle())
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
              .fontFeature('"tnum" on')
              .width('100%')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          if (this.live) {
            Row({ space: 10 }) {
              Column({ space: 4 }) {
                Text($r('app.string.diagnostics_download'))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
                Text(formatSpeed(this.record.downloadSpeed))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(18)
                  .fontWeight(600)
                  .fontColor(this.appStyle.palette.brand)
                  .fontFeature('"tnum" on')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .backgroundColor(this.appStyle.palette.cardBackground)
              .borderRadius(16)

              Column({ space: 4 }) {
                Text($r('app.string.diagnostics_upload'))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
                Text(formatSpeed(this.record.uploadSpeed))
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(18)
                  .fontWeight(600)
                  .fontColor($r('app.color.upload'))
                  .fontFeature('"tnum" on')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .backgroundColor(this.appStyle.palette.cardBackground)
              .borderRadius(16)
            }
            .width('100%')
          }

          if (!this.live && connectionIsRejected(this.record.connection)) {
            DetailKvSection({
              titleText: $r('app.string.records_detail_failure'),
              fields: [{
                key: 'reject',
                title: $r('app.string.records_detail_reason'),
                text: $r('app.string.records_rejected_by_rule'),
                copyText: '',
                danger: true
              }],
              onCopy: (text: string): void => { this.onCopy(text); }
            })
          }

          DetailKvSection({
            titleText: $r('app.string.records_detail_route'),
            fields: this.routeFields,
            chains: this.chains,
            onCopy: (text: string): void => { this.onCopy(text); }
          })

          if (this.targetFields.length > 0) {
            DetailKvSection({
              titleText: $r('app.string.diagnostics_target'),
              fields: this.targetFields,
              onCopy: (text: string): void => { this.onCopy(text); }
            })
          }

          if (this.targetHost() !== '') {
            DetailActionCard({
              items: this.quickActions(),
              onTrigger: (key: string): void => {
                const target = this.targetHost();
                if (key === 'rule') { this.onAddRule(target); }
                else if (key === 'test') { this.onRuleTest(target); }
              }
            })
          }

          if (this.live && this.canClose) {
            DetailActionCard({
              items: this.closeActions(),
              onTrigger: (_key: string): void => { this.onCloseConnection(); }
            })
          }
        }
      }
      .width('100%')
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 8, bottom: 28 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.TopStart)
  }
}

@ComponentV2
export struct DnsRecordDetails {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param record: DiagnosticDnsRecord | undefined = undefined;
  @Param interruptions: number = 0;
  @Param dropped: number = 0;
  @Param evicted: number = 0;
  @Event onCopy: (text: string) => void = () => {};
  @Event onAddRule: (target: string) => void = () => {};
  @Event onRuleTest: (target: string) => void = () => {};

  @Computed
  get resultFields(): RecordDetailField[] {
    return this.record === undefined ? [] : dnsResultFields(this.record);
  }

  @Computed
  get queryFields(): RecordDetailField[] {
    return this.record === undefined ? [] : dnsQueryFields(this.record);
  }

  private quickActions(): DetailActionItem[] {
    return [
      { key: 'rule', label: $r('app.string.records_action_add_rule'), icon: $r('sys.symbol.list_bullet') },
      { key: 'test', label: $r('app.string.records_action_test_address'), icon: $r('sys.symbol.scope') }
    ];
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        if (this.record !== undefined) {
          Column({ space: 4 }) {
            Text(this.record.domain)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(18)
              .fontWeight(600)
              .fontColor($r('sys.color.font_primary'))
              .wordBreak(WordBreak.BREAK_WORD)
              .width('100%')
            Text(connectionCreationTime(this.record.time))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
              .fontFeature('"tnum" on')
              .width('100%')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          DetailKvSection({
            titleText: $r('app.string.diagnostics_result'),
            fields: this.resultFields,
            onCopy: (text: string): void => { this.onCopy(text); }
          })

          DetailKvSection({
            titleText: $r('app.string.records_detail_query'),
            fields: this.queryFields,
            onCopy: (text: string): void => { this.onCopy(text); }
          })

          if (this.record.domain !== '') {
            DetailActionCard({
              items: this.quickActions(),
              onTrigger: (key: string): void => {
                if (this.record === undefined) { return; }
                if (key === 'rule') { this.onAddRule(this.record.domain); }
                else if (key === 'test') { this.onRuleTest(this.record.domain); }
              }
            })
          }

          if (this.interruptions > 0 || this.dropped > 0 || this.evicted > 0) {
            Text($r('app.string.diagnostics_gap', this.interruptions, this.dropped, this.evicted))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
          }
        }
      }
      .width('100%')
      .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 8, bottom: 28 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.TopStart)
  }
}
