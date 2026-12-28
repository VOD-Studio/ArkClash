import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ScrollSheet } from '../../components/ScrollSheet';
import {
  ChoiceChip, NoteCard, PrimaryButton, SecondaryButton, SHEET_CARD_RADIUS, SheetIconButton
} from '../../components/SheetParts';
import { PAGE_GUTTER } from '../../components/Theme';
import { MitmPolicyDraft, MitmPolicyRow } from './MitmPolicyDraft';

@ComponentV2
export struct MitmPolicySheet {
  @Param @Require draft: MitmPolicyDraft;
  @Param saving: boolean = false;
  @Param issue: ResourceStr = '';
  @Param reduceMotion: boolean = true;
  @Event onSave: (draft: MitmPolicyDraft) => void = (_draft: MitmPolicyDraft): void => {};
  @Event onClose: () => void = (): void => {};
  @Event onDiscard: () => void = (): void => {};
  @Local private appStyle: AppearanceState = appAppearance;
  private readonly scroller: Scroller = new Scroller();

  @Computed
  get groupOptions(): SelectOption[] {
    return this.draft.groups.map<SelectOption>((name: string): SelectOption => ({ value: name }));
  }

  build() {
    ScrollSheet({
      heading: $r('app.string.mitm_policy_title'), subheading: this.draft.moduleName,
      scroller: this.scroller, dragBar: false, showClose: true, closable: !this.saving,
      onClose: (): void => this.onClose()
    }) {
      Scroll(this.scroller) {
        Column({ space: 12 }) {
          if (this.draft.confirmDiscard) {
            NoteCard({ icon: $r('sys.symbol.exclamationmark_circle'), text: $r('app.string.mitm_discard_hint') })
            PrimaryButton({
              label: $r('app.string.mitm_keep_editing'),
              onPress: (): void => { this.draft.confirmDiscard = false; }
            })
            SecondaryButton({
              label: $r('app.string.mitm_discard'), danger: true,
              onPress: (): void => this.onDiscard()
            })
          } else {
            Text($r('app.string.mitm_policy_scope', this.draft.profileName))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(14)
              .fontColor($r('sys.color.font_secondary'))
              .width('100%')
            if (!this.draft.managed) {
              NoteCard({ icon: $r('sys.symbol.exclamationmark_circle'), text: $r('app.string.mitm_policy_inactive') })
            }
            ForEach(this.draft.rows, (row: MitmPolicyRow): void => {
              Column({ space: 10 }) {
                Row({ space: 8 }) {
                  Text($r('app.string.mitm_policy_source'))
                    .fontFamily(this.appStyle.fontFamily)
                    .fontSize(14)
                    .fontColor($r('sys.color.font_secondary'))
                  TextInput({ text: row.source, placeholder: 'PROXY' })
                    .layoutWeight(1)
                    .fontSize(15)
                    .caretColor(this.appStyle.palette.brand)
                    .backgroundColor(this.appStyle.palette.surfaceBlock)
                    .borderRadius(12)
                    .onChange((text: string): void => { row.source = text; })
                  SheetIconButton({
                    icon: $r('sys.symbol.trash'), iconColor: $r('app.color.status_error'),
                    label: $r('app.string.action_delete'), motionEnabled: !this.reduceMotion,
                    onPress: (): void => { this.draft.remove(row.id); }
                  })
                }
                .width('100%')
                Row({ space: 8 }) {
                  TextInput({
                    text: row.target,
                    placeholder: this.draft.recommendedGroup(row) === '' ?
                      $r('app.string.mitm_policy_target') : $r('app.string.custom_rule_target')
                  })
                    .layoutWeight(1)
                    .fontSize(15)
                    .caretColor(this.appStyle.palette.brand)
                    .backgroundColor(this.appStyle.palette.surfaceBlock)
                    .borderRadius(12)
                    .onChange((text: string): void => { row.target = text; })
                  if (this.draft.recommendedGroup(row) !== '') {
                    ChoiceChip({
                      label: $r('app.string.mitm_policy_recommend_group', this.draft.recommendedGroup(row)),
                      tone: 'brand', mono: false, motion: !this.reduceMotion,
                      onTap: (): void => this.draft.useRecommendedGroup(row)
                    })
                      .constraintSize({ maxWidth: '45%' })
                  }
                  if (this.groupOptions.length > 0) {
                    Select(this.groupOptions)
                      .selected(this.draft.groups.indexOf(row.target))
                      .value($r('app.string.mitm_policy_group'))
                      .fontColor(this.appStyle.palette.brand)
                      .onSelect((index: number): void => { row.target = this.draft.groups[index]; })
                  }
                }
                .width('100%')
              }
              .width('100%')
              .padding(14)
              .borderRadius(SHEET_CARD_RADIUS)
              .backgroundColor(this.appStyle.palette.cardBackground)
              .enabled(!this.saving)
            }, (row: MitmPolicyRow): string => row.id.toString())
            SecondaryButton({
              label: $r('app.string.mitm_policy_add'), available: !this.saving,
              onPress: (): void => { this.draft.add(); }
            })
            if (this.issue !== '') {
              NoteCard({ icon: $r('sys.symbol.exclamationmark_circle'), text: this.issue, error: true })
            }
            PrimaryButton({
              label: $r('app.string.action_save'), busy: this.saving,
              onPress: (): void => this.onSave(this.draft)
            })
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
    }
  }
}
