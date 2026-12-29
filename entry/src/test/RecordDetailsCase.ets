import { ComponentContent, FrameCallback, FrameNode, UIContext } from '@kit.ArkUI';
import { expect } from '@ohos/hypium';
import { ConnectionRecordDetails } from '../main/ets/features/tools/RecordDetails';
import { ConnectionRecordView } from '../main/ets/features/tools/RecordLogic';

const record: ConnectionRecordView = {
  key: 'v4', downloadSpeed: 0, uploadSpeed: 0, rankSpeed: 0, duration: 0,
  connection: {
    id: 'v4', start: '2026-01-01T00:00:00Z', chains: ['DIRECT'], providerChains: [], rule: 'Domain',
    rulePayload: 'demo.example', upload: 0, download: 0,
    metadata: {
      host: 'demo.example', type: 'HTTPS', network: 'tcp', sourceIP: '127.0.0.1', sourcePort: '12345',
      destinationIP: '192.0.2.1', destinationPort: '443', sourceIPASN: '', destinationIPASN: '',
      sourceGeoIP: [], destinationGeoIP: [], specialProxy: '', specialRules: '', dnsMode: 'normal',
      sniffHost: '', remoteDestination: ''
    }
  }
};

@ObservedV2
class LocationState {
  @Trace text: string = '';
}

@ComponentV2
struct DetailHost {
  @Param @Require location: LocationState;

  build() {
    Stack() {
      ConnectionRecordDetails({ record: record, locationText: this.location.text, live: false })
    }.id('request-details-test')
  }
}

@Builder
function details(location: LocationState) {
  DetailHost({ location: location })
}

function shows(node: FrameNode | null | undefined, value: string): boolean {
  if (!node) { return false; }
  if (node.getNodeType() === 'Text') {
    const info = node.getInspectorInfo() as Record<string, Record<string, string>>;
    return info['$attrs']['content'] === value;
  }
  for (let i = 0; i < node.getChildrenCount(); ++i) {
    if (shows(node.getChild(i), value)) { return true; }
  }
  return false;
}

class AfterLayout extends FrameCallback {
  private done: () => void;
  constructor(done: () => void) { super(); this.done = done; }
  onIdle(_time: number): void { this.done(); }
}

async function expectVisible(ui: UIContext, text: string): Promise<void> {
  for (let i = 0; i < 5; ++i) {
    await new Promise<void>((done: () => void): void => { ui.postFrameCallback(new AfterLayout(done)); });
    if (shows(ui.getFrameNodeById('request-details-test'), text)) { return; }
  }
  throw new Error(`请求详情未显示：${text}`);
}

export async function verifyDetailLocation(): Promise<void> {
  const ui = UIContext.getCallingScopeUIContext() ?? UIContext.getAllUIContexts()[0];
  const location = new LocationState();
  const content = new ComponentContent<LocationState>(ui, wrapBuilder(details), location);
  ui.getOverlayManager().addComponentContent(content);
  try {
    await expectVisible(ui, '192.0.2.1:443');
    const root = ui.getFrameNodeById('request-details-test');
    expect(shows(root, '—')).assertTrue();
    ui.runScopedTask((): void => { location.text = 'us · 64512 Example'; });
    await expectVisible(ui, 'us · 64512 Example');
    expect(shows(root, '—')).assertFalse();
  } finally {
    ui.getOverlayManager().removeComponentContent(content);
    content.dispose();
  }
}
