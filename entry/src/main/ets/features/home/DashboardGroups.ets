import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { common } from '@kit.AbilityKit';
import { connection, Connection } from '../../client/Connection';
import { getGroupRows, GroupRow } from '../../client/Controller';
import { DASHBOARD_CARD } from '../../components/Theme';
import { DashboardCardHeader } from './DashboardCardHeader';
import { AppGlyph } from '../../components/AppGlyph';
import { DashboardGroupRow } from './DashboardGroupRow';

// 卡片里最多列出的代理组行数，多出的用一行提示。
const MAX_ROWS = 4;

@ComponentV2
export struct DashboardGroups {
  @Local private appStyle: AppearanceState = appAppearance;
  @Param visible: boolean = false;
  @Param interactive: boolean = true;
  @Param profileReady: boolean = false;
  @Param profileId: string = '';
  @Param summaryGroups: string[] = [];
  @Param latencyRevision: number = 0;
  @Event onOpen: () => void = () => {};
  @Event onOpenGroup: (group: string) => void = (_group: string): void => {};
  @Local conn: Connection = connection;
  @Local rows: GroupRow[] | undefined = undefined;
  @Local loading: boolean = false;
  @Local failed: boolean = false;
  private generation: number = 0;
  private target: string = '';
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  aboutToAppear(): void {
    this.sync();
  }

  aboutToDisappear(): void {
    this.generation++;
  }

  @Monitor('visible', 'profileId', 'conn.routeRevision', 'conn.state', 'conn.coreReady', 'conn.mode', 'latencyRevision')
  sync(): void {
    if (this.profileId !== this.target || !this.conn.coreReady) {
      this.rows = undefined;
      this.failed = false;
      this.target = this.profileId;
    }
    this.generation++;
    this.loading = false;
    if (this.visible && this.conn.coreReady) {
      this.refresh();
    }
  }

  private async refresh(): Promise<void> {
    const generation = ++this.generation;
    const cold = this.rows === undefined && this.summaryGroups.length === 0;
    if (cold) {
      this.loading = true;
    }
    this.failed = false;
    try {
      const rows = await getGroupRows(this.context.filesDir);
      if (generation === this.generation && this.visible && this.conn.coreReady) {
        this.rows = rows;
      }
    } catch (e) {
      if (generation === this.generation) {
        this.failed = true;
      }
    } finally {
      if (generation === this.generation) {
        this.loading = false;
      }
    }
  }

  private names(): string[] {
    if (this.conn.mode === 'direct') {
      return [];
    }
    if (this.conn.coreReady && this.rows !== undefined) {
      return this.rows.map((row: GroupRow): string => row.name);
    }
    return this.summaryGroups;
  }

  // 内核就绪前先用缓存的组名占位，节点和延迟等内核数据到了再补。
  private displayRows(): GroupRow[] {
    if (this.conn.mode === 'direct') {
      return [];
    }
    if (this.conn.coreReady && this.rows !== undefined) {
      return this.rows;
    }
    return this.summaryGroups.map((name: string): GroupRow => ({ name: name, node: '', delay: 0 }));
  }

  private hint(): ResourceStr {
    if (this.failed) {
      return $r('app.string.dash_groups_failed');
    }
    if (!this.profileReady) {
      return $r('app.string.home_no_profile');
    }
    if (this.names().length === 0) {
      return $r('app.string.dash_groups_empty');
    }
    return $r('app.string.node_after_connect');
  }

  build() {
    Column({ space: 8 }) {
      DashboardCardHeader({ title: $r('app.string.card_group'), glyph: 'layers' })
      if (this.names().length > 0) {
        Column() {
          ForEach(this.displayRows().slice(0, MAX_ROWS), (row: GroupRow): void => {
            DashboardGroupRow({ groupName: row.name, nodeName: row.node, delay: row.delay,
              active: this.conn.connected, interactive: this.interactive,
              onPress: (): void => { this.onOpenGroup(row.name); } })
          // 键带上节点和延迟：只用组名时，占位行和内核数据的键相同，行不会重新渲染。
          }, (row: GroupRow): string => `${row.name}\n${row.node}\n${row.delay}`)
          if (this.displayRows().length > MAX_ROWS) {
            Text($r('app.string.dash_groups_more', this.displayRows().length - MAX_ROWS))
              .fontFamily(this.appStyle.fontFamily)
              .fontSize(12)
              .lineHeight(16)
              .fontColor($r('sys.color.font_tertiary'))
              .margin({ top: 4 })
          }
        }
        .width('100%')
      } else if (this.loading) {
        Column({ space: 8 }) {
          ForEach([0, 1], (_index: number): void => {
            Row({ space: 12 }) {
              Circle({ width: 36, height: 36 }).fill(this.appStyle.palette.track)
              Column({ space: 6 }) {
                Row().width('46%').height(14).borderRadius(4).backgroundColor(this.appStyle.palette.track)
                Row().width('70%').height(12).borderRadius(4).backgroundColor(this.appStyle.palette.track)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Row().width(58).height(26).borderRadius(13).backgroundColor(this.appStyle.palette.track)
            }
            .width('100%')
            .height(48)
          }, (index: number): string => `${index}`)
        }
        .width('100%')
        .opacity(0.55)
      } else {
        Column({ space: 6 }) {
          Stack() {
            AppGlyph({ name: 'layers', iconSize: 26, iconColor: $r('sys.color.font_secondary') })
          }
          .width(64)
          .height(64)
          .borderRadius(22)
          .backgroundColor(this.appStyle.palette.tileBackground)
          Text(this.hint())
            .fontFamily(this.appStyle.fontFamily)
            .fontSize(15)
            .lineHeight(20)
            .fontWeight(600)
            .fontColor($r('sys.color.font_secondary'))
            .textAlign(TextAlign.Center)
          if (this.failed) {
            Button($r('app.string.dash_retry'))
              .fontFamily(this.appStyle.fontFamily)
              .enabled(this.interactive && !this.loading)
              .onClick((): void => { this.refresh(); })
          }
        }
        .width('100%')
        .padding({ top: 12, bottom: 12 })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .attributeModifier(DASHBOARD_CARD)
    .backgroundColor(this.appStyle.palette.cardBackground)
    .onClick((): void => { if (this.interactive && this.names().length > 0) { this.onOpen(); } })
  }
}
