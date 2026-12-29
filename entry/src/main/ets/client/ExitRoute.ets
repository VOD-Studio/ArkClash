import { ProxySummaryReference } from './Controller';
import { ProbeStamp } from './ProbeProtocol';
import { RoutedProbeRequest } from './RoutedProbe';

// 规则预判只给节点名，首页已有的选组快照能区分同名实例。两者必须逐跳吻合。
function selectedId(chain: string[], picks?: Map<string, ProxySummaryReference>): string {
  if (chain.length === 1 && chain[0] === 'DIRECT') { return 'DIRECT'; }
  let id = '';
  for (let index = 1; index < chain.length; index++) {
    const member = picks?.get(chain[index - 1]);
    if (member === undefined || member.name !== chain[index]) { return ''; }
    id = member.id;
  }
  return id;
}

export class ExitRoute {
  private picks?: Map<string, ProxySummaryReference>;
  private chain: string[] = [];
  private measuredId: string = '';
  private stop?: () => void;

  update(picks: Map<string, ProxySummaryReference>): void {
    this.picks = picks;
    if (this.measuredId === '') { this.measuredId = selectedId(this.chain, picks); }
  }

  cancel(): void {
    this.stop?.();
  }

  move(keep: boolean): void {
    this.cancel();
    this.picks = undefined;
    this.chain = [];
    if (!keep) { this.measuredId = ''; }
  }

  clearMeasurement(): void {
    this.cancel();
    this.chain = [];
    this.measuredId = '';
  }

  get reusable(): boolean { return this.measuredId !== ''; }

  // 仅用于缓存，取不到快照或超过预算就放弃复用，不能阻塞下一轮实测。
  check(filesDir: string, source: string, stamp: ProbeStamp, remember: boolean): Promise<boolean> {
    const request = new RoutedProbeRequest();
    return new Promise<boolean>((resolve): void => {
      const stop = (): void => {
        request.cancel();
        finish([]);
      };
      const timer = setTimeout(stop, 1000);
      const finish = (chain: string[]): void => {
        if (this.stop !== stop) { return; }
        clearTimeout(timer);
        this.stop = undefined;
        const id = selectedId(chain, this.picks);
        if (remember) {
          this.chain = chain;
          this.measuredId = id;
        }
        resolve(id !== '' && this.measuredId === id);
      };
      this.stop = stop;
      request.routeChain(filesDir, source.split('/', 3)[2], stamp.bootId, stamp.revision)
        .then(finish, (): void => finish([]));
    });
  }
}
