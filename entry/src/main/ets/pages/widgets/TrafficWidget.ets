import { WidgetButton, WidgetHeader } from './WidgetControls';

@Component
struct TrafficMetric {
  @Prop label: Resource = $r('app.string.widget_total');
  @Prop value: string = '';
  @Prop accent: Resource = $r('app.color.widget_brand');

  build() {
    Column({ space: 2 }) {
      Row({ space: 5 }) {
        Circle({ width: 6, height: 6 }).fill(this.accent)
        Text(this.label)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      Text(this.value === '' ? '—' : this.value)
        .fontSize(20)
        .minFontSize(11)
        .maxFontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .accessibilityText(this.value === '' ? $r('app.string.widget_unavailable') : this.value)
        .width('100%')
    }
    .accessibilityGroup(true)
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Center)
    .height('100%')
    .padding({ left: 10, right: 10 })
    .borderRadius(22)
    .backgroundColor($r('app.color.widget_tile'))
  }
}

const trafficStorage = new LocalStorage();

@Entry(trafficStorage)
@Component
struct TrafficWidget {
  @LocalStorageProp('formId') formId: string = '';
  @LocalStorageProp('state') state: string = 'unknown';
  @LocalStorageProp('profile') profile: string = '';
  @LocalStorageProp('up') up: string = '';
  @LocalStorageProp('down') down: string = '';
  @LocalStorageProp('total') total: string = '';
  @LocalStorageProp('stamp') stamp: string = '';
  @LocalStorageProp('problem') problem: string = '';

  build() {
    Column({ space: 4 }) {
      WidgetHeader({ title: $r('app.string.widget_traffic_name'), state: this.state, formId: this.formId,
        refresh: true, appShortcut: false })
      Row({ space: 6 }) {
        TrafficMetric({ label: $r('app.string.traffic_upload'), value: this.up, accent: $r('app.color.upload') })
          .layoutWeight(1)
        TrafficMetric({ label: $r('app.string.traffic_download'), value: this.down })
          .layoutWeight(1)
        TrafficMetric({ label: $r('app.string.widget_total'), value: this.total, accent: $r('app.color.status_idle') })
          .layoutWeight(1)
      }
      .width('100%')
      .layoutWeight(1)
      Row({ space: 8 }) {
        Column({ space: 1 }) {
          if (this.problem !== '' || this.profile !== '') {
            Text(this.problem === 'open' ? $r('app.string.widget_review') :
              this.problem === 'retry' ? $r('app.string.widget_retry_hint') : this.profile)
              .fontSize(12)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (this.stamp !== '' || (this.up === '' && this.down === '' && this.total === '')) {
            Text(this.stamp !== '' ? $r('app.string.widget_updated', this.stamp) : $r('app.string.widget_no_sample'))
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(3)
        WidgetButton({ action: 'open', openLabel: $r('app.string.widget_open_app') })
          .layoutWeight(2)
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 14, top: 6, bottom: 8 })
    .borderRadius(34)
    .backgroundColor($r('app.color.widget_surface'))
  }
}
