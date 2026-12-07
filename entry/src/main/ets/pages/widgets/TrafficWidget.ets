import { WidgetHeader } from './WidgetControls';

const trafficStorage = new LocalStorage();

@Entry(trafficStorage)
@Component
struct TrafficWidget {
  @LocalStorageProp('formId') formId: string = '';
  @LocalStorageProp('state') state: string = 'unknown';
  @LocalStorageProp('profile') profile: string = '';
  @LocalStorageProp('uploaded') uploaded: string = '';
  @LocalStorageProp('downloaded') downloaded: string = '';
  @LocalStorageProp('total') total: string = '';
  @LocalStorageProp('stamp') stamp: string = '';
  @LocalStorageProp('problem') problem: string = '';

  @Builder
  counter(label: Resource, value: string) {
    Row({ space: 6 }) {
      Text(label)
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
      Text(value)
        .fontSize(14)
        .minFontSize(11)
        .maxFontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.End)
    }
    .accessibilityGroup(true)
    .width('100%')
  }

  build() {
    Column() {
      WidgetHeader({ title: $r('app.string.widget_traffic_name'), state: this.state, formId: this.formId,
        refresh: true })
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text($r('app.string.widget_total'))
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
          Text(this.total || $r('app.string.widget_unavailable'))
            .fontSize(27)
            .minFontSize(16)
            .maxFontSize(27)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .accessibilityGroup(true)
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(5)
        if (this.uploaded !== '' && this.downloaded !== '') {
          Column({ space: 5 }) {
            this.counter($r('app.string.traffic_upload'), this.uploaded)
            this.counter($r('app.string.traffic_download'), this.downloaded)
          }
          .layoutWeight(4)
        }
      }
      .width('100%')
      .layoutWeight(1)
      Row({ space: 8 }) {
        Text(this.problem === 'open' ? $r('app.string.widget_review') :
          this.problem === 'retry' ? $r('app.string.widget_retry_hint') : this.profile)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.stamp !== '') {
          Text($r('app.string.widget_updated', this.stamp))
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
        }
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 8, bottom: 12 })
    .backgroundColor($r('app.color.widget_surface'))
  }
}
