import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { http } from '@kit.NetworkKit';
import { call, callRaw } from '../shared/ControllerRequest';
import { ControllerSocket, ControllerSocketState } from '../shared/ControllerSocket';
import {
  emptyMitmCaptureState, fetchMitmCaptureState, MitmCaptureStateSnapshot, MitmCaptureTimings, saveBinaryDocument
} from './Mitm';

export interface MitmCaptureSummary {
  id: number;
  connection_id: number;
  started_at: string;
  started_at_unix_ms: number;
  method: string;
  host: string;
  port: number;
  is_tls: boolean;
  original_url: string;
  effective_url: string;
  http_version: string;
  status: string;
  response_status: number | null;
  content_type: string | null;
  request_body_size: number;
  response_body_size: number;
  short_circuited: boolean;
  rule_tags: string[];
  replayed_from: number | null;
  timings: MitmCaptureTimings;
  ws_frame_count: number;
}

export interface MitmBodyDescriptor {
  stored_bytes: number;
  total_bytes: number;
  truncated: boolean;
  content_type: string | null;
  content_encoding: string | null;
}

export interface MitmWsFrame {
  direction: string;
  opcode: number;
  fin: boolean;
  timestamp_unix_ms: number;
  total_bytes: number;
  truncated: boolean;
  payload_base64: string;
  payload_text: string | null;
}

export interface MitmCaptureDetail {
  id: number;
  connection_id: number;
  started_at: string;
  started_at_unix_ms: number;
  timings: MitmCaptureTimings;
  client_addr: string | null;
  server_ip: string | null;
  host: string;
  port: number;
  is_tls: boolean;
  sni: string | null;
  http_version: string;
  method: string;
  original_url: string;
  effective_url: string;
  rule_tags: string[];
  short_circuited: boolean;
  replayed_from: number | null;
  status: string;
  response_status: number | null;
  response_reason: string | null;
  request_headers: Array<[string, string]>;
  request_body: MitmBodyDescriptor;
  response_headers: Array<[string, string]>;
  response_body: MitmBodyDescriptor;
  ws_frames: MitmWsFrame[];
  ws_frames_dropped: number;
}

export interface MitmCaptureBodyPayload {
  text: string;
  base64: string;
  binary: ArrayBuffer;
  contentType: string;
  truncated: boolean;
  totalBytes: number;
  isBinary: boolean;
  isImage: boolean;
}

interface MitmCapturesListResponse {
  entries: MitmCaptureSummary[];
  total: number;
}

interface MitmCaptureEventFrame {
  type: string;
  entry?: MitmCaptureSummary;
  skipped?: number;
}

interface MitmRecordingBody {
  recording: boolean;
}

interface MitmHarPostBody {
  ids?: number[];
  redact: boolean;
}

interface MitmBase64BodyResponse {
  data: string;
  encoding: string;
  decoded: boolean;
  content_type: string | null;
  content_encoding: string | null;
  stored_bytes: number;
  total_bytes: number;
  truncated: boolean;
}

/** 按抓包 id 复用的列表项：状态从 in_progress 变为 completed 时原地刷新，不重建卡片。 */
@ObservedV2
export class MitmCaptureRowItem {
  readonly key: string;
  readonly id: number;
  @Trace summary: MitmCaptureSummary;
  @Trace arrivedBatch: number = 0;

  constructor(summary: MitmCaptureSummary, batch: number) {
    this.id = summary.id;
    this.key = `${summary.id}`;
    this.summary = summary;
    this.arrivedBatch = batch;
  }
}

export async function patchMitmCaptureRecording(filesDir: string,
  recording: boolean): Promise<MitmCaptureStateSnapshot> {
  const body: MitmRecordingBody = { recording: recording };
  const raw = await call(filesDir, http.RequestMethod.PATCH, '/mitm/capture/state', JSON.stringify(body));
  return JSON.parse(raw) as MitmCaptureStateSnapshot;
}

export async function fetchMitmCaptures(filesDir: string, limit: number = 250): Promise<MitmCaptureSummary[]> {
  const raw = await call(filesDir, http.RequestMethod.GET, `/mitm/captures?limit=${limit}`, undefined, 10000,
    8 * 1024 * 1024);
  const parsed = JSON.parse(raw) as MitmCapturesListResponse;
  return Array.isArray(parsed.entries) ? parsed.entries : [];
}

export async function fetchMitmCaptureDetail(filesDir: string, id: number): Promise<MitmCaptureDetail> {
  const raw = await call(filesDir, http.RequestMethod.GET, `/mitm/captures/${id}`, undefined, 10000,
    8 * 1024 * 1024);
  return JSON.parse(raw) as MitmCaptureDetail;
}

export async function deleteMitmCapture(filesDir: string, id: number): Promise<void> {
  await call(filesDir, http.RequestMethod.DELETE, `/mitm/captures/${id}`);
}

export async function clearMitmCaptures(filesDir: string): Promise<void> {
  await call(filesDir, http.RequestMethod.DELETE, '/mitm/captures');
}

function isImageContentType(ct: string): boolean {
  const lower = ct.toLowerCase();
  return lower.startsWith('image/png') || lower.startsWith('image/jpeg') || lower.startsWith('image/jpg') ||
    lower.startsWith('image/webp') || lower.startsWith('image/gif');
}

function isTextContentType(ct: string): boolean {
  const lower = ct.toLowerCase();
  if (lower === '') {
    return true;
  }
  return lower.startsWith('text/') || lower.includes('json') || lower.includes('xml') ||
    lower.includes('javascript') || lower.includes('ecmascript') || lower.includes('x-www-form-urlencoded') ||
    lower.includes('graphql') || lower.includes('yaml') || lower.includes('css') || lower.includes('csv');
}

export async function fetchMitmCaptureBody(filesDir: string, id: number,
  side: 'request' | 'response'): Promise<MitmCaptureBodyPayload> {
  const endpoint = side === 'request' ? `/mitm/captures/${id}/request-body` : `/mitm/captures/${id}/response-body`;
  let rawResp: string;
  try {
    rawResp = await call(filesDir, http.RequestMethod.GET, `${endpoint}?decode=true&format=base64`, undefined, 15000,
      16 * 1024 * 1024);
  } catch (_decodeErr) {
    // 截断或损坏的压缩流无法解压时，自动回退到原始字节。
    rawResp = await call(filesDir, http.RequestMethod.GET, `${endpoint}?decode=false&format=base64`, undefined, 15000,
      16 * 1024 * 1024);
  }
  const parsed = JSON.parse(rawResp) as MitmBase64BodyResponse;
  const contentType = parsed.content_type ?? '';
  const isImg = isImageContentType(contentType);
  const helper = new util.Base64Helper();
  const bytes: Uint8Array = parsed.data !== '' ? helper.decodeSync(parsed.data) : new Uint8Array(0);
  const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;

  let text = '';
  let isBinary = isImg || !isTextContentType(contentType);
  if (!isImg && bytes.length > 0) {
    // 若嗅探到大量 NUL 控制字节，判定为二进制正文。
    const probe = Math.min(bytes.length, 512);
    let nulls = 0;
    for (let i = 0; i < probe; i++) {
      if (bytes[i] === 0) { nulls++; }
    }
    if (nulls > 0) {
      isBinary = true;
    } else {
      const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
      text = decoder.decodeToString(bytes);
    }
  }

  return {
    text: text,
    base64: parsed.data,
    binary: buffer,
    contentType: contentType,
    truncated: parsed.truncated,
    totalBytes: parsed.total_bytes,
    isBinary: isBinary,
    isImage: isImg
  };
}

export async function exportMitmHar(context: common.UIAbilityContext, redact: boolean,
  ids?: number[]): Promise<boolean> {
  const day = new Date().toISOString().slice(0, 10);
  const fileName = ids !== undefined && ids.length === 1 ?
    `ArkClash-capture-${ids[0]}-${day}.har` : `ArkClash-captures-${day}.har`;
  let rawBytes: ArrayBuffer;
  if (ids !== undefined && ids.length > 0) {
    const body: MitmHarPostBody = { ids: ids, redact: redact };
    const result = await callRaw(context.filesDir, http.RequestMethod.POST, '/mitm/captures/har',
      JSON.stringify(body), 30000, 32 * 1024 * 1024);
    rawBytes = result.data;
  } else {
    const result = await callRaw(context.filesDir, http.RequestMethod.GET,
      `/mitm/captures/har?redact=${redact ? 'true' : 'false'}`, undefined, 30000, 32 * 1024 * 1024);
    rawBytes = result.data;
  }
  return saveBinaryDocument(context, fileName, rawBytes);
}

const CAPTURE_RING_LIMIT = 500;

/** 抓包实时流管理：仅在抓包页可见且应用在前台时建立 WebSocket，离页立刻断开。 */
export class MitmCaptureStreamController {
  private socket?: ControllerSocket;
  private filesDir: string = '';
  private itemsById: Map<number, MitmCaptureRowItem> = new Map<number, MitmCaptureRowItem>();
  private ordered: MitmCaptureRowItem[] = [];
  private batch: number = 0;
  private onUpdate: (rows: MitmCaptureRowItem[], isDelta: boolean, batch: number) => void;
  private onState: (state: ControllerSocketState) => void;
  private onLagged: () => void;

  constructor(
    onUpdate: (rows: MitmCaptureRowItem[], isDelta: boolean, batch: number) => void,
    onState: (state: ControllerSocketState) => void,
    onLagged: () => void
  ) {
    this.onUpdate = onUpdate;
    this.onState = onState;
    this.onLagged = onLagged;
  }

  get currentRows(): MitmCaptureRowItem[] {
    return this.ordered;
  }

  get currentBatch(): number {
    return this.batch;
  }

  start(filesDir: string): void {
    this.filesDir = filesDir;
    this.stop();
    this.socket = new ControllerSocket('/mitm/captures/stream', (raw: string): void => {
      this.handleMessage(raw);
    }, (state: ControllerSocketState): void => {
      this.onState(state);
    });
    this.socket.start(filesDir);
  }

  stop(): void {
    this.socket?.stop();
    this.socket = undefined;
  }

  loadSnapshot(entries: MitmCaptureSummary[]): void {
    const nextOrdered: MitmCaptureRowItem[] = [];
    const nextMap = new Map<number, MitmCaptureRowItem>();
    // 内核 query 已按最新在前或升序返回；按 id 降序排列保证最新抓包在顶部。
    const sorted = entries.slice().sort((a: MitmCaptureSummary, b: MitmCaptureSummary): number => b.id - a.id);
    for (const entry of sorted) {
      const existing = this.itemsById.get(entry.id);
      if (existing !== undefined) {
        existing.summary = entry;
        nextMap.set(entry.id, existing);
        nextOrdered.push(existing);
      } else {
        const created = new MitmCaptureRowItem(entry, 0);
        nextMap.set(entry.id, created);
        nextOrdered.push(created);
      }
    }
    this.itemsById = nextMap;
    this.ordered = nextOrdered;
    this.onUpdate(this.ordered.slice(), false, this.batch);
  }

  removeById(id: number): void {
    if (!this.itemsById.delete(id)) {
      return;
    }
    this.ordered = this.ordered.filter((item: MitmCaptureRowItem): boolean => item.id !== id);
    this.onUpdate(this.ordered.slice(), false, this.batch);
  }

  clear(): void {
    this.itemsById.clear();
    this.ordered = [];
    this.onUpdate([], false, this.batch);
  }

  private handleMessage(raw: string): void {
    let frame: MitmCaptureEventFrame;
    try {
      frame = JSON.parse(raw) as MitmCaptureEventFrame;
    } catch (_error) {
      return;
    }
    if (frame.type === 'lagged') {
      this.onLagged();
      return;
    }
    const entry = frame.entry;
    if (entry === undefined) {
      return;
    }
    const existing = this.itemsById.get(entry.id);
    if (existing !== undefined) {
      existing.summary = entry;
      this.onUpdate(this.ordered.slice(), false, this.batch);
      return;
    }
    this.batch++;
    const created = new MitmCaptureRowItem(entry, this.batch);
    this.itemsById.set(entry.id, created);
    const next = [created, ...this.ordered];
    while (next.length > CAPTURE_RING_LIMIT) {
      const dropped = next.pop();
      if (dropped !== undefined) {
        this.itemsById.delete(dropped.id);
      }
    }
    this.ordered = next;
    this.onUpdate(this.ordered.slice(), true, this.batch);
  }

  async refreshState(): Promise<MitmCaptureStateSnapshot> {
    if (this.filesDir === '') {
      return emptyMitmCaptureState();
    }
    return fetchMitmCaptureState(this.filesDir);
  }
}
