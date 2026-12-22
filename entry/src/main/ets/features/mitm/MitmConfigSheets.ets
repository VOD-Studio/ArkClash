import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ScrollSheet } from '../../components/ScrollSheet';
import {
  ChoiceChip, ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, SecondaryButton, sectionTransition,
  SHEET_CARD_RADIUS
} from '../../components/SheetParts';
import { PAGE_GUTTER } from '../../components/Theme';
import { cloneMitmSettings, MitmSettings } from '../../client/MitmSettings';
import { parseMultilineTokens } from './MitmLabels';

export type MitmConfigSectionKind = 'tls' | 'httpEngine' | 'capture';

const CAPTURE_ENTRY_PRESETS: number[] = [200, 500, 1000, 2000];
const CAPTURE_MEM_MB_PRESETS: number[] = [16, 32, 64, 128];
const CAPTURE_BODY_KB_PRESETS: number[] = [128, 256, 1024, 4096];
const HTTP_BODY_MB_PRESETS: number[] = [4, 8, 16, 32];

/** 托管 MITM 参数编辑抽屉：按分组编辑 TLS 解密主机名/选项、明文 HTTP Engine 或抓包缓冲与脱敏。 */
@ComponentV2
export struct MitmConfigSheet {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param @Require kind: MitmConfigSectionKind;
  @Param @Require initial: MitmSettings;
  @Param saving: boolean = false;
  @Param issue: ResourceStr = '';
  @Param reduceMotion: boolean = true;
  @Event onSave: (next: MitmSettings) => void = (_next: MitmSettings): void => {};
  @Event onClose: () => void = (): void => {};

  @Local private entered: boolean = false;
  @Local private confirmDiscard: boolean = false;
  @Local private tlsEnabled: boolean = true;
  @Local private hostnamesText: string = '';
  @Local private portsText: string = '';
  @Local private h2On: boolean = true;
  @Local private quicDowngrade: boolean = true;
  @Local private skipCertVerify: boolean = false;
  @Local private autoBypassPinning: boolean = true;

  @Local private httpEngineOn: boolean = false;
  @Local private httpHostnamesText: string = '';
  @Local private httpPortsText: string = '';
  @Local private httpMaxBodyMb: number = 16;

  @Local private captureOn: boolean = true;
  @Local private captureRecording: boolean = true;
  @Local private capturePlaintext: boolean = true;
  @Local private captureMaxEntries: number = 500;
  @Local private captureMaxMemMb: number = 32;
  @Local private captureMaxBodyKb: number = 256;
  @Local private captureHostnamesText: string = '';
  @Local private captureRedactText: string = '';

  private snapshotJson: string = '';
  private readonly scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.entered = this.reduceMotion;
    const s = this.initial;
    this.tlsEnabled = s.tlsEnabled;
    this.hostnamesText = s.hostname.join('\n');
    this.portsText = s.ports.join(', ');
    this.h2On = s.h2;
    this.quicDowngrade = s.quicDowngrade;
    this.skipCertVerify = s.skipCertVerify;
    this.autoBypassPinning = s.autoBypassOnPinning;

    this.httpEngineOn = s.httpEngine.enabled;
    this.httpHostnamesText = s.httpEngine.hostname.join('\n');
    this.httpPortsText = s.httpEngine.ports.join(', ');
    this.httpMaxBodyMb = Math.max(1, Math.round(s.httpEngine.maxBodySize / (1024 * 1024)));

    this.captureOn = s.capture.enabled;
    this.captureRecording = s.capture.recording;
    this.capturePlaintext = s.capture.includePlaintext;
    this.captureMaxEntries = s.capture.maxEntries;
    this.captureMaxMemMb = Math.max(1, Math.round(s.capture.maxMemory / (1024 * 1024)));
    this.captureMaxBodyKb = Math.max(1, Math.round(s.capture.maxBodySize / 1024));
    this.captureHostnamesText = s.capture.hostname.join('\n');
    this.captureRedactText = s.capture.redactHeaders.join('\n');
    this.snapshotJson = JSON.stringify(this.buildNext());
  }

  private buildNext(): MitmSettings {
    const next = cloneMitmSettings(this.initial);
    if (this.kind === 'tls') {
      next.tlsEnabled = this.tlsEnabled;
      next.hostname = parseMultilineTokens(this.hostnamesText);
      next.ports = parseMultilineTokens(this.portsText);
      next.h2 = this.h2On;
      next.quicDowngrade = this.quicDowngrade;
      next.skipCertVerify = this.skipCertVerify;
      next.autoBypassOnPinning = this.autoBypassPinning;
    } else if (this.kind === 'httpEngine') {
      next.httpEngine.enabled = this.httpEngineOn;
      next.httpEngine.hostname = parseMultilineTokens(this.httpHostnamesText);
      next.httpEngine.ports = parseMultilineTokens(this.httpPortsText);
      next.httpEngine.maxBodySize = this.httpMaxBodyMb * 1024 * 1024;
    } else {
      next.capture.enabled = this.captureOn;
      next.capture.recording = this.captureRecording;
      next.capture.includePlaintext = this.capturePlaintext;
      next.capture.maxEntries = this.captureMaxEntries;
      next.capture.maxMemory = this.captureMaxMemMb * 1024 * 1024;
      next.capture.maxBodySize = this.captureMaxBodyKb * 1024;
      next.capture.hostname = parseMultilineTokens(this.captureHostnamesText);
      next.capture.redactHeaders = parseMultilineTokens(this.captureRedactText);
    }
    return next;
  }

  private isDirty(): boolean {
    return JSON.stringify(this.buildNext()) !== this.snapshotJson;
  }

  private requestClose(): void {
    if (this.saving) {
      return;
    }
    if (this.isDirty() && !this.confirmDiscard) {
      this.confirmDiscard = true;
      return;
    }
    this.onClose();
  }

  private headingText(): ResourceStr {
    if (this.kind === 'tls') { return $r('app.string.mitm_cfg_tls_title'); }
    if (this.kind === 'httpEngine') { return $r('app.string.mitm_cfg_http_title'); }
    return $r('app.string.mitm_cfg_capture_title');
  }

  @Builder
  private ToggleRow(title: ResourceStr, subtitle: ResourceStr, checked: boolean, onChanged: (val: boolean) => void) {
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text(title)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15.5)
          .lineHeight(21)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        if (subtitle !== '') {
          Text(subtitle)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(12.5)
            .lineHeight(17)
            .fontColor($r('sys.color.font_secondary'))
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Toggle({ type: ToggleType.Switch, isOn: checked })
        .selectedColor(this.appStyle.palette.brand)
        .onChange((val: boolean): void => onChanged(val))
    }
    .width('100%')
    .constraintSize({ minHeight: 58 })
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private TlsForm() {
    Column() {
      this.ToggleRow($r('app.string.mitm_cfg_tls_enable'), $r('app.string.mitm_cfg_tls_enable_hint'),
        this.tlsEnabled, (val: boolean): void => { this.tlsEnabled = val; })
      Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
      this.ToggleRow($r('app.string.mitm_cfg_h2'), $r('app.string.mitm_cfg_h2_hint'),
        this.h2On, (val: boolean): void => { this.h2On = val; })
      Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
      this.ToggleRow($r('app.string.mitm_cfg_quic'), $r('app.string.mitm_cfg_quic_hint'),
        this.quicDowngrade, (val: boolean): void => { this.quicDowngrade = val; })
      Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
      this.ToggleRow($r('app.string.mitm_cfg_pinning_bypass'), $r('app.string.mitm_cfg_pinning_bypass_hint'),
        this.autoBypassPinning, (val: boolean): void => { this.autoBypassPinning = val; })
      Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
      this.ToggleRow($r('app.string.mitm_cfg_skip_verify'), $r('app.string.mitm_cfg_skip_verify_hint'),
        this.skipCertVerify, (val: boolean): void => { this.skipCertVerify = val; })
    }
    .width('100%')
    .borderRadius(SHEET_CARD_RADIUS)
    .clip(true)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .enabled(!this.saving)
    .opacity(this.entered ? 1 : 0)
    .translate({ y: this.entered ? 0 : ENTER_OFFSET })
    .animation(enterMotion(!this.reduceMotion, 0))

    Column({ space: 10 }) {
      Text($r('app.string.mitm_cfg_hostnames'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      TextArea({ text: this.hostnamesText, placeholder: '*.example.com\napi.service.test\n-bypass.example.com' })
        .fontFamily('monospace')
        .fontSize(13.5)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .caretColor(this.appStyle.palette.brand)
        .backgroundColor(this.appStyle.palette.surfaceBlock)
        .borderRadius(12)
        .padding(12)
        .constraintSize({ minHeight: 108 })
        .onChange((val: string): void => { this.hostnamesText = val; })
      Text($r('app.string.mitm_cfg_hostnames_hint'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))

      Divider().color(this.appStyle.palette.divider)

      Text($r('app.string.mitm_cfg_ports'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      TextInput({ text: this.portsText, placeholder: '443, 8443' })
        .fontFamily('monospace')
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .caretColor(this.appStyle.palette.brand)
        .backgroundColor(this.appStyle.palette.surfaceBlock)
        .borderRadius(12)
        .height(42)
        .padding({ left: 12, right: 12 })
        .onChange((val: string): void => { this.portsText = val; })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .enabled(!this.saving)
    .opacity(this.entered ? 1 : 0)
    .translate({ y: this.entered ? 0 : ENTER_OFFSET })
    .animation(enterMotion(!this.reduceMotion, 1))
  }

  @Builder
  private HttpEngineForm() {
    Column() {
      this.ToggleRow($r('app.string.mitm_cfg_http_enable'), $r('app.string.mitm_cfg_http_enable_hint'),
        this.httpEngineOn, (val: boolean): void => { this.httpEngineOn = val; })
    }
    .width('100%')
    .borderRadius(SHEET_CARD_RADIUS)
    .clip(true)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .enabled(!this.saving)
    .opacity(this.entered ? 1 : 0)
    .translate({ y: this.entered ? 0 : ENTER_OFFSET })
    .animation(enterMotion(!this.reduceMotion, 0))

    Column({ space: 10 }) {
      Text($r('app.string.mitm_cfg_http_max_body'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      Row({ space: 8 }) {
        ForEach(HTTP_BODY_MB_PRESETS, (mb: number): void => {
          ChoiceChip({
            label: `${mb} MB`,
            selected: this.httpMaxBodyMb === mb,
            tone: 'brand',
            motion: !this.reduceMotion,
            onTap: (): void => { this.httpMaxBodyMb = mb; }
          })
        }, (mb: number): string => `http-mb-${mb}`)
      }
      .width('100%')

      Divider().color(this.appStyle.palette.divider)

      Text($r('app.string.mitm_cfg_hostnames'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      TextArea({ text: this.httpHostnamesText, placeholder: '* 或按行填写域名' })
        .fontFamily('monospace')
        .fontSize(13.5)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .caretColor(this.appStyle.palette.brand)
        .backgroundColor(this.appStyle.palette.surfaceBlock)
        .borderRadius(12)
        .padding(12)
        .constraintSize({ minHeight: 88 })
        .onChange((val: string): void => { this.httpHostnamesText = val; })

      Text($r('app.string.mitm_cfg_ports'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      TextInput({ text: this.httpPortsText, placeholder: '80, 8080' })
        .fontFamily('monospace')
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .caretColor(this.appStyle.palette.brand)
        .backgroundColor(this.appStyle.palette.surfaceBlock)
        .borderRadius(12)
        .height(42)
        .padding({ left: 12, right: 12 })
        .onChange((val: string): void => { this.httpPortsText = val; })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .enabled(!this.saving)
    .opacity(this.entered ? 1 : 0)
    .translate({ y: this.entered ? 0 : ENTER_OFFSET })
    .animation(enterMotion(!this.reduceMotion, 1))
  }

  @Builder
  private CaptureForm() {
    Column() {
      this.ToggleRow($r('app.string.mitm_cfg_capture_enable'), $r('app.string.mitm_cfg_capture_enable_hint'),
        this.captureOn, (val: boolean): void => { this.captureOn = val; })
      Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
      this.ToggleRow($r('app.string.mitm_cfg_capture_autorecord'), '',
        this.captureRecording, (val: boolean): void => { this.captureRecording = val; })
      Divider().color(this.appStyle.palette.divider).margin({ left: 16, right: 16 })
      this.ToggleRow($r('app.string.mitm_cfg_capture_plaintext'), '',
        this.capturePlaintext, (val: boolean): void => { this.capturePlaintext = val; })
    }
    .width('100%')
    .borderRadius(SHEET_CARD_RADIUS)
    .clip(true)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .enabled(!this.saving)
    .opacity(this.entered ? 1 : 0)
    .translate({ y: this.entered ? 0 : ENTER_OFFSET })
    .animation(enterMotion(!this.reduceMotion, 0))

    Column({ space: 12 }) {
      Text($r('app.string.mitm_cfg_max_entries'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      List({ space: 8 }) {
        ForEach(CAPTURE_ENTRY_PRESETS, (count: number): void => {
          ListItem() {
            ChoiceChip({
              label: `${count}`,
              selected: this.captureMaxEntries === count,
              tone: 'brand',
              motion: !this.reduceMotion,
              onTap: (): void => { this.captureMaxEntries = count; }
            })
          }
        }, (count: number): string => `ent-${count}`)
      }
      .listDirection(Axis.Horizontal)
      .height(36)
      .scrollBar(BarState.Off)
      .width('100%')

      Text($r('app.string.mitm_cfg_max_memory'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      List({ space: 8 }) {
        ForEach(CAPTURE_MEM_MB_PRESETS, (mb: number): void => {
          ListItem() {
            ChoiceChip({
              label: `${mb} MB`,
              selected: this.captureMaxMemMb === mb,
              tone: 'brand',
              motion: !this.reduceMotion,
              onTap: (): void => { this.captureMaxMemMb = mb; }
            })
          }
        }, (mb: number): string => `mem-${mb}`)
      }
      .listDirection(Axis.Horizontal)
      .height(36)
      .scrollBar(BarState.Off)
      .width('100%')

      Text($r('app.string.mitm_cfg_max_body'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      List({ space: 8 }) {
        ForEach(CAPTURE_BODY_KB_PRESETS, (kb: number): void => {
          ListItem() {
            ChoiceChip({
              label: kb >= 1024 ? `${kb / 1024} MB` : `${kb} KB`,
              selected: this.captureMaxBodyKb === kb,
              tone: 'brand',
              motion: !this.reduceMotion,
              onTap: (): void => { this.captureMaxBodyKb = kb; }
            })
          }
        }, (kb: number): string => `body-${kb}`)
      }
      .listDirection(Axis.Horizontal)
      .height(36)
      .scrollBar(BarState.Off)
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .enabled(!this.saving)
    .opacity(this.entered ? 1 : 0)
    .translate({ y: this.entered ? 0 : ENTER_OFFSET })
    .animation(enterMotion(!this.reduceMotion, 1))

    Column({ space: 10 }) {
      Text($r('app.string.mitm_cfg_redact_headers'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      TextArea({ text: this.captureRedactText, placeholder: 'authorization\ncookie\nset-cookie' })
        .fontFamily('monospace')
        .fontSize(13.5)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .caretColor(this.appStyle.palette.brand)
        .backgroundColor(this.appStyle.palette.surfaceBlock)
        .borderRadius(12)
        .padding(12)
        .constraintSize({ minHeight: 84 })
        .onChange((val: string): void => { this.captureRedactText = val; })

      Text($r('app.string.mitm_cfg_capture_hosts'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontWeight(600)
        .fontColor($r('sys.color.font_secondary'))
      TextArea({ text: this.captureHostnamesText, placeholder: '留空记录全部已解密流量' })
        .fontFamily('monospace')
        .fontSize(13.5)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .caretColor(this.appStyle.palette.brand)
        .backgroundColor(this.appStyle.palette.surfaceBlock)
        .borderRadius(12)
        .padding(12)
        .constraintSize({ minHeight: 72 })
        .onChange((val: string): void => { this.captureHostnamesText = val; })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .enabled(!this.saving)
    .opacity(this.entered ? 1 : 0)
    .translate({ y: this.entered ? 0 : ENTER_OFFSET })
    .animation(enterMotion(!this.reduceMotion, 2))
  }

  build() {
    ScrollSheet({
      heading: this.headingText(),
      dragBar: false,
      showClose: true,
      closable: !this.saving,
      scroller: this.scroller,
      onClose: (): void => this.requestClose()
    }) {
      Scroll(this.scroller) {
        Column({ space: 14 }) {
          if (this.kind === 'tls') {
            this.TlsForm()
          } else if (this.kind === 'httpEngine') {
            this.HttpEngineForm()
          } else {
            this.CaptureForm()
          }

          if (this.issue !== '') {
            NoteCard({
              icon: $r('sys.symbol.exclamationmark_circle'),
              text: this.issue,
              error: true
            })
              .transition(sectionTransition(!this.reduceMotion))
          }

          Stack({ alignContent: Alignment.Bottom }) {
            if (this.confirmDiscard) {
              Column({ space: 10 }) {
                NoteCard({
                  icon: $r('sys.symbol.exclamationmark_triangle'),
                  text: $r('app.string.mitm_discard_hint')
                })
                Row({ space: 10 }) {
                  SecondaryButton({
                    label: $r('app.string.mitm_keep_editing'),
                    onPress: (): void => { this.confirmDiscard = false; }
                  })
                    .layoutWeight(1)
                  SecondaryButton({
                    label: $r('app.string.mitm_discard'),
                    danger: true,
                    onPress: (): void => this.onClose()
                  })
                    .layoutWeight(1)
                }
                .width('100%')
              }
              .width('100%')
              .transition(sectionTransition(!this.reduceMotion))
            } else {
              PrimaryButton({
                label: $r('app.string.action_save'),
                busyLabel: $r('app.string.access_control_saving'),
                busy: this.saving,
                onPress: (): void => this.onSave(this.buildNext())
              })
                .transition(sectionTransition(!this.reduceMotion))
            }
          }
          .width('100%')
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
