import { common } from '@kit.AbilityKit';
import { executeMitmReplay, MitmReplayRequestPayload, MitmReplayResponse } from '../../client/Mitm';
import { MitmCaptureDetail } from '../../client/MitmCaptures';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { formatBytes } from '../../components/Format';
import { ExpandChevron, InlineExpand } from '../../components/InlineExpand';
import { ScrollSheet } from '../../components/ScrollSheet';
import {
  ChoiceChip, ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, sectionTransition, SHEET_CARD_RADIUS
} from '../../components/SheetParts';
import { SymbolIcon } from '../../components/SymbolIcon';
import { PAGE_GUTTER } from '../../components/Theme';
import { formatMillis, mitmErrorText, mitmStatusBadge, tryPrettyJson } from './MitmLabels';

const REPLAY_METHODS: string[] = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'];

/** 请求重放与自定义 HTTP 请求构建抽屉：支持基于抓包记录预填或新建独立请求，实时回显响应。 */
@ComponentV2
export struct MitmReplaySheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param sourceDetail: MitmCaptureDetail | undefined = undefined;
  @Param sourceBody: string = '';
  @Param reduceMotion: boolean = true;
  @Event onOpenCaptureId: (id: number) => void = (_id: number): void => {};
  @Event onClose: () => void = (): void => {};

  @Local private entered: boolean = false;
  @Local private method: string = 'GET';
  @Local private targetUrl: string = 'https://';
  @Local private headersText: string = '';
  @Local private bodyText: string = '';
  @Local private bodyIsBase64: boolean = false;
  @Local private advancedOpen: boolean = false;
  @Local private followRedirects: boolean = false;
  @Local private skipRewrites: boolean = false;
  @Local private proxyName: string = '';
  @Local private timeoutMsText: string = '15000';
  @Local private sending: boolean = false;
  @Local private errorText: ResourceStr = '';
  @Local private response: MitmReplayResponse | undefined = undefined;
  private readonly scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.entered = this.reduceMotion;
    const src = this.sourceDetail;
    if (src !== undefined) {
      this.method = (src.method || 'GET').toUpperCase();
      this.targetUrl = src.effective_url || src.original_url;
      const lines: string[] = [];
      for (const pair of src.request_headers) {
        const lower = pair[0].toLowerCase();
        if (lower === 'host' || lower === 'content-length') {
          continue;
        }
        lines.push(`${pair[0]}: ${pair[1]}`);
      }
      this.headersText = lines.join('\n');
      this.bodyText = this.sourceBody;
    }
  }

  private parseHeaders(): Array<[string, string]> {
    const out: Array<[string, string]> = [];
    for (const raw of this.headersText.split(/\r?\n/)) {
      const line = raw.trim();
      if (line === '') {
        continue;
      }
      const sep = line.indexOf(':');
      if (sep <= 0) {
        continue;
      }
      const name = line.slice(0, sep).trim();
      const val = line.slice(sep + 1).trim();
      if (name !== '') {
        out.push([name, val]);
      }
    }
    return out;
  }

  private async send(): Promise<void> {
    if (this.sending) {
      return;
    }
    const cleanUrl = this.targetUrl.trim();
    if (cleanUrl === '' || (!cleanUrl.startsWith('http://') && !cleanUrl.startsWith('https://'))) {
      this.errorText = $r('app.string.mitm_replay_invalid_url');
      return;
    }
    this.sending = true;
    this.errorText = '';
    try {
      const payload: MitmReplayRequestPayload = {
        method: this.method,
        url: cleanUrl,
        headers: this.parseHeaders(),
        follow_redirects: this.followRedirects,
        skip_rewrites: this.skipRewrites
      };
      if (this.bodyText !== '') {
        if (this.bodyIsBase64) {
          payload.body_base64 = this.bodyText.trim();
        } else {
          payload.body = this.bodyText;
        }
      }
      const parsedTimeout = Number(this.timeoutMsText.trim());
      if (Number.isInteger(parsedTimeout) && parsedTimeout > 0) {
        payload.timeout_ms = parsedTimeout;
      }
      if (this.proxyName.trim() !== '') {
        payload.proxy = this.proxyName.trim();
      }
      const filesDir = (this.getUIContext().getHostContext() as common.UIAbilityContext).filesDir;
      this.response = await executeMitmReplay(filesDir, payload, this.sourceDetail?.id);
    } catch (error) {
      this.errorText = mitmErrorText((error as Error).message);
    } finally {
      this.sending = false;
    }
  }

  private responseBodyPreview(): string {
    const resp = this.response;
    if (resp === undefined) {
      return '';
    }
    const text = resp.body_encoding === 'utf-8' ? tryPrettyJson(resp.body) : resp.body;
    return text.length > 3000 ? `${text.slice(0, 3000)}\n…` : text;
  }

  build() {
    ScrollSheet({
      heading: $r('app.string.mitm_replay_title'),
      subheading: this.sourceDetail !== undefined ? `#${this.sourceDetail.id} · ${this.sourceDetail.host}` : '',
      dragBar: false,
      showClose: true,
      closable: !this.sending,
      scroller: this.scroller,
      onClose: (): void => this.onClose()
    }) {
      Scroll(this.scroller) {
        Column({ space: 14 }) {
          // 请求方法与目标 URL 卡
          Column({ space: 12 }) {
            List({ space: 8 }) {
              ForEach(REPLAY_METHODS, (m: string): void => {
                ListItem() {
                  ChoiceChip({
                    label: m,
                    selected: this.method === m,
                    tone: 'brand',
                    motion: !this.reduceMotion,
                    onTap: (): void => { this.method = m; }
                  })
                }
              }, (m: string): string => m)
            }
            .listDirection(Axis.Horizontal)
            .height(36)
            .scrollBar(BarState.Off)
            .width('100%')

            TextInput({ text: this.targetUrl, placeholder: 'https://httpbin.org/get' })
              .fontFamily('monospace')
              .fontSize(13.5)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .caretColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .height(44)
              .padding({ left: 12, right: 12 })
              .onChange((val: string): void => { this.targetUrl = val; })
          }
          .width('100%')
          .padding(16)
          .borderRadius(SHEET_CARD_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .enabled(!this.sending)
          .opacity(this.entered ? 1 : 0)
          .translate({ y: this.entered ? 0 : ENTER_OFFSET })
          .animation(enterMotion(!this.reduceMotion, 0))

          // Headers 与 Body 卡
          Column({ space: 10 }) {
            Text($r('app.string.mitm_replay_headers'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor($r('sys.color.font_secondary'))
            TextArea({ text: this.headersText, placeholder: 'User-Agent: ArkClash\nAccept: application/json' })
              .fontFamily('monospace')
              .fontSize(13)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .caretColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .padding(12)
              .constraintSize({ minHeight: 84 })
              .onChange((val: string): void => { this.headersText = val; })

            Row({ space: 8 }) {
              Text($r('app.string.mitm_body_title'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(13)
                .fontWeight(600)
                .fontColor($r('sys.color.font_secondary'))
                .layoutWeight(1)
              ChoiceChip({
                label: 'UTF-8',
                selected: !this.bodyIsBase64,
                tone: 'brand',
                motion: !this.reduceMotion,
                onTap: (): void => { this.bodyIsBase64 = false; }
              })
              ChoiceChip({
                label: 'Base64',
                selected: this.bodyIsBase64,
                tone: 'brand',
                motion: !this.reduceMotion,
                onTap: (): void => { this.bodyIsBase64 = true; }
              })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            TextArea({ text: this.bodyText, placeholder: '{"hello":"world"}' })
              .fontFamily('monospace')
              .fontSize(13)
              .fontColor($r('sys.color.font_primary'))
              .placeholderColor($r('sys.color.font_tertiary'))
              .caretColor(this.appStyle.palette.brand)
              .backgroundColor(this.appStyle.palette.surfaceBlock)
              .borderRadius(12)
              .padding(12)
              .constraintSize({ minHeight: 88 })
              .onChange((val: string): void => { this.bodyText = val; })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .borderRadius(SHEET_CARD_RADIUS)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .enabled(!this.sending)
          .opacity(this.entered ? 1 : 0)
          .translate({ y: this.entered ? 0 : ENTER_OFFSET })
          .animation(enterMotion(!this.reduceMotion, 1))

          // 高级选项折叠卡
          Column() {
            Row({ space: 8 }) {
              Text($r('app.string.mitm_replay_advanced'))
                .fontFamily(this.appStyle.fontFamily)
                .fontSize(14.5)
                .fontWeight(600)
                .fontColor($r('sys.color.font_primary'))
                .layoutWeight(1)
              ExpandChevron({ expanded: this.advancedOpen, reduceMotion: this.reduceMotion })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 13, bottom: 13 })
            .onClick((): void => { this.advancedOpen = !this.advancedOpen; })

            InlineExpand({ expanded: this.advancedOpen, reduceMotion: this.reduceMotion }) {
              Column({ space: 10 }) {
                Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
                Row() {
                  Text($r('app.string.mitm_replay_follow_redirects'))
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(14.5)
                    .fontColor($r('sys.color.font_primary'))
                    .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.followRedirects })
                    .selectedColor(this.appStyle.palette.brand)
                    .onChange((v: boolean): void => { this.followRedirects = v; })
                }
                .width('100%')
                .padding({ left: 16, right: 16 })

                Row() {
                  Text($r('app.string.mitm_replay_skip_rewrites'))
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(14.5)
                    .fontColor($r('sys.color.font_primary'))
                    .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.skipRewrites })
                    .selectedColor(this.appStyle.palette.brand)
                    .onChange((v: boolean): void => { this.skipRewrites = v; })
                }
                .width('100%')
                .padding({ left: 16, right: 16 })

                Row({ space: 10 }) {
                  TextInput({ text: this.proxyName, placeholder: $r('app.string.mitm_replay_proxy_hint') })
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(13.5)
                    .fontColor($r('sys.color.font_primary'))
                    .placeholderColor($r('sys.color.font_tertiary'))
                    .backgroundColor(this.appStyle.palette.surfaceBlock)
                    .borderRadius(10)
                    .height(40)
                    .padding({ left: 10, right: 10 })
                    .layoutWeight(1)
                    .onChange((v: string): void => { this.proxyName = v; })

                  TextInput({ text: this.timeoutMsText, placeholder: '15000' })
                    .fontFamily('monospace')
                    .fontSize(13.5)
                    .fontColor($r('sys.color.font_primary'))
                    .backgroundColor(this.appStyle.palette.surfaceBlock)
                    .borderRadius(10)
                    .height(40)
                    .width(96)
                    .padding({ left: 10, right: 10 })
                    .type(InputType.Number)
                    .onChange((v: string): void => { this.timeoutMsText = v; })
                }
                .width('100%')
                .padding({ left: 16, right: 16, bottom: 14 })
              }
              .width('100%')
            }
          }
          .width('100%')
          .borderRadius(SHEET_CARD_RADIUS)
          .clip(true)
          .backgroundColor(this.appStyle.palette.cardBackground)
          .enabled(!this.sending)
          .opacity(this.entered ? 1 : 0)
          .translate({ y: this.entered ? 0 : ENTER_OFFSET })
          .animation(enterMotion(!this.reduceMotion, 2))

          if (this.errorText !== '') {
            NoteCard({
              icon: $r('sys.symbol.exclamationmark_circle'),
              text: this.errorText,
              error: true
            })
              .transition(sectionTransition(!this.reduceMotion))
          }

          PrimaryButton({
            label: $r('app.string.mitm_replay_send'),
            busyLabel: $r('app.string.mitm_replay_sending'),
            busy: this.sending,
            onPress: (): void => { this.send(); }
          })

          // 响应回显卡
          if (this.response !== undefined) {
            Column({ space: 10 }) {
              Row({ space: 8 }) {
                Text(`${this.response.status} ${this.response.reason}`)
                  .fontFamily('monospace')
                  .fontSize(13)
                  .fontWeight(700)
                  .fontColor(mitmStatusBadge(this.response.status, 'completed', this.appStyle.palette).ink)
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .borderRadius(8)
                  .backgroundColor(mitmStatusBadge(this.response.status, 'completed', this.appStyle.palette).tint)
                Text(`${formatMillis(this.response.timings.total_ms)} · ${formatBytes(this.response.body_size)}`)
                  .fontFamily(this.appStyle.fontFamily)
                  .fontSize(12.5)
                  .fontFeature('"tnum" on')
                  .fontColor($r('sys.color.font_secondary'))
                  .layoutWeight(1)
                if (this.response.capture_id !== null) {
                  Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
                    Row({ space: 4 }) {
                      Text(`#${this.response.capture_id}`)
                        .fontFamily('monospace')
                        .fontSize(12)
                        .fontWeight(600)
                        .fontColor(this.appStyle.palette.brand)
                      SymbolIcon({ symbol: $r('sys.symbol.chevron_right'), iconSize: 12,
                        iconColor: this.appStyle.palette.brand })
                    }
                    .padding({ left: 8, right: 8 })
                  }
                  .height(28)
                  .backgroundColor(this.appStyle.palette.brandSoft)
                  .onClick((): void => {
                    if (this.response?.capture_id !== null && this.response?.capture_id !== undefined) {
                      this.onOpenCaptureId(this.response.capture_id);
                    }
                  })
                }
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              if (this.response.body !== '') {
                Text(this.responseBodyPreview())
                  .fontFamily('monospace')
                  .fontSize(12)
                  .lineHeight(18)
                  .fontColor($r('sys.color.font_primary'))
                  .wordBreak(WordBreak.BREAK_ALL)
                  .width('100%')
                  .padding(12)
                  .borderRadius(12)
                  .backgroundColor(this.appStyle.palette.surfaceBlock)
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding(16)
            .borderRadius(SHEET_CARD_RADIUS)
            .backgroundColor(this.appStyle.palette.cardBackground)
            .transition(sectionTransition(!this.reduceMotion))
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
      .onAppear((): void => {
        this.entered = true;
      })
    }
  }
}
