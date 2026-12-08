import { vpnControl, WidgetControlCard, WidgetVpnStatus } from './WidgetControls';

const quickStorage = new LocalStorage();

@Entry(quickStorage)
@Component
struct QuickWidget {
  @LocalStorageProp('formId') formId: string = '';
  @LocalStorageProp('state') state: string = 'unknown';
  @LocalStorageProp('vpnAction') vpnAction: string = 'open';
  @LocalStorageProp('profile') profile: string = '';
  @LocalStorageProp('problem') problem: string = '';

  build() {
    Stack() {
      WidgetControlCard({ title: $r('app.string.dash_vpn'), formId: this.formId,
        vpn: vpnControl(this.formId, this.state, this.vpnAction),
        refresh: (this.state === 'unknown' || this.problem === 'retry') && this.vpnAction !== 'refresh' }) {
        Column({ space: 3 }) {
          WidgetVpnStatus({ state: this.state })
          if (this.problem !== '' || this.profile !== '') {
            Text(this.problem === 'open' ? $r('app.string.widget_review') :
              this.problem === 'retry' ? $r('app.string.widget_retry_hint') : this.profile)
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
