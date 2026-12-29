import { MITM_DOMAIN_LIMIT, mitmDomainHost, parseMitmDomains } from '../../client/MitmDomains';
import { cloneMitmSettings, MitmSettings } from '../../client/MitmSettings';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ScrollSheet } from '../../components/ScrollSheet';
import {
  ChoiceChip, ENTER_OFFSET, enterMotion, NoteCard, PrimaryButton, SecondaryButton, sectionTransition, SHEET_CARD_RADIUS
} from '../../components/SheetParts';
import { PAGE_GUTTER } from '../../components/Theme';

@ObservedV2
export class MitmDomainDraft {
  readonly initial: MitmSettings;
  readonly revision: string;
  private readonly initialText: string;
  @Trace text: string;
  @Trace input: string = '';
  @Trace includeSubdomains: boolean = false;
  @Trace confirmDiscard: boolean = false;

  constructor(initial: MitmSettings) {
    this.initial = cloneMitmSettings(initial);
    this.revision = initial.revision;
    this.initialText = this.initial.hostname.join('\n');
    this.text = this.initialText;
  }

  isDirty(): boolean {
    return this.input.trim() !== '' || this.text !== this.initialText;
  }
}

@ComponentV2
export struct MitmDomainsSheet {
  @Param @Require draft: MitmDomainDraft;
  @Param saving: boolean = false;
  @Param issue: ResourceStr = '';
  @Param reduceMotion: boolean = true;
  @Event onSave: (next: MitmSettings) => void = (_next: MitmSettings): void => {};
  @Event onClose: () => void = (): void => {};
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private entered: boolean = false;
  @Local private formIssue: ResourceStr = '';
  private readonly scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.entered = this.reduceMotion;
  }

  @Computed
  get preview(): ResourceStr {
    const host = mitmDomainHost(this.draft.input);
    if (host === '') { return $r('app.string.mitm_domains_hint'); }
    return this.draft.includeSubdomains ? `${host}\n*.${host}` : host;
  }

  private requestClose(): void {
    if (this.saving || this.draft.confirmDiscard) { return; }
    if (this.draft.isDirty()) {
      this.draft.confirmDiscard = true;
    } else {
      this.onClose();
    }
  }

  private applyInput(save: boolean): void {
    const draft = this.draft;
    if (this.saving || draft.confirmDiscard || (!save && draft.input.trim() === '')) { return; }
    const result = parseMitmDomains(draft.text, draft.input, draft.includeSubdomains);
    if (result.issue === 'domain') {
      this.formIssue = $r('app.string.mitm_domains_invalid');
    } else if (result.issue === 'line') {
      this.formIssue = $r('app.string.mitm_domains_invalid_line', result.invalidLine);
    } else if (result.issue === 'duplicate') {
      this.formIssue = $r('app.string.mitm_domains_duplicate');
    } else if (result.issue === 'limit') {
      this.formIssue = $r('app.string.mitm_domains_limit', MITM_DOMAIN_LIMIT);
    } else {
      this.formIssue = '';
      draft.text = result.hostname.join('\n');
      draft.input = '';
      draft.includeSubdomains = false;
      if (save) {
        const next = cloneMitmSettings(draft.initial);
        next.hostname = result.hostname;
        this.onSave(next);
      }
    }
  }

  @Builder
  private DomainEntry() {
    Column({ space: 10 }) {
      Text($r('app.string.mitm_domains_input'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(14)
        .fontWeight(600)
        .fontColor($r('sys.color.font_primary'))
      Row({ space: 8 }) {
        TextArea({ text: this.draft.input, placeholder: 'api.example.com' })
          .layoutWeight(1)
          .constraintSize({ minHeight: 44, maxHeight: 84 })
          .fontFamily('monospace')
          .fontSize(14)
          .fontColor($r('sys.color.font_primary'))
          .placeholderColor($r('sys.color.font_tertiary'))
          .caretColor(this.appStyle.palette.brand)
          .backgroundColor(this.appStyle.palette.surfaceBlock)
          .borderRadius(12)
          .padding(12)
          .enableAutoFill(false)
          .enterKeyType(EnterKeyType.Done)
          .onChange((text: string): void => {
            this.formIssue = '';
            this.draft.input = text;
          })
        Button($r('app.string.action_add'), { buttonStyle: ButtonStyleMode.TEXTUAL })
          .height(44)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(15)
          .fontColor(this.appStyle.palette.brand)
          .enabled(this.draft.input.trim() !== '')
          .onClick((): void => this.applyInput(false))
      }
      .width('100%')
      List({ space: 8 }) {
        ListItem() {
          ChoiceChip({
            label: $r('app.string.mitm_domains_exact'), mono: false, tone: 'brand',
            selected: !this.draft.includeSubdomains, motion: !this.reduceMotion,
            onTap: (): void => {
              this.formIssue = '';
              this.draft.includeSubdomains = false;
            }
          })
        }
        ListItem() {
          ChoiceChip({
            label: $r('app.string.mitm_domains_subdomains'), mono: false, tone: 'brand',
            selected: this.draft.includeSubdomains, motion: !this.reduceMotion,
            onTap: (): void => {
              this.formIssue = '';
              this.draft.includeSubdomains = true;
            }
          })
        }
      }
      .width('100%')
      .height(36)
      .listDirection(Axis.Horizontal)
      .scrollBar(BarState.Off)
      Text(this.preview)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .lineHeight(18)
        .fontColor($r('sys.color.font_secondary'))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .opacity(this.entered ? 1 : 0)
    .translate({ y: this.entered ? 0 : ENTER_OFFSET })
    .animation(enterMotion(!this.reduceMotion, 0))
  }

  @Builder
  private Rules() {
    Column({ space: 10 }) {
      Text($r('app.string.mitm_domains_rules'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(14)
        .fontWeight(600)
        .fontColor($r('sys.color.font_primary'))
      TextArea({ text: this.draft.text, placeholder: 'example.com\n*.example.com\n-api.example.com' })
        .width('100%')
        .constraintSize({ minHeight: 116, maxHeight: 240 })
        .fontFamily('monospace')
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .caretColor(this.appStyle.palette.brand)
        .backgroundColor(this.appStyle.palette.surfaceBlock)
        .borderRadius(12)
        .padding(12)
        .enableAutoFill(false)
        .onChange((text: string): void => {
          this.formIssue = '';
          this.draft.text = text;
        })
      Text($r('app.string.mitm_domains_rules_hint'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .lineHeight(18)
        .fontColor($r('sys.color.font_secondary'))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(16)
    .borderRadius(SHEET_CARD_RADIUS)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .opacity(this.entered ? 1 : 0)
    .translate({ y: this.entered ? 0 : ENTER_OFFSET })
    .animation(enterMotion(!this.reduceMotion, 1))
  }

  @Builder
  private Actions() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.draft.confirmDiscard) {
        Column({ space: 10 }) {
          NoteCard({ icon: $r('sys.symbol.exclamationmark_triangle'), text: $r('app.string.mitm_discard_hint') })
          Row({ space: 10 }) {
            SecondaryButton({
              label: $r('app.string.mitm_keep_editing'),
              onPress: (): void => { this.draft.confirmDiscard = false; }
            })
              .layoutWeight(1)
            SecondaryButton({
              label: $r('app.string.mitm_discard'), danger: true,
              onPress: (): void => { if (!this.saving && this.draft.confirmDiscard) { this.onClose(); } }
            })
              .layoutWeight(1)
          }
          .width('100%')
        }
        .width('100%')
        .transition(sectionTransition(!this.reduceMotion))
      } else {
        Column({ space: 10 }) {
          if (this.formIssue !== '' || this.issue !== '') {
            NoteCard({
              icon: $r('sys.symbol.exclamationmark_circle'), error: true,
              text: this.formIssue !== '' ? this.formIssue : this.issue
            })
          }
          PrimaryButton({
            label: $r('app.string.action_save'), busy: this.saving, available: this.draft.isDirty(),
            onPress: (): void => this.applyInput(true)
          })
        }
        .width('100%')
        .transition(sectionTransition(!this.reduceMotion))
      }
    }
    .width('100%')
    .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 12, bottom: 24 })
  }

  build() {
    ScrollSheet({
      heading: $r('app.string.mitm_domains_title'), scroller: this.scroller,
      showClose: true, dragBar: false, closable: !this.saving && !this.draft.confirmDiscard,
      onClose: (): void => this.requestClose()
    }) {
      Column() {
        Scroll(this.scroller) {
          Column({ space: 12 }) {
            if (!this.draft.initial.enabled || !this.draft.initial.tlsEnabled) {
              NoteCard({
                icon: $r('sys.symbol.exclamationmark_circle'),
                text: !this.draft.initial.enabled ? $r('app.string.mitm_domains_master_off') :
                  $r('app.string.mitm_domains_tls_off')
              })
            }
            this.DomainEntry()
            this.Rules()
            NoteCard({ icon: $r('sys.symbol.info_circle'), text: $r('app.string.mitm_domains_scope') })
          }
          .width('100%')
          .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER })
          .enabled(!this.saving && !this.draft.confirmDiscard)
        }
        .width('100%')
        .layoutWeight(1)
        .align(Alignment.Top)
        .clipContent(ContentClipMode.SAFE_AREA)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onAppear((): void => { this.entered = true; })
        this.Actions()
      }
      .width('100%')
      .height('100%')
    }
  }
}
