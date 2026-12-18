import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { Digest } from './Digest';
import { GatewayHttp } from './GatewayHttp';
import { ArchiveObject } from './OfflineArchive';
import { OnlineReader, ProjectAccess, ReaderSnapshot, SessionTarget } from './OnlineReader';
import { projectDestination } from './ProjectTools';

const chunkSize = 1048576;
const emptyHash = '0'.repeat(64);

export class ProjectFile {
  uri: string;
  name: string;
  size: number;
  private stamp: fileIo.Stat;
  constructor(uri: string, stat: fileIo.Stat) {
    if (!stat.isFile() || !Number.isSafeInteger(stat.size) || stat.size < 0) { throw new Error('请选择普通文件'); }
    this.uri = uri; this.name = decodeURIComponent(uri.slice(uri.lastIndexOf('/') + 1));
    this.size = stat.size; this.stamp = stat;
  }
  matches(stat: fileIo.Stat): boolean {
    return stat.isFile() && this.size === stat.size && this.stamp.ino === stat.ino &&
      this.stamp.mtime === stat.mtime && this.stamp.ctime === stat.ctime &&
      this.stamp.mtimeNs === stat.mtimeNs && this.stamp.ctimeNs === stat.ctimeNs;
  }
  static async inspect(uri: string): Promise<ProjectFile> {
    const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
    try { return new ProjectFile(uri, await fileIo.stat(file.fd)); }
    finally { await fileIo.close(file); }
  }
}

// One instance owns one explicit attempt. Only finish can publish a file.
// A lost finish receipt must never cause an automatic second finish.
export class ProjectUpload {
  private reader: OnlineReader;
  private proof: ReaderSnapshot;
  private visible: () => boolean;
  private http: GatewayHttp = new GatewayHttp(120000);
  private stopped: boolean = false;
  private used: boolean = false;
  private expected: string = '';
  private destination: string = '';
  private total: number = 0;
  publishing: boolean = false;
  unknown: boolean = false;
  constructor(reader: OnlineReader, proof: ReaderSnapshot, visible: () => boolean) {
    this.reader = reader; this.proof = proof; this.visible = visible;
  }
  cancel(): void {
    this.stopped = true;
    if (this.publishing) { this.unknown = true; }
    // Keep the original grant valid solely for best-effort removal of its staging file.
    this.http.cancel();
  }
  private check(): void {
    if (this.stopped || !this.visible()) { throw new Error('已中断'); }
  }
  async send(file: ProjectFile, directory: string, name: string, progress: (percent: number) => void): Promise<boolean> {
    this.check();
    if (this.used) { throw new Error('请重新核对上传结果'); }
    this.used = true;
    const path = projectDestination(directory, name);
    const url = new SessionTarget(this.proof.verifiedSession).projectUpload() + '&path=' + encodeURIComponent(path) +
      '&uploadId=' + util.generateRandomUUID().toLowerCase();
    const request = (action: string, offset: number, hash: string): string =>
      url + '&uploadAction=' + action + '&total=' + file.size + '&offset=' + offset + '&digest=' + hash;
    let access = await this.reader.projectAccess(this.proof);
    this.check();
    if (file.size > access.limit * chunkSize) { throw new Error('文件超过上传大小设置'); }
    let started = false, complete = false;
    const send = async (action: string, offset: number, hash: string, data: ArrayBuffer): Promise<ArchiveObject> => {
      if (!await access.valid()) { throw new Error('项目已变化'); }
      this.check();
      if (action === 'start') { started = true; }
      if (action === 'finish') { this.publishing = true; }
      const response = await this.http.request(access.base, request(action, offset, hash), access.cookie,
        32768, undefined, data, { 'X-CSRF-Token': access.csrf });
      this.check();
      if (!access.current()) { throw new Error('项目已变化'); }
      const result = JSON.parse(util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(response.data)) as ArchiveObject;
      if (response.status === 400 && result['error'] === '同名文件已存在，请修改上传文件名') {
        this.publishing = false;
        throw new Error('同名文件已存在，请修改上传文件名');
      }
      if (response.status !== 200 || result['name'] !== name || result['path'] !== path ||
          result['size'] !== file.size || result['offset'] !== offset + data.byteLength) {
        throw new Error('未能核对上传回执');
      }
      return result;
    };
    const source = await fileIo.open(file.uri, fileIo.OpenMode.READ_ONLY);
    try {
      const unchanged = async (): Promise<void> => {
        if (!file.matches(await fileIo.stat(source.fd))) { throw new Error('本机文件已变化，请重新选择'); }
        this.check();
      };
      await unchanged();
      await send('start', 0, emptyHash, new ArrayBuffer(0));
      const whole = cryptoFramework.createMd('SHA256');
      let chain = new Uint8Array(32), last = 0;
      for (let offset = 0; offset < file.size; offset += chunkSize) {
        this.check();
        const data = new ArrayBuffer(Math.min(chunkSize, file.size - offset));
        if (await fileIo.read(source.fd, data) !== data.byteLength) {
          throw new Error('本机文件已变化，请重新选择');
        }
        this.check();
        const block = cryptoFramework.createMd('SHA256'), bytes = new Uint8Array(data);
        await whole.update({ data: bytes });
        await block.update({ data: bytes });
        const digest = (await block.digest()).data;
        const pair = new Uint8Array(64);
        pair.set(chain); pair.set(digest, 32);
        const next = cryptoFramework.createMd('SHA256');
        await next.update({ data: pair });
        chain = (await next.digest()).data;
        await send('append', offset, Digest.hex(digest), data);
        const percent = Math.min(99, Math.floor((offset + data.byteLength) * 100 / file.size));
        if (percent !== last) { last = percent; progress(percent); }
      }
      this.check();
      const sha = Digest.hex((await whole.digest()).data);
      this.check();
      const fresh = await this.reader.projectAccess(this.proof);
      if (!access.current() || fresh.base !== access.base || fresh.cookie !== access.cookie ||
          file.size > fresh.limit * chunkSize) { throw new Error('上传目标或限额已变化'); }
      access = fresh;
      await unchanged();
      this.destination = path; this.expected = sha; this.total = file.size;
      progress(100);
      const result = await send('finish', file.size, Digest.hex(chain), new ArrayBuffer(0));
      if (result['sha256'] !== sha || (result['existing'] !== undefined && typeof result['existing'] !== 'boolean') ||
          !await access.valid()) { throw new Error('未能核对保存结果'); }
      this.check();
      complete = true;
      return result['existing'] === true;
    } finally {
      if (!complete && this.publishing) { this.unknown = true; }
      this.publishing = false;
      await fileIo.close(source).catch(() => {});
      if (started && !complete && !this.unknown) {
        this.discard(access, request('cancel', 0, emptyHash)).catch(() => {});
      }
    }
  }
  // Range metadata carries the digest of the whole file. Only report that the
  // current content matches, never infer who created the destination.
  async verify(): Promise<boolean> {
    this.check();
    if (!this.unknown || !this.expected || !this.destination) { return false; }
    const access = await this.reader.projectAccess(this.proof);
    this.check();
    if (!access.current() || this.total > access.limit * chunkSize) { return false; }
    const url = new SessionTarget(this.proof.verifiedSession).projectReceipt(this.destination);
    const response = await this.http.request(access.base, url, access.cookie, 1, undefined, undefined,
      this.total ? { 'Range': 'bytes=0-0' } : {});
    this.check();
    const header = (name: string): string => {
      const keys = Object.keys(response.headers).filter((key: string) => key.toLowerCase() === name);
      return keys.length === 1 ? String(response.headers[keys[0]]) : '';
    };
    const range = this.total ? response.status === 206 && response.data.length === 1 &&
      header('content-range') === 'bytes 0-0/' + this.total : response.status === 200 && response.data.length === 0;
    return range && header('etag') === '"sha256-' + this.expected + '"' && await access.valid() && !this.stopped && this.visible();
  }
  private async discard(access: ProjectAccess, path: string): Promise<void> {
    if (!await access.valid()) { return; }
    await new GatewayHttp(3000).request(access.base, path, access.cookie, 32768, undefined,
      new ArrayBuffer(0), { 'X-CSRF-Token': access.csrf });
  }
}
