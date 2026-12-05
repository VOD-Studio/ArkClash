import { lanControl, vpnControl, WidgetControlCard } from './WidgetControls';

const lanStorage = new LocalStorage();

@Entry(lanStorage)
@Component
struct LanWidget {
  @LocalStorageProp('formId') formId: string = '';
  @LocalStorageProp('state') state: string = 'unknown';
  @LocalStorageProp('vpnAction') vpnAction: string = 'open';
  @LocalStorageProp('lan') lan: string = 'unknown';
  @LocalStorageProp('endpoint') endpoint: string = '';
  @LocalStorageProp('problem') problem: string = '';
  @LocalStorageProp('canShare') canShare: string = 'no';

  private sharingDetail(): ResourceStr {
    switch (this.lan) {
      case 'on': return this.endpoint || $r('app.string.widget_lan_no_endpoint');
      case 'waiting': return $r('app.string.widget_lan_wait');
      case 'off': return $r('app.string.widget_lan_off');
      default: return $r('app.string.widget_lan_unknown');
    }
  }

  build() {
    Stack() {
      WidgetControlCard({ title: $r('app.string.lan_proxy'), formId: this.formId, state: this.state,
        vpn: vpnControl(this.formId, this.state, this.vpnAction), showSharing: true,
        sharing: lanControl(this.formId, this.state, this.lan),
        allowSharing: this.canShare === 'yes' && this.vpnAction !== 'busy',
        refresh: (this.state === 'unknown' || this.lan === 'unknown' || this.problem === 'retry') &&
          this.vpnAction !== 'refresh' }) {
        Column({ space: 2 }) {
          Text(this.sharingDetail())
            .fontSize(23)
            .minFontSize(13)
            .maxFontSize(23)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          if (this.problem !== '') {
            Text(this.problem === 'open' ? $r('app.string.widget_review') : $r('app.string.widget_retry_hint'))
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
  }
}
