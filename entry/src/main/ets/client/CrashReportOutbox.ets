import { util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { crashReportOutboxDirectory } from '../shared/CrashReportAuthorization';
import { listDir, removeFile, writeTextAsync } from '../shared/Files';
import { CrashEvidence, CRASH_REPORT_AGE_MS, CRASH_REPORT_LIMIT, reportFromEvidence } from './CrashReport';

const MAX_BYTES = 2 * 1024 * 1024;
const MAX_RECORDS = 256;
const RECORD_NAME = /^(\d{13})-[a-z0-9_-]{1,220}\.json$/i;
const RECORD_LIMIT = CRASH_REPORT_LIMIT + 1024;

export interface OutboxReport {
  id: string;
  body: string;
  at: number;
  attempts: number;
  next: number;
}

export interface OutboxFile {
  name: string;
  record: OutboxReport;
}

export class CrashReportOutbox {
  private dir: string;
  private records: Map<string, OutboxReport> = new Map();
  private sizes: Map<string, number> = new Map();
  private work: Promise<void> = Promise.resolve();

  constructor(filesDir: string) {
    this.dir = crashReportOutboxDirectory(filesDir);
  }

  private run(action: () => Promise<void>): Promise<void> {
    const next = this.work.then(action);
    this.work = next.catch((): void => {});
    return next;
  }

  open(since: number, now: number): Promise<void> {
    return this.run(async (): Promise<void> => {
      this.records.clear();
      this.sizes.clear();
      try {
        if (!(await fs.access(this.dir))) { await fs.mkdir(this.dir, true); }
      } catch (_error) {
        await fs.mkdir(this.dir, true);
      }
      for (const name of await listDir(this.dir)) {
        if (name.endsWith('.tmp')) {
          await removeFile(`${this.dir}/${name}`);
          continue;
        }
        if (!RECORD_NAME.test(name)) { continue; }
        try {
          const path = `${this.dir}/${name}`;
          const size = (await fs.stat(path)).size;
          if (size > RECORD_LIMIT) {
            await removeFile(path);
            continue;
          }
          const record = JSON.parse(await fs.readText(path)) as OutboxReport;
          if (record.at >= since && record.at >= now - CRASH_REPORT_AGE_MS &&
            name.startsWith(`${record.at}-`) && record.at <= now + 15 * 60000 &&
            typeof record.id === 'string' && typeof record.body === 'string' &&
            Number.isInteger(record.attempts) && record.attempts >= 0 && Number.isFinite(record.next)) {
            this.records.set(name, record);
            this.sizes.set(name, size);
          } else {
            await removeFile(path);
          }
        } catch (_error) {
          await removeFile(`${this.dir}/${name}`);
        }
      }
      await this.trim(now);
    });
  }

  enqueue(evidence: CrashEvidence, since: number, now: number): Promise<void> {
    return this.run(async (): Promise<void> => {
      if (since <= 0 || evidence.at < since || evidence.at < now - CRASH_REPORT_AGE_MS ||
        evidence.at > now + 15 * 60000) { return; }
      const key = evidence.key.replace(/:/g, '_');
      const name = `${evidence.at}-${key}.json`;
      if (!RECORD_NAME.test(name) || this.records.has(name) ||
        (evidence.source === 'go_runtime' &&
          Array.from(this.records.keys()).some((existing: string): boolean => existing.endsWith(`-${key}.json`)))) {
        return;
      }
      const id = util.generateRandomUUID(true);
      const body = JSON.stringify(reportFromEvidence(evidence, id));
      // 报告字段限定为 ASCII，字符串长度也是传输字节数。
      if (body.length > CRASH_REPORT_LIMIT) { return; }
      await this.save(name, { id: id, body: body, at: evidence.at, attempts: 0, next: 0 });
      await this.trim(now);
    });
  }

  async next(since: number, now: number): Promise<OutboxFile | undefined> {
    await this.run(async (): Promise<void> => {
      await this.trim(now);
    });
    let result: OutboxFile | undefined;
    this.records.forEach((record: OutboxReport, name: string): void => {
      if (record.body !== '' && record.at >= since &&
        (result === undefined || record.next < result.record.next ||
          (record.next === result.record.next && record.at < result.record.at))) {
        result = { name: name, record: record };
      }
    });
    return result;
  }

  finish(file: OutboxFile, next: number | undefined): Promise<void> {
    return this.run(async (): Promise<void> => {
      if (this.records.get(file.name) !== file.record) { return; }
      const previous = file.record;
      await this.save(file.name, {
        id: previous.id, body: next === undefined ? '' : previous.body,
        at: previous.at, attempts: previous.attempts + 1, next: next ?? 0
      });
    });
  }

  clear(): Promise<void> {
    return this.run(async (): Promise<void> => {
      for (const name of await listDir(this.dir)) {
        if (!RECORD_NAME.test(name) && !name.endsWith('.tmp')) { continue; }
        await removeFile(`${this.dir}/${name}`);
      }
      this.records.clear();
      this.sizes.clear();
    });
  }

  private async save(name: string, record: OutboxReport): Promise<void> {
    const text = JSON.stringify(record);
    await writeTextAsync(`${this.dir}/${name}`, text);
    this.records.set(name, record);
    this.sizes.set(name, text.length);
  }

  private async trim(now: number): Promise<void> {
    const names = Array.from(this.records.keys()).sort();
    let bytes = 0;
    for (const name of names) {
      const record = this.records.get(name);
      if (record === undefined) { continue; }
      if (record.at < now - CRASH_REPORT_AGE_MS) {
        await removeFile(`${this.dir}/${name}`);
        this.records.delete(name);
        this.sizes.delete(name);
      } else {
        bytes += this.sizes.get(name) ?? 0;
      }
    }
    for (const name of names) {
      if (bytes <= MAX_BYTES && this.records.size <= MAX_RECORDS) { break; }
      const record = this.records.get(name);
      if (record === undefined) { continue; }
      const size = this.sizes.get(name) ?? 0;
      if (this.records.size > MAX_RECORDS) {
        await removeFile(`${this.dir}/${name}`);
        this.records.delete(name);
        this.sizes.delete(name);
        bytes -= size;
      } else if (record.body !== '') {
        const receipt: OutboxReport = { id: record.id, body: '', at: record.at, attempts: record.attempts, next: 0 };
        await this.save(name, receipt);
        bytes += (this.sizes.get(name) ?? 0) - size;
      }
    }
  }
}
