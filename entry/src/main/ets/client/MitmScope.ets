import { http } from '@kit.NetworkKit';
import { call } from '../shared/ControllerRequest';

export interface MitmScope {
  tlsEnabled: boolean;
  tlsTargets: boolean;
  tlsPorts: string[];
  httpEnabled: boolean;
  httpTargets: boolean;
  httpPorts: string[];
  includePlaintext: boolean;
  filterActive: boolean;
  filterEmpty: boolean;
}

export async function fetchMitmScope(filesDir: string): Promise<MitmScope> {
  const raw = await call(filesDir, http.RequestMethod.GET, '/arkclash/mitm/scope');
  return JSON.parse(raw) as MitmScope;
}
