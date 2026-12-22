import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import {
  fetchMitmCaptureBody, fetchMitmCaptureDetail, MitmCaptureBodyPayload, MitmCaptureDetail, MitmWsFrame
} from '../../client/MitmCaptures';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { formatBytes } from '../../components/Format';
import { HeaderMoreButton, MenuSwitch } from '../../components/HeaderMenu';
import { ExpandChevron, InlineExpand } from '../../components/InlineExpand';
import { DetailKvSection, DetailLabel, DetailMetricTile, RecordDetailField } from '../../components/RecordDetailParts';
import { ScrollSheet } from '../../components/ScrollSheet';
import { ChoiceChip, SETTLE_SPRING, SHEET_CARD_RADIUS, SheetIconButton } from '../../components/SheetParts';
import { SourceCodeViewer } from '../../components/SourceCodeViewer';
import { SymbolIcon } from '../../components/SymbolIcon';
import { HEADER_GAP, PAGE_GUTTER } from '../../components/Theme';
import { TieredMenu, TieredRow } from '../../components/TieredMenu';
import { adaptiveSheet } from '../../components/WindowInsets';
import {
  buildCurlCommand, formatCaptureClock, formatHexPreview, formatMillis, mitmStatusBadge, tryPrettyJson
} from './MitmLabels';

interface TimingPhaseItem {
  key: string;
  label: ResourceStr;
  ms: number;
  color: ResourceColor;
}

const PREVIEW_CHAR_LIMIT = 4096;

/** 抓包详情抽屉：提供概览、请求/响应头与正文（支持格式化 JSON、图片预览与 SourceCodeViewer）、时序瀑布与 WS 帧检视。 */
@ComponentV2
export struct MitmCaptureDetailSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require captureId: number;
  @Param reduceMotion: boolean = true;
  @Event onCopy: (text: string) => void = (_text: string): void => {};
  @Event onReplay: (detail: MitmCaptureDetail) => void = (_detail: MitmCaptureDetail): void => {};
  @Event onExportHar: (id: number) => void = (_id: number): void => {};
  @Event onDelete: (id: number) => void = (_id: number): void => {};
  @Event onClose: () => void = (): void => {};

  @Local private detail: MitmCaptureDetail | undefined = undefined;
  @Local private loading: boolean = true;
  @Local private loadError: string = '';
  @Local private activeTab: number = 0;
  @Local private reqHeadersOpen: boolean = true;
  @Local private resHeadersOpen: boolean = true;
  @Local private reqBody: MitmCaptureBodyPayload | undefined = undefined;
  @Local private resBody: MitmCaptureBodyPayload | undefined = undefined;
  @Local private reqBodyLoading: boolean = false;
  @Local private resBodyLoading: boolean = false;
  @Local private reqBodyMode: 'pretty' | 'raw' | 'base64' = 'pretty';
  @Local private resBodyMode: 'pretty' | 'raw' | 'base64' = 'pretty';
  @Local private resImageMap: image.PixelMap | undefined = undefined;
  @Local private timingsShown: boolean = false;
  @Local private expandedWsIndexes: number[] = [];
  @Local private viewerShown: boolean = false;
  @Local private viewerTitle: ResourceStr = '';
  @Local private viewerText: string = '';
  private readonly scroller: Scroller = new Scroller();
  private readonly moreMenu: MenuSwitch = new MenuSwitch();
  private pendingMenuAction: 'export' | 'delete' | undefined = undefined;
  private generation: number = 0;

  aboutToAppear(): void {
    this.loadDetail();
  }

  aboutToDisappear(): void {
    ++this.generation;
    this.releaseImage();
  }

  private releaseImage(): void {
    if (this.resImageMap !== undefined) {
      this.resImageMap.release().catch((): void => {});
      this.resImageMap = undefined;
    }
  }

  private filesDir(): string {
    return (this.getUIContext().getHostContext() as common.UIAbilityContext).filesDir;
  }

  private async loadDetail(): Promise<void> {
    const gen = ++this.generation;
    this.loading = true;
    this.loadError = '';
    try {
      const loaded = await fetchMitmCaptureDetail(this.filesDir(), this.captureId);
      if (gen !== this.generation) {
        return;
      }
      this.detail = loaded;
    } catch (error) {
      if (gen === this.generation) {
        this.loadError = (error as Error).message;
      }
    } finally {
      if (gen === this.generation) {
        this.loading = false;
      }
    }
  }

  private async ensureBody(side: 'request' | 'response'): Promise<void> {
    const d = this.detail;
    if (d === undefined) {
      return;
    }
    if (side === 'request') {
      if (this.reqBody !== undefined || this.reqBodyLoading || d.request_body.stored_bytes === 0) {
        return;
      }
      this.reqBodyLoading = true;
      const gen = this.generation;
      try {
        const body = await fetchMitmCaptureBody(this.filesDir(), d.id, 'request');
        if (gen === this.generation) {
          this.reqBody = body;
        }
      } catch (_error) {
        // 读取失败保持空态，用户可重新切换。
      } finally {
        if (gen === this.generation) {
          this.reqBodyLoading = false;
        }
      }
    } else {
      if (this.resBody !== undefined || this.resBodyLoading || d.response_body.stored_bytes === 0) {
        return;
      }
      this.resBodyLoading = true;
      const gen = this.generation;
      try {
        const body = await fetchMitmCaptureBody(this.filesDir(), d.id, 'response');
        if (gen !== this.generation) {
          return;
        }
        this.resBody = body;
        if (body.isImage && body.binary.byteLength > 0) {
          this.decodeImagePreview(body.binary, gen);
        }
      } catch (_error) {
        // 忽略正文解码错误。
      } finally {
        if (gen === this.generation) {
          this.resBodyLoading = false;
        }
      }
    }
  }

  private async decodeImagePreview(buffer: ArrayBuffer, gen: number): Promise<void> {
    try {
      const src = image.createImageSource(buffer);
      try {
        const pm = await src.createPixelMap();
        if (gen !== this.generation) {
          pm.release().catch((): void => {});
          return;
        }
        this.releaseImage();
        this.resImageMap = pm;
      } finally {
        src.release().catch((): void => {});
      }
    } catch (_error) {
      // 图片损坏时回退到十六进制视图。
    }
  }

  private tabOptions(): CapsuleSegOption[] {
    const list: CapsuleSegOption[] = [
      { key: 'overview', label: $r('app.string.mitm_tab_overview') },
      { key: 'request', label: $r('app.string.mitm_tab_request') },
      { key: 'response', label: $r('app.string.mitm_tab_response') },
      { key: 'timings', label: $r('app.string.mitm_tab_timings') }
    ];
    if (this.detail !== undefined && this.detail.ws_frames.length > 0) {
      list.push({ key: 'ws', label: 'WS' });
    }
    return list;
  }

  private selectTab(index: number): void {
    this.activeTab = index;
    if (index === 1) {
      this.ensureBody('request');
    } else if (index === 2) {
      this.ensureBody('response');
    } else if (index === 3) {
      this.timingsShown = this.reduceMotion;
      if (!this.reduceMotion) {
        setTimeout((): void => { this.timingsShown = true; }, 20);
      }
    }
  }

  private headingText(): string {
    if (this.detail === undefined) {
      return `#${this.captureId}`;
    }
    return `${this.detail.method || 'GET'} ${this.detail.host}`;
  }

  private subheadingText(): string {
    const d = this.detail;
    if (d === undefined) {
      return '';
    }
    const status = d.response_status !== null ?
      `${d.response_status}${d.response_reason ? ` ${d.response_reason}` : ''}` : d.status;
    const proto = d.http_version || (d.is_tls ? 'HTTPS' : 'HTTP');
    return `${status} · ${proto} · ${formatMillis(d.timings.total_ms)} · ${formatBytes(d.response_body.total_bytes)}`;
  }

  private moreRows(): TieredRow[] {
    return [
      { key: 'copyUrl', label: $r('app.string.mitm_action_copy_url'), icon: $r('sys.symbol.rectangle_on_rectangle') },
      { key: 'copyCurl', label: $r('app.string.mitm_action_copy_curl'), icon: $r('sys.symbol.doc_plaintext') },
      { key: 'exportHar', label: $r('app.string.mitm_action_export_har'), icon: $r('sys.symbol.arrow_down_circle') },
      { key: 'delete', label: $r('app.string.action_delete'), icon: $r('sys.symbol.trash'), danger: true, divider: true }
    ];
  }

  private handleMoreRow(key: string): void {
    const d = this.detail;
    if (d === undefined) {
      return;
    }
    if (key === 'copyUrl') {
      this.onCopy(d.effective_url || d.original_url);
    } else if (key === 'copyCurl') {
      this.onCopy(buildCurlCommand(d, this.reqBody?.text));
    } else if (key === 'exportHar') {
      this.pendingMenuAction = 'export';
    } else if (key === 'delete') {
      this.pendingMenuAction = 'delete';
    }
  }

  private overviewFields(d: MitmCaptureDetail): RecordDetailField[] {
    const fields: RecordDetailField[] = [
      {
        key: 'url',
        title: $r('app.string.mitm_field_url'),
        text: d.original_url,
        copyText: d.original_url,
        mono: true
      }
    ];
    if (d.effective_url !== '' && d.effective_url !== d.original_url) {
      fields.push({
        key: 'effective_url',
        title: $r('app.string.mitm_field_effective_url'),
        text: d.effective_url,
        copyText: d.effective_url,
        mono: true
      });
    }
    fields.push({
      key: 'protocol',
      title: $r('app.string.mitm_field_protocol'),
      text: `${d.http_version || 'HTTP'}${d.is_tls ? ' · TLS' : ''}${d.sni ? ` (SNI: ${d.sni})` : ''}`,
      copyText: d.sni ?? d.host
    });
    if (d.server_ip !== null && d.server_ip !== '') {
      const endpoint = `${d.server_ip}:${d.port}`;
      fields.push({
        key: 'server',
        title: $r('app.string.mitm_field_server'),
        text: endpoint,
        copyText: endpoint,
        mono: true
      });
    }
    if (d.client_addr !== null && d.client_addr !== '') {
      fields.push({
        key: 'client',
        title: $r('app.string.mitm_field_client'),
        text: d.client_addr,
        copyText: d.client_addr,
        mono: true
      });
    }
    fields.push({
      key: 'started',
      title: $r('app.string.mitm_field_started'),
      text: `${formatCaptureClock(d.started_at_unix_ms)} (#${d.id})`,
      copyText: d.started_at
    });
    if (d.replayed_from !== null) {
      fields.push({
        key: 'replayed',
        title: $r('app.string.mitm_field_replayed_from'),
        text: `#${d.replayed_from}`,
        copyText: `${d.replayed_from}`
      });
    }
    return fields;
  }

  private timingPhases(d: MitmCaptureDetail): TimingPhaseItem[] {
    const t = d.timings;
    const phases: TimingPhaseItem[] = [];
    if (t.dns_ms !== undefined && t.dns_ms > 0) {
      phases.push({ key: 'dns', label: 'DNS', ms: t.dns_ms, color: this.appStyle.palette.dashSeriesSecondary });
    }
    if (t.connect_ms !== undefined && t.connect_ms > 0) {
      phases.push({ key: 'tcp', label: 'TCP', ms: t.connect_ms, color: $r('app.color.upload') });
    }
    if (t.tls_ms !== undefined && t.tls_ms > 0) {
      phases.push({ key: 'tls', label: 'TLS', ms: t.tls_ms, color: $r('app.color.warning') });
    }
    if (t.send_ms !== undefined && t.send_ms > 0) {
      phases.push({ key: 'send', label: $r('app.string.mitm_timing_send'), ms: t.send_ms,
        color: this.appStyle.palette.brand });
    }
    if (t.wait_ms !== undefined && t.wait_ms > 0) {
      phases.push({ key: 'wait', label: 'TTFB', ms: t.wait_ms, color: $r('app.color.status_connected') });
    }
    if (t.receive_ms !== undefined && t.receive_ms > 0) {
      phases.push({ key: 'recv', label: $r('app.string.mitm_timing_receive'), ms: t.receive_ms,
        color: this.appStyle.palette.brand });
    }
    return phases;
  }

  private formattedBodyText(body: MitmCaptureBodyPayload, mode: 'pretty' | 'raw' | 'base64'): string {
    if (mode === 'base64') {
      return body.base64;
    }
    if (body.isBinary) {
      return formatHexPreview(body.binary, 512);
    }
    if (mode === 'pretty') {
      return tryPrettyJson(body.text);
    }
    return body.text;
  }

  private openFullBodyViewer(title: ResourceStr, fullText: string): void {
    this.viewerTitle = title;
    this.viewerText = fullText;
    this.viewerShown = true;
  }

  private toggleWsFrame(index: number): void {
    const exists = this.expandedWsIndexes.includes(index);
    this.expandedWsIndexes = exists ?
      this.expandedWsIndexes.filter((i: number): boolean => i !== index) :
      [...this.expandedWsIndexes, index];
  }

  @Builder
  MoreMenuBuilder() {
    TieredMenu({
      rows: this.moreRows(),
      motionEnabled: !this.reduceMotion,
      onRow: (key: string): void => this.handleMoreRow(key),
      onClose: (): void => this.moreMenu.close()
    })
  }

  @Builder
  HeaderActions() {
    Row({ space: HEADER_GAP }) {
      SheetIconButton({
        icon: $r('sys.symbol.paperplane'),
        label: $r('app.string.mitm_action_replay'),
        available: this.detail !== undefined,
        motionEnabled: !this.reduceMotion,
        onPress: (): void => {
          if (this.detail !== undefined) {
            this.onReplay(this.detail);
          }
        }
      })
      HeaderMoreButton({
        menu: (): void => this.MoreMenuBuilder(),
        available: this.detail !== undefined,
        motionEnabled: !this.reduceMotion,
        menuSwitch: this.moreMenu,
        bareMenu: true,
        onMenuDisappear: (): void => {
          const act = this.pendingMenuAction;
          this.pendingMenuAction = undefined;
          if (act === 'export' && this.detail !== undefined) {
            this.onExportHar(this.detail.id);
          } else if (act === 'delete' && this.detail !== undefined) {
            this.onDelete(this.detail.id);
          }
        }
      })
    }
  }

  @Builder
  HeadersCard(headers: Array<[string, string]>, isReq: boolean) {
    Column() {
      Row({ space: 8 }) {
        Text($r('app.string.mitm_headers_title', headers.length))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
        ExpandChevron({ expanded: isReq ? this.reqHeadersOpen : this.resHeadersOpen, reduceMotion: this.reduceMotion })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 13, bottom: 13 })
      .onClick((): void => {
        if (isReq) {
          this.reqHeadersOpen = !this.reqHeadersOpen;
        } else {
          this.resHeadersOpen = !this.resHeadersOpen;
        }
      })

      InlineExpand({ expanded: isReq ? this.reqHeadersOpen : this.resHeadersOpen, reduceMotion: this.reduceMotion }) {
        Column() {
          if (headers.length === 0) {
            Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
            Text($r('app.string.mitm_headers_empty'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
              .padding(16)
          } else {
            ForEach(headers, (pair: [string, string], index: number): void => {
              Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
              Row({ space: 10 }) {
                Text(pair[0])
                  .fontFamily('monospace')
                  .fontSize(12.5)
                  .fontWeight(600)
                  .fontColor(this.appStyle.palette.brand)
                  .constraintSize({ minWidth: 88, maxWidth: '40%' })
                Text(pair[1])
                  .fontFamily('monospace')
                  .fontSize(12.5)
                  .lineHeight(18)
                  .fontColor($r('sys.color.font_primary'))
                  .wordBreak(WordBreak.BREAK_ALL)
                  .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
              .padding({ left: 16, right: 16, top: 9, bottom: 9 })
              .onClick((): void => this.onCopy(`${pair[0]}: ${pair[1]}`))
            }, (pair: [string, string], index: number): string => `${index}:${pair[0]}`)
          }
        }
        .width('100%')
      }
    }
    .width('100%')
    .borderRadius(SHEET_CARD_RADIUS)
    .clip(true)
    .backgroundColor(this.appStyle.palette.cardBackground)
  }

  @Builder
  BodyCard(side: 'request' | 'response') {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text($r('app.string.mitm_body_title'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
        if (this.detail !== undefined) {
          Text(formatBytes(side === 'request' ?
            this.detail.request_body.total_bytes : this.detail.response_body.total_bytes))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .fontFeature('"tnum" on')
            .fontColor($r('sys.color.font_secondary'))
        }
        if ((side === 'request' ? this.detail?.request_body.truncated : this.detail?.response_body.truncated) === true) {
          Text($r('app.string.mitm_body_truncated'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(11)
            .fontWeight(600)
            .fontColor($r('app.color.warning'))
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .borderRadius(8)
            .backgroundColor($r('app.color.warning_soft'))
        }
        Blank()
        if ((side === 'request' ? this.reqBody : this.resBody) !== undefined) {
          Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
            Text($r('app.string.mitm_body_fullscreen'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .fontWeight(600)
              .fontColor(this.appStyle.palette.brand)
          }
          .height(28)
          .padding({ left: 10, right: 10 })
          .backgroundColor(this.appStyle.palette.brandSoft)
          .onClick((): void => {
            const payload = side === 'request' ? this.reqBody : this.resBody;
            if (payload !== undefined) {
              const mode = side === 'request' ? this.reqBodyMode : this.resBodyMode;
              this.openFullBodyViewer(
                side === 'request' ? $r('app.string.mitm_tab_request') : $r('app.string.mitm_tab_response'),
                this.formattedBodyText(payload, mode)
              );
            }
          })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if ((side === 'request' ? this.reqBodyLoading : this.resBodyLoading)) {
        Row({ space: 8 }) {
          LoadingProgress().width(18).height(18).color(this.appStyle.palette.brand)
          Text($r('app.string.mitm_body_loading'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .height(64)
        .justifyContent(FlexAlign.Center)
      } else if ((side === 'request' ? this.detail?.request_body.stored_bytes : this.detail?.response_body.stored_bytes) === 0) {
        Text($r('app.string.mitm_body_empty'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
          .padding({ top: 6, bottom: 6 })
      } else if ((side === 'request' ? this.reqBody : this.resBody) !== undefined) {
        if (side === 'response' && this.resBody?.isImage === true && this.resImageMap !== undefined) {
          Image(this.resImageMap)
            .width('100%')
            .constraintSize({ maxHeight: 280 })
            .objectFit(ImageFit.Contain)
            .borderRadius(12)
            .backgroundColor(this.appStyle.palette.surfaceBlock)
        } else {
          Row({ space: 8 }) {
            ChoiceChip({
              label: $r('app.string.mitm_body_mode_pretty'),
              selected: (side === 'request' ? this.reqBodyMode : this.resBodyMode) === 'pretty',
              tone: 'brand',
              mono: false,
              motion: !this.reduceMotion,
              onTap: (): void => {
                if (side === 'request') { this.reqBodyMode = 'pretty'; } else { this.resBodyMode = 'pretty'; }
              }
            })
            ChoiceChip({
              label: $r('app.string.mitm_body_mode_raw'),
              selected: (side === 'request' ? this.reqBodyMode : this.resBodyMode) === 'raw',
              tone: 'brand',
              mono: false,
              motion: !this.reduceMotion,
              onTap: (): void => {
                if (side === 'request') { this.reqBodyMode = 'raw'; } else { this.resBodyMode = 'raw'; }
              }
            })
            ChoiceChip({
              label: 'Base64',
              selected: (side === 'request' ? this.reqBodyMode : this.resBodyMode) === 'base64',
              tone: 'brand',
              mono: true,
              motion: !this.reduceMotion,
              onTap: (): void => {
                if (side === 'request') { this.reqBodyMode = 'base64'; } else { this.resBodyMode = 'base64'; }
              }
            })
          }
          .width('100%')

          Text(this.previewSnippet(side))
            .fontFamily('monospace')
            .fontSize(12)
            .lineHeight(18)
            .fontColor($r('sys.color.font_primary'))
            .wordBreak(WordBreak.BREAK_ALL)
            .width('100%')
            .padding(12)
            .borderRadius(12)
            .backgroundColor(this.appStyle.palette.surfaceBlock)
            .onClick((): void => {
              const payload = side === 'request' ? this.reqBody : this.resBody;
              if (payload !== undefined) {
                const mode = side === 'request' ? this.reqBodyMode : this.resBodyMode;
                this.onCopy(this.formattedBodyText(payload, mode));
              }
            })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
  }

  private previewSnippet(side: 'request' | 'response'): string {
    const payload = side === 'request' ? this.reqBody : this.resBody;
    if (payload === undefined) {
      return '';
    }
    const mode = side === 'request' ? this.reqBodyMode : this.resBodyMode;
    const text = this.formattedBodyText(payload, mode);
    return text.length > PREVIEW_CHAR_LIMIT ? `${text.slice(0, PREVIEW_CHAR_LIMIT)}\n…` : text;
  }

  @Builder
  OverviewPane(d: MitmCaptureDetail) {
    Row({ space: 8 }) {
      DetailMetricTile({
        label: $r('app.string.mitm_metric_status'),
        valueText: d.response_status !== null ? `${d.response_status}` : d.status,
        valueColor: mitmStatusBadge(d.response_status, d.status, this.appStyle.palette).ink
      })
        .layoutWeight(1)
      DetailMetricTile({
        label: $r('app.string.mitm_metric_duration'),
        valueText: formatMillis(d.timings.total_ms)
      })
        .layoutWeight(1)
      DetailMetricTile({
        label: $r('app.string.mitm_metric_size'),
        valueText: formatBytes(d.response_body.total_bytes)
      })
        .layoutWeight(1)
    }
    .width('100%')

    if (d.rule_tags.length > 0 || d.short_circuited) {
      Row({ space: 6 }) {
        if (d.short_circuited) {
          Text($r('app.string.mitm_tag_local'))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .fontWeight(600)
            .fontColor($r('app.color.success_foreground'))
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(12)
            .backgroundColor($r('app.color.success_soft'))
        }
        ForEach(d.rule_tags, (tag: string, idx: number): void => {
          Text(tag)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12)
            .fontWeight(600)
            .fontColor(this.appStyle.palette.brand)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(12)
            .backgroundColor(this.appStyle.palette.brandSoft)
        }, (tag: string, idx: number): string => `${idx}:${tag}`)
      }
      .width('100%')
    }

    DetailLabel({ text: $r('app.string.mitm_section_transaction'), first: true })
    DetailKvSection({
      fields: this.overviewFields(d),
      keyWidth: 80,
      onCopy: (text: string): void => this.onCopy(text)
    })
  }

  @Builder
  TimingsPane(d: MitmCaptureDetail) {
    Column({ space: 12 }) {
      ForEach(this.timingPhases(d), (phase: TimingPhaseItem, index: number): void => {
        Row({ space: 10 }) {
          Text(phase.label)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
            .width(60)
          Stack({ alignContent: Alignment.Start }) {
            Row()
              .width('100%')
              .height(10)
              .borderRadius(5)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
            Row()
              .width(`${Math.max(5, Math.min(100, Math.round((phase.ms / Math.max(1, d.timings.total_ms ?? phase.ms)) * 100)))}%`)
              .height(10)
              .borderRadius(5)
              .backgroundColor(phase.color)
              .scale({ x: this.timingsShown ? 1 : 0, y: 1, centerX: 0, centerY: '50%' })
              .animation(this.reduceMotion ? { duration: 0 } : { curve: SETTLE_SPRING, delay: index * 35 })
          }
          .layoutWeight(1)
          Text(formatMillis(phase.ms))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .fontWeight(600)
            .fontFeature('"tnum" on')
            .fontColor($r('sys.color.font_primary'))
            .textAlign(TextAlign.End)
            .width(64)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }, (phase: TimingPhaseItem): string => phase.key)

      Divider().color(this.appStyle.palette.divider)

      Row() {
        Text($r('app.string.mitm_timing_total'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
        Text(formatMillis(d.timings.total_ms))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15)
          .fontWeight(700)
          .fontFeature('"tnum" on')
          .fontColor(this.appStyle.palette.brand)
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
  }

  @Builder
  WsPane(d: MitmCaptureDetail) {
    Column({ space: 8 }) {
      ForEach(d.ws_frames, (frame: MitmWsFrame, index: number): void => {
        Column() {
          Row({ space: 8 }) {
            SymbolIcon({
              symbol: frame.direction === 'client_to_server' ? $r('sys.symbol.arrow_up') : $r('sys.symbol.arrow_down'),
              iconSize: 15,
              iconColor: frame.direction === 'client_to_server' ? $r('app.color.upload') : this.appStyle.palette.brand
            })
            Text(frame.opcode === 1 ? 'TEXT' : (frame.opcode === 2 ? 'BIN' : `OP ${frame.opcode}`))
              .fontFamily('monospace')
              .fontSize(11)
              .fontWeight(700)
              .fontColor(frame.direction === 'client_to_server' ? $r('app.color.upload') : this.appStyle.palette.brand)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(6)
              .backgroundColor(frame.direction === 'client_to_server' ?
                $r('app.color.upload_soft') : this.appStyle.palette.brandSoft)
            Text(frame.payload_text ?? `[${formatBytes(frame.total_bytes)}]`)
              .fontFamily('monospace')
              .fontSize(12.5)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(formatCaptureClock(frame.timestamp_unix_ms))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(11.5)
              .fontFeature('"tnum" on')
              .fontColor($r('sys.color.font_tertiary'))
            ExpandChevron({ expanded: this.expandedWsIndexes.includes(index), reduceMotion: this.reduceMotion })
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 11, bottom: 11 })
          .alignItems(VerticalAlign.Center)
          .onClick((): void => this.toggleWsFrame(index))

          InlineExpand({ expanded: this.expandedWsIndexes.includes(index), reduceMotion: this.reduceMotion }) {
            Column({ space: 6 }) {
              Divider().color(this.appStyle.palette.divider).margin({ left: 14, right: 14 })
              Text(frame.payload_text !== null ? tryPrettyJson(frame.payload_text) : frame.payload_base64)
                .fontFamily('monospace')
                .fontSize(12)
                .lineHeight(18)
                .fontColor($r('sys.color.font_primary'))
                .wordBreak(WordBreak.BREAK_ALL)
                .width('100%')
                .padding(12)
                .borderRadius(10)
                .backgroundColor(this.appStyle.palette.surfaceBlock)
                .margin({ left: 14, right: 14, bottom: 12 })
                .onClick((): void => this.onCopy(frame.payload_text ?? frame.payload_base64))
            }
            .width('100%')
          }
        }
        .width('100%')
        .borderRadius(14)
        .clip(true)
        .backgroundColor(this.appStyle.palette.cardBackground)
      }, (frame: MitmWsFrame, index: number): string => `${index}:${frame.timestamp_unix_ms}:${frame.total_bytes}`)
    }
    .width('100%')
  }

  @Builder
  FullViewerSheet() {
    SourceCodeViewer({
      titleText: this.viewerTitle,
      subtitleText: this.detail?.host ?? '',
      sourceText: this.viewerText,
      mode: 'yaml',
      reduceMotion: this.reduceMotion,
      onClose: (): void => { this.viewerShown = false; }
    })
  }

  build() {
    ScrollSheet({
      heading: this.headingText(),
      subheading: this.subheadingText(),
      dragBar: false,
      actions: (): void => this.HeaderActions(),
      showClose: true,
      scroller: this.scroller,
      onClose: (): void => this.onClose()
    }) {
      Stack() {
        Scroll(this.scroller) {
          Column({ space: 12 }) {
            if (this.loading) {
              Row() {
                LoadingProgress().width(28).height(28).color(this.appStyle.palette.brand)
              }
              .width('100%')
              .height(220)
              .justifyContent(FlexAlign.Center)
            } else if (this.loadError !== '' || this.detail === undefined) {
              Text(this.loadError || $r('app.string.mitm_err_generic'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(14)
                .fontColor($r('app.color.status_error'))
                .padding(24)
            } else {
              CapsuleSeg({
                options: this.tabOptions(),
                selectedIndex: this.activeTab,
                reduceMotion: this.reduceMotion,
                onSelect: (idx: number): void => this.selectTab(idx)
              })

              if (this.activeTab === 0) {
                this.OverviewPane(this.detail)
              } else if (this.activeTab === 1) {
                this.HeadersCard(this.detail.request_headers, true)
                this.BodyCard('request')
              } else if (this.activeTab === 2) {
                this.HeadersCard(this.detail.response_headers, false)
                this.BodyCard('response')
              } else if (this.activeTab === 3) {
                this.TimingsPane(this.detail)
              } else {
                this.WsPane(this.detail)
              }
            }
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

        Column().bindSheet($$this.viewerShown, this.FullViewerSheet, adaptiveSheet({
          scrollSizeMode: ScrollSizeMode.CONTINUOUS,
          height: SheetSize.LARGE,
          dragBar: false,
          showClose: false,
          systemMaterial: this.appStyle.sheetMaterial()
        }, true))
      }
      .width('100%')
      .height('100%')
    }
  }
}
