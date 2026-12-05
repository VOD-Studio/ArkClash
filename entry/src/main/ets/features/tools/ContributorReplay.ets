import { common } from '@kit.AbilityKit';
import { curves } from '@kit.ArkUI';
import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { SymbolIcon } from '../../components/SymbolIcon';
import { WindowInsets, windowInsets } from '../../components/WindowInsets';
import { ContributorAvatar } from './ContributorAvatar';
import { ContributorAvatarStore, contributorAvatars } from './ContributorAvatars';
import {
  ContributorPerson, ContributorsBundle, buildContributorPeople, contributorInitial, contributorTotals
} from './ContributorsData';
import { ReplayModel, ReplayPerson } from './ContributorReplayModel';
import { ReplayCue, ReplayCueEvent, ReplayScene } from './ContributorReplayScene';
import { ReplaySound } from './ContributorReplaySound';

// 用户上次选的声音开关：默认打开，本次运行内记住
let soundPreferred: boolean = true;

const FRAME_MS = 33;
const BITMAP_PX = 64;
const SHEET_HIDDEN_OFFSET = 420;

/** 回顾进度（毫秒）。只有时间轴读它，主体不跟着每帧重建。 */
@ObservedV2
class ReplayClock {
  @Trace value: number = 0;
}

@ComponentV2
struct ReplayTimeline {
  @Param @Require clock: ReplayClock;
  @Param endAt: number = 1;
  @Param isPlaying: boolean = true;
  @Param showSlider: boolean = true;
  @Event onToggle: () => void = (): void => {};
  @Event onSeek: (value: number, mode: SliderChangeMode) => void = (): void => {};

  build() {
    Row({ space: 4 }) {
      Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
        SymbolIcon({
          symbol: this.clock.value > this.endAt ? $r('sys.symbol.arrow_clockwise') :
            this.isPlaying ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'),
          iconSize: 18,
          iconColor: '#FFFFFF'
        })
      }
      .width(44)
      .height(44)
      .backgroundColor('#2EFFFFFF')
      .accessibilityText(this.isPlaying ? $r('app.string.contributors_replay_pause') :
        $r('app.string.contributors_replay_play'))
      .onClick((): void => this.onToggle())
      if (this.showSlider) {
        Slider({ value: this.clock.value, min: 0, max: this.endAt, step: 1, style: SliderStyle.OutSet })
          .layoutWeight(1)
          .trackColor('#3DFFFFFF')
          .selectedColor('#FFFFFF')
          .blockColor('#FFFFFF')
          .trackThickness(4)
          .accessibilityText($r('app.string.contributors_replay_timeline'))
          .onChange((value: number, mode: SliderChangeMode): void => {
            this.onSeek(value, mode);
          })
      } else {
        Blank()
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12 })
    .height(60)
    .alignItems(VerticalAlign.Top)
  }
}

function dayNumber(date: string): number {
  const parts = date.split('-');
  if (parts.length !== 3) {
    return NaN;
  }
  return Date.UTC(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2])) / 86400000;
}

function dotted(date: string): string {
  return date.replace(new RegExp('-', 'g'), '.');
}

/**
 * 贡献回顾：按首次出现的日期，贡献者头像依次登场，再拆成方块拼成软件图标；
 * 手指划过方块会被推开，点一块看是谁，底部时间轴可以回到任意一刻。
 * 背景由外层的展开容器提供，这里是透明的。
 */
@ComponentV2
export struct ContributorReplay {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private avatars: ContributorAvatarStore = contributorAvatars;
  @Local private insets: WindowInsets = windowInsets();
  @Param @Require bundle: ContributorsBundle;
  @Param reduceMotion: boolean = false;
  // 从名单进来时直接选中的人（ContributorPerson.key），空串表示从头播放
  @Param focusKey: string = '';
  @Event onClose: () => void = (): void => {};
  @Local private arrived: number = 0;
  @Local private commits: number = 0;
  @Local private issues: number = 0;
  @Local private latestIndex: number = -1;
  @Local private phase: number = 0;
  @Local private selectedIndex: number = -1;
  @Local private isPlaying: boolean = true;
  private clock: ReplayClock = new ReplayClock();
  private lastClockAt: number = 0;
  private haloAnimating: boolean = false;
  @Local private soundOn: boolean = false;
  private sound: ReplaySound = new ReplaySound();
  private bedSlot: number = -1;
  private lastScrubTickAt: number = 0;
  @Local private haloScale: number = 0.5;
  @Local private haloOpacity: number = 0.15;
  @Local private canvasWidth: number = 0;
  @Local private canvasHeight: number = 0;
  @Local private touched: boolean = false;
  @Local private sheetOffset: number = SHEET_HIDDEN_OFFSET;
  @Local private shownIndex: number = -1;
  private people: ContributorPerson[] = [];
  private model: ReplayModel | undefined = undefined;
  private scene: ReplayScene | undefined = undefined;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private bitmaps: ImageBitmap[] = [];
  private timer: number = -1;
  private lastTick: number = 0;
  private frame: number = 0;

  aboutToAppear(): void {
    this.people = buildContributorPeople(this.bundle);
    if (this.people.length === 0) {
      return;
    }
    const model = new ReplayModel(this.people);
    this.model = model;
    let focus = -1;
    for (const entry of model.people) {
      if (entry.person.key === this.focusKey) {
        focus = entry.index;
      }
    }
    const startAt = this.reduceMotion || focus >= 0 ? model.endAt + 200 : 0;
    const scene = new ReplayScene(model, startAt, this.reduceMotion);
    scene.selected = focus;
    this.scene = scene;
    this.isPlaying = scene.playing;
    this.touched = focus >= 0;
    if (startAt >= model.assembleAt) {
      this.haloOpacity = 1;
      this.haloScale = 1;
      this.haloAnimating = true;
    }
    this.clock.value = startAt;
    this.rebuildBitmaps();
    if (focus >= 0) {
      this.showSheet(focus);
    }
    this.syncState();
    this.lastTick = Date.now();
    this.timer = setInterval((): void => this.tick(), FRAME_MS);
    if (soundPreferred) {
      this.enableSound(false);
    }
  }

  aboutToDisappear(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    this.sound.release();
    this.scene?.release();
    this.releaseBitmaps();
  }

  @Monitor('avatars.version')
  onAvatarsChanged(): void {
    this.rebuildBitmaps();
  }

  // ---------- 头像位图 ----------
  private releaseBitmaps(): void {
    for (const bitmap of this.bitmaps) {
      bitmap.close();
    }
    this.bitmaps = [];
  }

  private monogram(person: ContributorPerson): ImageBitmap {
    const off = new OffscreenCanvas(BITMAP_PX, BITMAP_PX);
    const c = off.getContext('2d', this.settings);
    c.fillStyle = person.color;
    c.fillRect(0, 0, BITMAP_PX, BITMAP_PX);
    c.fillStyle = '#FFFFFF';
    c.font = `600 ${Math.round(BITMAP_PX * 0.42)}px sans-serif`;
    c.textAlign = 'center';
    c.textBaseline = 'middle';
    c.fillText(contributorInitial(person.name), BITMAP_PX / 2, BITMAP_PX / 2 + 2);
    return off.transferToImageBitmap();
  }

  private rebuildBitmaps(): void {
    const scene = this.scene;
    const model = this.model;
    if (scene === undefined || model === undefined) {
      return;
    }
    this.releaseBitmaps();
    for (const entry of model.people) {
      const pixels = this.avatars.get(entry.person.login);
      this.bitmaps.push(pixels !== undefined ? new ImageBitmap(pixels) : this.monogram(entry.person));
    }
    scene.setBitmaps(this.bitmaps, this.settings);
  }

  // ---------- 逐帧 ----------
  private tick(): void {
    const scene = this.scene;
    if (scene === undefined) {
      return;
    }
    const now = Date.now();
    const delta = now - this.lastTick;
    this.lastTick = now;
    const cues = scene.step(delta);
    if (this.soundOn) {
      this.playCues(cues, scene);
    }
    this.frame++;
    // 拼完且没人碰时只需偶尔重画（扫光、微闪），降到每 3 帧一次
    if (scene.needsFastFrames() || this.frame % 3 === 0) {
      scene.draw(this.ctx);
    }
    this.syncState();
  }

  // ---------- 声音 ----------
  private panOf(entry: ReplayPerson): number {
    return Math.max(-1, Math.min(1, Math.cos(entry.angle) * entry.radiusX / 200));
  }

  private isMajor(person: ContributorPerson): boolean {
    return person.codeCount + person.issueCount >= 100;
  }

  private playCues(cues: ReplayCueEvent[], scene: ReplayScene): void {
    const model = this.model;
    if (model === undefined) {
      return;
    }
    for (const cue of cues) {
      if (cue.kind === ReplayCue.Arrive) {
        const entry = model.people[cue.personIndex];
        this.sound.arrive(entry.index, this.panOf(entry), this.isMajor(entry.person));
      } else if (cue.kind === ReplayCue.Assemble) {
        this.sound.assemble();
      } else if (cue.kind === ReplayCue.Land) {
        this.sound.land(cue.count);
      } else if (cue.kind === ReplayCue.Finish) {
        this.sound.finish();
      }
    }
    // 铺底和弦每 3.2 秒换一次，拼完后再延 3 秒；之后不再响（省电）
    if (scene.playing && !scene.scrubbing && scene.elapsed < model.endAt + 3000) {
      const slot = Math.floor(scene.elapsed / 3200);
      if (slot !== this.bedSlot) {
        this.bedSlot = slot;
        this.sound.bed(slot);
      }
    }
    this.sound.setRustle(scene.rustleLevel());
  }

  private async enableSound(confirm: boolean): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    // 先把开关亮起来，资源读完之前的触发点自然跳过
    this.soundOn = true;
    this.bedSlot = -1;
    if (await this.sound.prepare(context)) {
      if (confirm && this.soundOn) {
        this.sound.blip();
      }
    } else {
      this.soundOn = false;
    }
  }

  private toggleSound(): void {
    if (this.soundOn) {
      this.soundOn = false;
      soundPreferred = false;
      this.sound.hush();
      return;
    }
    soundPreferred = true;
    this.enableSound(true);
  }

  // 只在值变了才写状态，避免每帧触发界面重建
  private syncState(): void {
    const scene = this.scene;
    const model = this.model;
    if (scene === undefined || model === undefined) {
      return;
    }
    let arrived = 0;
    let commits = 0;
    let issues = 0;
    let latest = -1;
    for (const entry of model.people) {
      if (scene.elapsed >= entry.arriveAt + 800) {
        arrived++;
        commits += entry.person.codeCount;
        issues += entry.person.issueCount;
        latest = entry.index;
      }
    }
    const phase = scene.elapsed >= model.landedAt ? 2 : scene.elapsed >= model.assembleAt ? 1 : 0;
    if (this.arrived !== arrived) {
      this.arrived = arrived;
    }
    if (this.commits !== commits) {
      this.commits = commits;
    }
    if (this.issues !== issues) {
      this.issues = issues;
    }
    if (this.latestIndex !== latest) {
      this.latestIndex = latest;
    }
    if (this.phase !== phase) {
      this.phase = phase;
    }
    if (this.isPlaying !== scene.playing) {
      this.isPlaying = scene.playing;
    }
    const now = Date.now();
    if (scene.scrubbing || now - this.lastClockAt >= 60) {
      this.lastClockAt = now;
      const value = Math.round(scene.elapsed);
      if (this.clock.value !== value && !scene.scrubbing) {
        this.clock.value = value;
      }
    }
    this.syncHalo(phase);
  }

  // 光晕交给系统动画：拼合开始后 2.2 秒渐亮长大；回到拼合前就立即收回
  private syncHalo(phase: number): void {
    const target = phase >= 1;
    if (target && this.haloOpacity < 1 && !this.haloAnimating) {
      this.haloAnimating = true;
      if (this.reduceMotion) {
        this.haloOpacity = 1;
        this.haloScale = 1;
      } else {
        this.getUIContext().animateTo({ duration: 2200, curve: Curve.EaseOut }, (): void => {
          this.haloOpacity = 1;
          this.haloScale = 1;
        });
      }
    } else if (!target && this.haloOpacity > 0.15) {
      this.haloAnimating = false;
      this.getUIContext().animateTo({ duration: 0 }, (): void => {
        this.haloOpacity = 0.15;
        this.haloScale = 0.5;
      });
    }
  }

  // ---------- 选中与详情卡 ----------
  private select(index: number): void {
    const scene = this.scene;
    if (scene === undefined) {
      return;
    }
    const next = scene.selected === index ? -1 : index;
    scene.selected = next;
    this.selectedIndex = next;
    this.touched = true;
    if (next >= 0) {
      this.pingPerson(next);
      this.showSheet(next);
    } else {
      this.hideSheet();
    }
  }

  private pingPerson(index: number): void {
    const model = this.model;
    if (!this.soundOn || model === undefined) {
      return;
    }
    const entry = model.people[index];
    this.sound.ping(index, this.panOf(entry), this.isMajor(entry.person));
  }

  private showSheet(index: number): void {
    this.shownIndex = index;
    this.selectedIndex = index;
    if (this.reduceMotion) {
      this.sheetOffset = 0;
      return;
    }
    this.getUIContext().animateTo({ duration: 500, curve: curves.cubicBezierCurve(0.2, 0.9, 0.25, 1) }, (): void => {
      this.sheetOffset = 0;
    });
  }

  private hideSheet(): void {
    this.selectedIndex = -1;
    if (this.reduceMotion) {
      this.sheetOffset = SHEET_HIDDEN_OFFSET;
      return;
    }
    this.getUIContext().animateTo({ duration: 320, curve: Curve.EaseIn }, (): void => {
      this.sheetOffset = SHEET_HIDDEN_OFFSET;
    });
  }

  private step(direction: number): void {
    const model = this.model;
    const scene = this.scene;
    if (model === undefined || scene === undefined) {
      return;
    }
    const order = model.clockOrder;
    const at = Math.max(0, order.indexOf(scene.selected));
    const next = order[(at + direction + order.length) % order.length];
    scene.selected = next;
    this.shownIndex = next;
    this.selectedIndex = next;
    this.pingPerson(next);
  }

  // 滑块的值被程序更新（跟着播放走）时也会回调 End：没有先 Begin 的 End 和 Moving 一律忽略，只响应真正的拖动。
  private seekFromSlider(value: number, mode: SliderChangeMode): void {
    const scene = this.scene;
    if (scene === undefined) {
      return;
    }
    if (mode === SliderChangeMode.Begin) {
      scene.scrubbing = true;
    } else if (!scene.scrubbing && mode !== SliderChangeMode.Click) {
      return;
    }
    if (mode === SliderChangeMode.End) {
      scene.scrubbing = false;
      this.syncState();
      return;
    }
    // 拖动事件很密：这里只更新时间，画面交给 33 毫秒的定时重画，不在事件里同步重画整屏
    const before = scene.elapsed;
    scene.playing = false;
    scene.seek(value);
    this.scrubSound(before, value);
    this.clock.value = value;
    if (!this.touched) {
      this.touched = true;
    }
    if (this.selectedIndex >= 0) {
      this.hideSheet();
    }
  }

  // 拖时间轴经过每位加入的点，轻「嗒」一声
  private scrubSound(from: number, to: number): void {
    const model = this.model;
    const now = Date.now();
    if (!this.soundOn || model === undefined || now - this.lastScrubTickAt < 80) {
      return;
    }
    for (const entry of model.people) {
      const at = entry.arriveAt + 800;
      if ((from < at) !== (to < at)) {
        this.lastScrubTickAt = now;
        this.sound.scrubTick(entry.index, this.panOf(entry));
        return;
      }
    }
  }

  private togglePlay(): void {
    const scene = this.scene;
    const model = this.model;
    if (scene === undefined || model === undefined) {
      return;
    }
    if (scene.elapsed >= model.endAt) {
      scene.restart();
      this.bedSlot = -1;
      this.touched = false;
      this.hideSheet();
    } else {
      scene.playing = !scene.playing;
    }
    this.isPlaying = scene.playing;
  }

  private shownPerson(): ContributorPerson | undefined {
    const model = this.model;
    if (model === undefined || this.shownIndex < 0 || this.shownIndex >= model.people.length) {
      return undefined;
    }
    return model.people[this.shownIndex].person;
  }

  private openGithub(): void {
    const person = this.shownPerson();
    if (person === undefined || person.login === '') {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.openLink(`https://github.com/${person.login}`).catch((): void => {});
  }

  // ---------- 文案 ----------
  private spanDays(): number {
    let first = '';
    for (const person of this.people) {
      if (person.firstAt !== '' && (first === '' || person.firstAt < first)) {
        first = person.firstAt;
      }
    }
    const last = this.bundle.generatedAt !== '' ? this.bundle.generatedAt : first;
    const days = dayNumber(last) - dayNumber(first);
    return Number.isFinite(days) ? Math.max(1, Math.round(days)) : 0;
  }

  private latestDate(): string {
    const model = this.model;
    if (model === undefined) {
      return '';
    }
    const at = this.latestIndex >= 0 ? this.latestIndex : 0;
    return dotted(model.people[at].person.firstAt);
  }

  @Builder
  HeaderBlock() {
    Column({ space: 2 }) {
      if (this.phase === 2) {
        Text(this.spanDays() > 0 ?
          $r('app.string.contributors_replay_days', this.spanDays()) : $r('app.string.contributors_replay_subtitle'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontColor('#BDD6FF')
        Text(this.people.length === 1 ?
          $r('app.string.contributors_solo_title') : $r('app.string.contributors_thank_title', this.people.length))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(30)
          .lineHeight(38)
          .fontWeight(700)
          .fontColor('#FFFFFF')
          .maxLines(1)
        Text($r('app.string.contributors_totals', contributorTotals(this.bundle).commits, contributorTotals(this.bundle).issues))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .lineHeight(20)
          .fontColor('#E4EEFF')
      } else {
        Text($r('app.string.contributors_replay_subtitle'))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontColor('#BDD6FF')
        Text(this.latestDate() !== '' ? this.latestDate() : 'ArkClash')
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(30)
          .lineHeight(38)
          .fontWeight(700)
          .fontFeature('"tnum" on')
          .fontColor('#FFFFFF')
        if (this.phase === 0) {
          Row({ space: 14 }) {
            this.StatItem(0, $r('app.string.contributors_stat_people'))
            this.StatItem(1, $r('app.string.contributors_stat_commits'))
            this.StatItem(2, $r('app.string.contributors_stat_issues'))
          }
          .margin({ top: 6 })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .opacity(this.selectedIndex >= 0 ? 0 : 1)
    .animation({ duration: 250, curve: Curve.EaseOut })
  }

  @Builder
  StatItem(kind: number, label: ResourceStr) {
    Row({ space: 4 }) {
      Text(`${kind === 0 ? this.arrived : kind === 1 ? this.commits : this.issues}`)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontWeight(600)
        .fontFeature('"tnum" on')
        .fontColor('#FFFFFF')
      Text(label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(13)
        .fontColor('#D6E6FF')
    }
  }

  @Builder
  CircleAction(symbol: Resource, label: Resource, accent: boolean, action: () => void) {
    Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
      SymbolIcon({ symbol: symbol, iconSize: 20, iconColor: accent ? '#0A3FB0' : '#FFFFFF' })
    }
    .width(44)
    .height(44)
    .backgroundColor(accent ? '#FFFFFF' : '#2EFFFFFF')
    .accessibilityText(label)
    .onClick(action)
  }

  @Builder
  SoundButton() {
    Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
      SymbolIcon({
        symbol: this.soundOn ? $r('sys.symbol.speaker_wave_2_fill') : $r('sys.symbol.speaker_slash_fill'),
        iconSize: 20,
        iconColor: this.soundOn ? '#0A3FB0' : '#FFFFFF'
      })
    }
    .width(44)
    .height(44)
    .backgroundColor(this.soundOn ? '#FFFFFF' : '#2EFFFFFF')
    .accessibilityText(this.soundOn ? $r('app.string.contributors_replay_sound_off') :
      $r('app.string.contributors_replay_sound_on'))
    .onClick((): void => {
      this.toggleSound();
    })
  }

  @Builder
  AvatarStrip() {
    List({ space: 10 }) {
      ForEach(this.people, (person: ContributorPerson) => {
        ListItem() {
          Column({ space: 4 }) {
            ContributorAvatar({
              name: person.name,
              login: person.login,
              tint: person.color,
              avatarSize: 44,
              ringWidth: 2,
              ringColor: '#F2FFFFFF',
              ringDashed: person.codeCount === 0
            })
            Text(person.name)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(10.5)
              .fontColor('#F0F6FF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width(56)
              .textAlign(TextAlign.Center)
          }
          .onClick((): void => {
            const model = this.model;
            if (model !== undefined) {
              this.select(model.people.findIndex((entry: ReplayPerson): boolean => entry.person.key === person.key));
            }
          })
        }
      }, (person: ContributorPerson): string => person.key)
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(76)
    .contentStartOffset(20)
    .contentEndOffset(20)
    .alignListItem(ListItemAlign.Center)
    .opacity(this.phase === 2 && this.selectedIndex < 0 ? 1 : 0)
    .hitTestBehavior(this.phase === 2 && this.selectedIndex < 0 ? HitTestMode.Default : HitTestMode.None)
    .animation({ duration: 300, curve: Curve.EaseOut })
  }

  @Builder
  DetailSheet() {
    Column() {
      if (this.shownPerson() !== undefined) {
        Row({ space: 12 }) {
          ContributorAvatar({
            name: this.shownPerson()!.name,
            login: this.shownPerson()!.login,
            tint: this.shownPerson()!.color,
            avatarSize: 52
          })
          Column({ space: 2 }) {
            Text(this.shownPerson()!.name)
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(20)
              .lineHeight(26)
              .fontWeight(700)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Row({ space: 6 }) {
              if (this.shownPerson()!.codeCount > 0) {
                this.RoleChip($r('app.string.contributors_tab_code'))
              }
              if (this.shownPerson()!.issueCount > 0) {
                this.RoleChip($r('app.string.contributors_tab_issues'))
              }
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          this.CircleSheetButton($r('sys.symbol.xmark'), $r('app.string.contributors_replay_close'), (): void => {
            this.select(this.selectedIndex);
          })
        }
        .width('100%')

        Row({ space: 10 }) {
          this.StatCell(0, $r('app.string.contributors_sheet_commits'))
          this.StatCell(1, $r('app.string.contributors_sheet_issues'))
        }
        .width('100%')
        .margin({ top: 14 })

        this.FirstSeenRow()
        this.ShareBar()

        Row({ space: 10 }) {
          this.CircleSheetButton($r('sys.symbol.chevron_left'), $r('app.string.contributors_sheet_prev'),
            (): void => this.step(-1))
          Button({ type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.EMPHASIZED }) {
            Text($r('app.string.contributors_sheet_github'))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(15)
              .fontWeight(600)
              .fontColor(this.appStyle.palette.onBrand)
          }
          .layoutWeight(1)
          .height(48)
          .backgroundColor(this.appStyle.palette.brand)
          .enabled(this.shownPerson()!.login !== '')
          .opacity(this.shownPerson()!.login !== '' ? 1 : 0.4)
          .onClick((): void => this.openGithub())
          this.CircleSheetButton($r('sys.symbol.chevron_right'), $r('app.string.contributors_sheet_next'),
            (): void => this.step(1))
        }
        .width('100%')
        .margin({ top: 16 })
      }
    }
    .width('100%')
    .padding(16)
    .borderRadius(28)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .shadow({ radius: 40, color: '#80000A3C', offsetY: 18 })
    .translate({ y: this.sheetOffset })
  }

  @Builder
  RoleChip(label: ResourceStr) {
    Text(label)
      .fontFamily(this.appStyle.fontFamily)
      .fontSize(12)
      .fontWeight(600)
      .fontColor(this.appStyle.palette.brand)
      .padding({ left: 8, right: 8 })
      .height(20)
      .borderRadius(10)
      .backgroundColor(this.appStyle.palette.brandSoft)
  }

  @Builder
  StatCell(kind: number, label: ResourceStr) {
    Column({ space: 2 }) {
      Text(label)
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
      Text(this.statValue(kind))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(16)
        .fontWeight(700)
        .fontFeature('"tnum" on')
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
  }

  @Builder
  FirstSeenRow() {
    Row() {
      Text($r('app.string.contributors_sheet_first'))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
        .layoutWeight(1)
      Text(this.statValue(2))
        .fontFamily(this.appStyle.fontFamily)
        .fontSize(12)
        .fontWeight(600)
        .fontFeature('"tnum" on')
        .fontColor($r('sys.color.font_primary'))
    }
    .width('100%')
    .margin({ top: 12 })
  }

  @Builder
  ShareBar() {
    Column({ space: 6 }) {
      Row() {
        Text($r('app.string.contributors_sheet_blocks', this.shownTiles()))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .layoutWeight(1)
        Text(`${this.shownShare()}%`)
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(12)
          .fontWeight(600)
          .fontFeature('"tnum" on')
          .fontColor($r('sys.color.font_primary'))
      }
      .width('100%')
      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width('100%')
          .height(6)
          .borderRadius(3)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
        Row()
          .width(`${Math.max(2, this.shownShare())}%`)
          .height(6)
          .borderRadius(3)
          .backgroundColor(this.appStyle.palette.brand)
      }
      .width('100%')
    }
    .margin({ top: 14 })
  }

  private statValue(kind: number): string {
    const person = this.shownPerson();
    if (person === undefined) {
      return '';
    }
    if (kind === 0) {
      return `${person.codeCount}`;
    }
    return kind === 1 ? `${person.issueCount}` : (person.firstAt !== '' ? dotted(person.firstAt) : '—');
  }

  private shownTiles(): number {
    const model = this.model;
    return model !== undefined && this.shownIndex >= 0 ? model.people[this.shownIndex].tileCount : 0;
  }

  private shownShare(): number {
    const model = this.model;
    if (model === undefined || model.tiles.length === 0) {
      return 0;
    }
    return Math.round(this.shownTiles() / model.tiles.length * 100);
  }

  @Builder
  CircleSheetButton(symbol: Resource, label: Resource, action: () => void) {
    Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL }) {
      SymbolIcon({ symbol: symbol, iconSize: 18, iconColor: $r('sys.color.icon_primary') })
    }
    .width(48)
    .height(48)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    .accessibilityText(label)
    .onClick(action)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width(520)
        .height(520)
        .borderRadius(260)
        .radialGradient({
          center: ['50%', '50%'],
          radius: '50%',
          colors: [['#57FFFFFF', 0], ['#24A0C8FF', 0.55], ['#00A0C8FF', 1]]
        })
        .position({ x: this.canvasWidth / 2 - 260, y: this.canvasHeight * 0.46 - 260 })
        .scale({ x: this.haloScale, y: this.haloScale })
        .opacity(this.haloOpacity)
        .hitTestBehavior(HitTestMode.None)

      Canvas(this.ctx)
        .width('100%')
        .height('100%')
        .onReady((): void => {
          this.scene?.draw(this.ctx);
        })
        .onAreaChange((_old: Area, area: Area): void => {
          const w = Number(area.width);
          const h = Number(area.height);
          if (w > 0 && h > 0 && this.scene !== undefined) {
            this.canvasWidth = w;
            this.canvasHeight = h;
            this.scene.resize(w, h);
            this.scene.draw(this.ctx);
          }
        })
        .onTouch((event: TouchEvent): void => {
          const scene = this.scene;
          if (scene === undefined || event.touches.length === 0) {
            return;
          }
          const touch = event.touches[0];
          if (event.type === TouchType.Down) {
            scene.pointerDown(touch.x, touch.y);
            this.lastTick = Date.now();
          } else if (event.type === TouchType.Move) {
            scene.pointerMove(touch.x, touch.y, FRAME_MS);
            if (!this.touched) {
              this.touched = true;
            }
          } else if (event.type === TouchType.Up) {
            const hit = scene.pointerUp();
            if (hit >= 0) {
              this.select(hit);
            } else if (hit === -1 && scene.selected >= 0) {
              this.select(scene.selected);
            }
          } else if (event.type === TouchType.Cancel) {
            scene.pointerUp();
          }
        })

      Column() {
        this.HeaderBlock()
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 24, right: 84, top: this.getUIContext().px2vp(this.insets.top) + 12 })
      .hitTestBehavior(HitTestMode.None)

      Row({ space: 8 }) {
        this.SoundButton()
        this.CircleAction($r('sys.symbol.xmark'), $r('app.string.contributors_replay_close'), false,
          (): void => this.onClose())
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .padding({ right: 16, top: this.getUIContext().px2vp(this.insets.top) + 4 })

      Column() {
        this.AvatarStrip()
        Text(this.phase === 0 && this.latestIndex >= 0 && this.model !== undefined ?
          $r('app.string.contributors_replay_join', this.model.people[this.latestIndex].person.name) : '')
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(14)
          .fontWeight(600)
          .fontColor('#F0F6FF')
          .height(24)
          .width('100%')
          .padding({ left: 24, right: 24 })
          .maxLines(1)
          .opacity(this.selectedIndex >= 0 ? 0 : 1)
        Column() {
          if (this.model !== undefined) {
            ReplayTimeline({
              clock: this.clock,
              endAt: this.model.endAt,
              isPlaying: this.isPlaying,
              showSlider: this.people.length >= 3,
              onToggle: (): void => this.togglePlay(),
              onSeek: (value: number, mode: SliderChangeMode): void => this.seekFromSlider(value, mode)
            })
          }
        }
        .opacity(this.selectedIndex >= 0 ? 0 : 1)
        .hitTestBehavior(this.selectedIndex >= 0 ? HitTestMode.None : HitTestMode.Default)
      }
      .width('100%')
      .alignSelf(ItemAlign.Start)
      .position({ x: 0, y: '100%' })
      .translate({ y: -(this.getUIContext().px2vp(this.insets.bottom) + 168) })

      Column() {
        this.DetailSheet()
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: this.getUIContext().px2vp(this.insets.bottom) + 16 })
      .position({ x: 0, y: '100%' })
      .translate({ y: this.selectedIndex >= 0 ? -this.sheetBottomHeight() : 0 })
      .hitTestBehavior(this.selectedIndex >= 0 ? HitTestMode.Default : HitTestMode.None)
    }
    .width('100%')
    .height('100%')
  }

  // 详情卡的占位高度：内容 + 内边距，用来把它从屏幕底边外推进来
  private sheetBottomHeight(): number {
    return 288 + this.getUIContext().px2vp(this.insets.bottom) + 16;
  }
}
