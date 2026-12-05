import { common } from '@kit.AbilityKit';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { CapsuleSeg, CapsuleSegOption } from '../../components/CapsuleSeg';
import { DestinationTitle } from '../../components/DestinationTitle';
import { ScrollDestination } from '../../components/ScrollDestination';
import { CARD_RADIUS, PAGE_GUTTER } from '../../components/Theme';
import { ContributorReplay, raccoonDotPoints, regionFillColor } from './ContributorReplay';
import {
  ContributorEntry, ContributorsBundle, contributorInitial, contributorsTotal, loadContributors
} from './ContributorsData';
import { SettingsSection } from './SettingsSection';
import { SymbolIcon } from '../../components/SymbolIcon';

const CONTRIBUTE_URL = 'https://github.com/VOD-Studio/ArkClash';

const TAB_OPTIONS: CapsuleSegOption[] = [
  { key: 'code', label: $r('app.string.contributors_tab_code') },
  { key: 'issues', label: $r('app.string.contributors_tab_issues') }
];

// 贡献者页：顶部点阵小浣熊回顾横幅（点击全屏播放回顾动效）+ 提交代码/反馈问题分栏名单。
@ComponentV2
export struct ContributorsPage {
  @Param reduceMotion: boolean = false;
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private bundle: ContributorsBundle = {
    generatedAt: '',
    totalCommits: 0,
    totalIssues: 0,
    milestones: [],
    code: [],
    issues: []
  };
  @Local private selectedTab: number = 0;
  @Local private replayOpen: boolean = false;
  private previewSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private previewCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.previewSettings);

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async load(): Promise<void> {
    this.bundle = await loadContributors(this.context());
  }

  private activeEntries(): ContributorEntry[] {
    return this.selectedTab === 0 ? this.bundle.code : this.bundle.issues;
  }

  private drawMiniRaccoon(): void {
    const ctx = this.previewCtx;
    ctx.clearRect(0, 0, 96, 96);
    const pts = raccoonDotPoints();
    for (const pt of pts) {
      const x = 48 + (pt.x - 253) * 0.21;
      const y = 48 + (pt.y - 256) * 0.21;
      ctx.beginPath();
      ctx.arc(x, y, 1.5, 0, Math.PI * 2);
      ctx.fillStyle = regionFillColor(pt.region);
      ctx.fill();
    }
  }

  @Builder
  HeaderTitle() {
    DestinationTitle({ titleText: $r('app.string.contributors_title') })
  }

  @Builder
  ReplayBanner() {
    Row({ space: 14 }) {
      Canvas(this.previewCtx)
        .width(88)
        .height(88)
        .onReady((): void => { this.drawMiniRaccoon(); })

      Column({ space: 6 }) {
        Text($r('app.string.contributors_replay_title'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(18)
          .fontWeight(700)
          .fontColor('#FFFFFF')
        Text($r('app.string.contributors_replay_desc', contributorsTotal(this.bundle), this.bundle.totalCommits))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontColor('#CCDEFF')
          .maxLines(2)
        Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL }) {
          Row({ space: 6 }) {
            SymbolIcon({ symbol: $r('sys.symbol.play'), iconSize: 13, iconColor: '#0A3FB0' })
            Text($r('app.string.contributors_replay_play'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(13)
              .fontWeight(600)
              .fontColor('#0A3FB0')
          }
        }
        .height(32)
        .padding({ left: 14, right: 16 })
        .backgroundColor('#FFFFFF')
        .margin({ top: 2 })
        .onClick((): void => { this.replayOpen = true; })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 18, bottom: 18 })
    .borderRadius(CARD_RADIUS)
    .linearGradient({
      angle: 135,
      colors: [['#0B2878', 0], ['#0A59F7', 1]]
    })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => { this.replayOpen = true; })
  }

  @Builder
  ContributorRows() {
    if (this.activeEntries().length === 0) {
      Row() {
        Text($r('app.string.contributors_empty'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .constraintSize({ minHeight: 56 })
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)
    } else {
      ForEach(this.activeEntries(), (entry: ContributorEntry, index: number) => {
        if (index > 0) {
          Divider().color(this.appStyle.palette.divider).margin({ left: 66, right: 16 })
        }
        Row({ space: 12 }) {
          Stack() {
            Text(contributorInitial(entry.name))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(16)
              .fontWeight(600)
              .fontColor('#FFFFFF')
          }
          .width(38)
          .height(38)
          .borderRadius(19)
          .backgroundColor(entry.color)
          .flexShrink(0)

          Text(entry.name)
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)

          Text(this.selectedTab === 0 ?
            $r('app.string.contributors_commits_count', entry.count) :
            $r('app.string.contributors_issues_count', entry.count))
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(13)
            .fontFeature('"tnum" on')
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .constraintSize({ minHeight: 58 })
        .padding({ left: 14, right: 16, top: 8, bottom: 8 })
        .alignItems(VerticalAlign.Center)
      }, (entry: ContributorEntry): string => `${this.selectedTab}:${entry.name}`)
    }
  }

  @Builder
  JoinRow() {
    Button({ type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL }) {
      Row({ space: 12 }) {
        SymbolIcon({ symbol: $r('sys.symbol.plus'), iconSize: 20, iconColor: this.appStyle.palette.brand })
        Text($r('app.string.contributors_join'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.appStyle.palette.brand)
          .layoutWeight(1)
          .textAlign(TextAlign.Start)
        SymbolIcon({ symbol: $r('sys.symbol.chevron_right'), iconSize: 14, iconColor: $r('sys.color.icon_secondary') })
      }
      .width('100%')
      .constraintSize({ minHeight: 54 })
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(0)
    .borderRadius(0)
    .backgroundColor(Color.Transparent)
    .onClick((): void => {
      this.context().openLink(CONTRIBUTE_URL).catch((): void => {});
    })
  }

  @Builder
  ReplayCover() {
    ContributorReplay({
      bundle: this.bundle,
      reduceMotion: this.reduceMotion,
      onClose: (): void => { this.replayOpen = false; }
    })
  }

  build() {
    ScrollDestination({
      heading: (): void => this.HeaderTitle(),
      pageShown: (): void => { this.load(); }
    }) {
      Scroll() {
        Column({ space: 16 }) {
          this.ReplayBanner()
          CapsuleSeg({
            options: TAB_OPTIONS,
            selectedIndex: this.selectedTab,
            reduceMotion: this.reduceMotion,
            onSelect: (index: number): void => { this.selectedTab = index; }
          })
          SettingsSection({
            rows: (): void => this.ContributorRows()
          })
          SettingsSection({
            rows: (): void => this.JoinRow()
          })
        }
        .width('100%')
        .padding({ left: PAGE_GUTTER, right: PAGE_GUTTER, top: 16, bottom: 28 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .clipContent(ContentClipMode.SAFE_AREA)
      .scrollBar(BarState.Off)
      .bindContentCover($$this.replayOpen, this.ReplayCover, {
        modalTransition: ModalTransition.ALPHA,
        backgroundColor: '#050E2A'
      })
    }
  }
}
