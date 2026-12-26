import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { GatewayHttp, GatewayResponse } from './GatewayHttp';
import { GatewayUrl } from './GatewayUrl';
import { DeviceBinding } from './DeviceBinding';
import { Digest } from './Digest';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

export class DownloadState {
  phase: string = 'idle';
  name: string = 'download';
  bytes: number = 0;
  total: number = 0;
  speed: number = 0;
  error: string = '';
  restart: boolean = false;
}
interface DownloadCheckpoint { version: number; address: string; route: string; identity: string; etag: string; state: DownloadState; }
interface DownloadAuth { authenticated?: boolean; sessionSync?: DownloadIdentity; }
interface DownloadIdentity { gatewayId: string; identity: string; }

/** Complete validated chunks are durable; credentials and loopback grants never enter the checkpoint. */
export class AttachmentDownload {
  state: DownloadState = new DownloadState();
  private http: GatewayHttp = new GatewayHttp();
  private directory: string = '';
  private address: string = '';
  private route: string = '';
  private identity: string = '';
  private etag: string = '';
  private generation: number = 0;
  private saving: boolean = false;
  activeTransfer(): boolean { return this.saving || this.state.phase === 'running'; }
  static identityFor(gateway: string, identity: string): Promise<string> {
    return Digest.sha256(new util.TextEncoder().encodeInto(gateway + '\n' + identity));
  }
  belongs(base: string, identity: string): boolean {
    return !!this.route && !!identity && this.address === base && this.identity === identity;
  }
  private changed: (state: DownloadState) => void;
  constructor(changed: (state: DownloadState) => void) { this.changed = changed; }
  static accepts(value: string, base: string): boolean {
    try {
      const path = GatewayUrl.apiPath(value, base);
      if (value.includes('#')) { return false; }
      if (/^\/api\/(?:sessions\/[0-9a-f-]{36}\/(?:files\/[0-9a-f]{64}|workspace\/download)|desktop-sessions\/(?:claude|deepseek|zcode|antigravity)\/workspace\/download)$/.test(path)) { return true; }
      const query = value.includes('?') ? value.slice(value.indexOf('?') + 1) : '';
      if (path === '/api/sessions/diagnostics') { return !query || /^thread=[0-9a-fA-F-]{36}$/.test(query); }
      const flags = query.split('&').filter(part => part.startsWith('download='));
      return flags.length === 1 && flags[0] === 'download=1' &&
        /^\/api\/(?:sessions\/[0-9a-f-]{36}\/(?:uploads\/[0-9a-f-]{36}\/preview|desktop-images\/[a-f0-9]{64})|desktop-sessions\/(?:claude|deepseek|zcode|antigravity)\/(?:uploads\/[0-9a-f-]{36}\/preview|images\/[a-f0-9]{64}))$/.test(path);
    } catch { return false; }
  }
  static filename(value: string): string {
    const raw = /filename\*=UTF-8''([^;]+)/i.exec(value);
    const quoted = /filename="([^"]+)"|filename=([^;]+)/i.exec(value);
    let name = quoted ? (quoted[1] || quoted[2]) : 'download';
    if (raw) { try { name = decodeURIComponent(raw[1]); } catch {} }
    name = name.replace(/\\/g, '/').split('/').pop() || 'download';
    name = name.replace(/[\u0000-\u001f\u007f]/g, '_').trim();
    return !name || name === '.' || name === '..' ? 'download' : name.slice(0, 180);
  }
  private publish(): void { this.changed(this.state); }
  private path(): string { return this.directory + '/attachment.part'; }
  private checkpoint(): void {
    if (!this.directory || !this.route || !this.identity) { return; }
    const record: DownloadCheckpoint = { version: 1, address: this.address, route: this.route, identity: this.identity, etag: this.etag, state: this.state };
    const file = fileIo.openSync(this.directory + '/attachment.json.tmp', fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try { fileIo.writeSync(file.fd, JSON.stringify(record)); } finally { fileIo.closeSync(file); }
    fileIo.renameSync(this.directory + '/attachment.json.tmp', this.directory + '/attachment.json');
  }
  init(context: common.UIAbilityContext): void {
    this.directory = context.filesDir + '/bridge-download';
    try { fileIo.mkdirSync(this.directory); } catch {}
    for (const name of fileIo.listFileSync(this.directory)) { if (/^incoming-[0-9]+$/.test(name)) { try { fileIo.unlinkSync(this.directory + '/' + name); } catch {} } }
    try {
      if (fileIo.statSync(this.directory + '/attachment.json').size > 16384) { throw new Error('记录损坏'); }
      const row = JSON.parse(fileIo.readTextSync(this.directory + '/attachment.json')) as DownloadCheckpoint;
      const base = GatewayUrl.origin(row.address), state = row.state;
      if (row.version !== 1 || base !== row.address || !AttachmentDownload.accepts(base + row.route, base) ||
        !/^[a-f0-9]{64}$/.test(row.identity) || !Number.isSafeInteger(state.bytes) || state.bytes < 0 ||
        !Number.isSafeInteger(state.total) || state.total < state.bytes || state.total > 1073741824 ||
        fileIo.statSync(this.path()).size !== state.bytes || (state.bytes > 0 && state.phase !== 'complete' && !AttachmentDownload.strong(row.etag))) { throw new Error('记录损坏'); }
      this.address = base; this.route = row.route; this.identity = row.identity; this.etag = row.etag;
      this.state = state; this.state.name = AttachmentDownload.filename('attachment; filename="' + state.name.replace(/"/g, '') + '"');
      this.state.phase = state.phase === 'complete' && state.bytes === state.total ? 'complete' : 'paused';
      this.state.speed = 0;
      this.publish();
    } catch { this.cancel(); }
  }
  static strong(etag: string): boolean { return /^"[^"\r\n]{1,256}"$/.test(etag); }
  private static checksum(etag: string): string {
    const match = /^"(?:sha256-)?([0-9a-f]{64})"$/.exec(etag);
    return match ? match[1] : '';
  }
  // Check the entire staging file, including any prefix restored from a
  // previous process. Never promote or export unverified resumed bytes.
  private async verifyFile(path: string, size: number, digest: string, generation: number,
    active: () => boolean): Promise<void> {
    if (!digest) { return; }
    const hash = cryptoFramework.createMd('SHA256');
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    let matched = false;
    try {
      let bytes = 0;
      while (bytes < size && generation === this.generation && active()) {
        const part = new ArrayBuffer(Math.min(size - bytes, 256 * 1024));
        const length = fileIo.readSync(file.fd, part);
        if (length <= 0) { break; }
        await hash.update({ data: new Uint8Array(part, 0, length) });
        bytes += length;
      }
      matched = bytes === size && fileIo.statSync(path).size === size && Digest.hex((await hash.digest()).data) === digest;
    } finally { fileIo.closeSync(file); }
    if (generation !== this.generation || !active()) { throw new Error('下载状态已变化'); }
    if (!matched) {
      this.state.restart = true;
      throw new Error('下载完整性核对失败，请重新下载');
    }
  }
  private static header(response: GatewayResponse, name: string): string {
    const key = Object.keys(response.headers).find(value => value.toLowerCase() === name);
    return key ? String(response.headers[key]) : '';
  }
  pause(): void {
    if (this.state.phase !== 'running') { return; }
    this.generation++; this.http.cancel(); this.state.phase = 'paused'; this.state.speed = 0;
    try { this.checkpoint(); } catch { this.state.error = '无法保存下载进度，请检查存储空间'; }
    this.publish();
  }
  cancel(): void {
    this.generation++; this.http.cancel();
    for (const name of ['attachment.part', 'attachment.json', 'attachment.json.tmp']) {
      if (this.directory) { try { fileIo.unlinkSync(this.directory + '/' + name); } catch {} }
    }
    this.route = ''; this.address = ''; this.identity = ''; this.state = new DownloadState(); this.state.phase = 'cancelled'; this.publish();
  }
  private async authorize(base: string, cookie: string): Promise<string> {
    if (!cookie) { throw new Error('请先登录电脑网关'); }
    const auth = await this.http.json(base, '/api/auth', cookie) as DownloadAuth;
    if (auth.authenticated !== true || DeviceBinding.cookies(base) !== cookie) { throw new Error('请重新登录原电脑后继续'); }
    if (auth.sessionSync) {
      if (!auth.sessionSync.gatewayId || !auth.sessionSync.identity) { throw new Error('无法核对下载身份'); }
      return AttachmentDownload.identityFor(auth.sessionSync.gatewayId, auth.sessionSync.identity);
    }
    return Digest.sha256(new util.TextEncoder().encodeInto(cookie));
  }
  async confirmIdentity(base: string): Promise<string> {
    const cookie = DeviceBinding.cookies(base);
    const identity = await this.authorize(base, cookie);
    if (!cookie || DeviceBinding.cookies(base) !== cookie) { throw new Error('下载身份已变化'); }
    return identity;
  }
  async start(context: common.UIAbilityContext, value: string, base: string, disposition: string, total: number,
    expectedIdentity: string = ''): Promise<void> {
    if (expectedIdentity && !/^[a-f0-9]{64}$/.test(expectedIdentity)) { throw new Error('无法核对下载身份'); }
    if (!this.directory) { this.init(context); }
    if (['running', 'paused', 'complete'].includes(this.state.phase) || !AttachmentDownload.accepts(value, base)) { throw new Error('此下载不属于当前电脑附件'); }
    if (this.saving) { throw new Error('请等待文件保存完成'); }
    if (value.length > 12000) { throw new Error('下载地址过长'); }
    this.cancel(); this.address = GatewayUrl.origin(base); this.route = value.slice(base.length); this.etag = ''; this.identity = expectedIdentity;
    this.state = new DownloadState(); this.state.name = AttachmentDownload.filename(disposition);
    if (expectedIdentity && Number.isSafeInteger(total) && total >= 0) { this.state.total = total; }
    const file = fileIo.openSync(this.path(), fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC); fileIo.closeSync(file);
    await this.resume();
  }
  async resume(restart: boolean = false): Promise<void> {
    if (!this.route || !['idle', 'paused'].includes(this.state.phase) || (this.state.restart && !restart)) { return; }
    const generation = ++this.generation; this.state.phase = 'running'; this.state.error = ''; this.publish();
    const incoming = this.directory + '/incoming-' + generation;
    try {
      const base = GatewayUrl.origin(this.address), cookie = DeviceBinding.cookies(base);
      const identity = await this.authorize(base, cookie);
      if (generation !== this.generation) { return; }
      if (this.identity && this.identity !== identity) { throw new Error('登录身份已变化，请取消后重新下载'); }
      if (DeviceBinding.cookies(base) !== cookie) { throw new Error('登录状态已变化'); }
      this.identity = identity;
      if (restart) {
        const file = fileIo.openSync(this.path(), fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC); fileIo.closeSync(file);
        this.state.bytes = 0; this.state.total = 0; this.state.restart = false; this.etag = '';
        this.checkpoint(); this.publish();
      }
      let sample = Date.now(), previous = this.state.bytes;
      const active = (): boolean => generation === this.generation && DeviceBinding.cookies(base) === cookie;
      while (this.state.bytes === 0 || this.state.bytes < this.state.total) {
        const offset = this.state.bytes;
        if (offset > 0 && !AttachmentDownload.strong(this.etag)) { this.state.restart = true; throw new Error('服务器不支持续传，请重新下载'); }
        if (fileIo.statSync(this.path()).size !== offset) { this.state.restart = true; throw new Error('本地文件已变化，请重新下载'); }
        const headers: Record<string, string> = { 'Range': 'bytes=' + offset + '-' + (offset + 1048575) };
        if (offset) { headers['If-Range'] = this.etag; }
        let received = 0;
        const staged = fileIo.openSync(incoming, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        let response: GatewayResponse;
        try {
          response = await this.http.request(base, this.route, cookie, 1073741824, data => {
            if (generation !== this.generation || DeviceBinding.cookies(base) !== cookie) { throw new Error('下载已暂停'); }
            let offset = 0; while (offset < data.byteLength) {
              const n = fileIo.writeSync(staged.fd, data.slice(offset)); if (n <= 0) { throw new Error('存储空间不足'); } offset += n;
            }
            received += data.byteLength;
          }, undefined, headers);
        } finally { fileIo.closeSync(staged); }
        if (generation !== this.generation) { return; }
        if (DeviceBinding.cookies(base) !== cookie) { throw new Error('登录状态已变化'); }
        if (response.status === 401 || response.status === 403) { throw new Error('请重新登录原电脑后继续'); }
        const etag = AttachmentDownload.header(response, 'etag'), range = AttachmentDownload.header(response, 'content-range');
        if ((response.status === 200 && offset > 0) || (this.etag && etag !== this.etag) ||
          (response.status === 409 && received <= 4096 && fileIo.readTextSync(incoming).includes('download_changed'))) {
          this.state.restart = true; throw new Error('电脑上的文件已变化，请重新下载');
        }
        let total = 0;
        if (response.status === 206) {
          const match = /^bytes ([0-9]+)-([0-9]+)\/([0-9]+)$/.exec(range);
          if (!match || Number(match[1]) !== offset || Number(match[2]) < offset || Number(match[2]) >= offset + 1048576 ||
            Number(match[2]) + 1 > Number(match[3]) || Number(match[2]) - offset + 1 !== received) { throw new Error('服务器续传范围无效'); }
          total = Number(match[3]);
        } else if (response.status === 200 && offset === 0) { total = received; }
        else if (!(response.status === 416 && offset === 0 && range === 'bytes */0' && received === 0)) { throw new Error('下载失败，请稍后继续'); }
        const length = AttachmentDownload.header(response, 'content-length');
        if (this.state.total && this.state.total !== total) {
          this.state.restart = true; throw new Error('电脑上的文件大小已变化，请重新下载');
        }
        if (!Number.isSafeInteger(total) || total > 1073741824 ||
          (length && (!/^[0-9]+$/.test(length) || Number(length) !== received)) ||
          (AttachmentDownload.header(response, 'content-encoding') && AttachmentDownload.header(response, 'content-encoding') !== 'identity')) { throw new Error('附件长度无效'); }
        if (total > received && !AttachmentDownload.strong(etag)) { this.state.restart = true; throw new Error('服务器未提供安全续传标识'); }
        const part = AttachmentDownload.header(response, 'x-chunk-sha256');
        if (part) {
          await this.verifyFile(incoming, received, part, generation, active);
          if (!active()) { throw new Error('下载状态已变化'); }
        }
        // Headers and identity are validated before any byte is appended.
        const file = fileIo.openSync(this.path(), fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.APPEND);
        const source = fileIo.openSync(incoming, fileIo.OpenMode.READ_ONLY);
        try {
          let copied = 0;
          while (copied < received) {
            const bytes = new ArrayBuffer(Math.min(65536, received - copied));
            const count = fileIo.readSync(source.fd, bytes); if (count <= 0) { throw new Error('临时文件不完整'); }
            let written = 0; while (written < count) {
              const n = fileIo.writeSync(file.fd, bytes.slice(written, count)); if (n <= 0) { throw new Error('存储空间不足'); } written += n;
            }
            copied += count;
          }
          fileIo.fsyncSync(file.fd);
        } finally { fileIo.closeSync(file); fileIo.closeSync(source); }
        this.state.bytes += received; this.state.total = total; this.etag = etag;
        const now = Date.now(); this.state.speed = (this.state.bytes - previous) * 1000 / Math.max(1, now - sample);
        sample = now; previous = this.state.bytes;
        if (this.state.bytes < this.state.total) { this.checkpoint(); this.publish(); }
        if (!active()) { throw new Error('下载状态已变化'); }
        if (this.state.bytes === this.state.total) { break; }
      }
      await this.verifyFile(this.path(), this.state.bytes, AttachmentDownload.checksum(this.etag), generation, active);
      if (generation === this.generation && !active()) { throw new Error('登录状态已变化'); }
      if (generation === this.generation) {
        this.state.phase = 'complete'; this.state.speed = 0;
        try { this.checkpoint(); } catch { this.state.error = '进度未能持久保存，请立即保存文件'; }
        this.publish();
      }
    } catch (error) {
      if (generation === this.generation) {
        this.state.phase = 'paused'; this.state.error = (error as Error).message || '下载中断，可继续下载';
        try { this.checkpoint(); } catch {} this.publish();
      }
    } finally { try { fileIo.unlinkSync(incoming); } catch {} }
  }
  async save(context: common.UIAbilityContext, current: () => boolean = () => true): Promise<void> {
    if (this.saving || !current()) { return; }
    if (!this.route || this.state.phase !== 'complete') { throw new Error('下载未完成'); }
    this.saving = true;
    try {
      const generation = this.generation, base = GatewayUrl.origin(this.address), cookie = DeviceBinding.cookies(base);
      const valid = (): boolean => current() && generation === this.generation && DeviceBinding.cookies(base) === cookie &&
        this.state.phase === 'complete' && this.state.bytes === this.state.total && fileIo.statSync(this.path()).size === this.state.bytes;
      if (await this.authorize(base, cookie) !== this.identity || !valid()) { throw new Error('下载状态已变化'); }
      const options = new picker.DocumentSaveOptions(); options.newFileNames = [this.state.name];
      const selected = await new picker.DocumentViewPicker(context).save(options);
      if (selected.length !== 1 || !valid()) { return; }
      if (await this.authorize(base, cookie) !== this.identity || !valid()) { throw new Error('下载状态已变化'); }
      try {
        await this.verifyFile(this.path(), this.state.bytes, AttachmentDownload.checksum(this.etag), generation, valid);
      } catch (error) {
        if (generation === this.generation && this.state.restart) {
          this.state.phase = 'paused'; this.state.error = '下载完整性核对失败，请重新下载';
          try { this.checkpoint(); } catch { /* The invalid file remains unavailable for export. */ }
          this.publish();
        }
        throw error as Error;
      }
      if (!valid()) { return; }
      const target = fileIo.openSync(selected[0], fileIo.OpenMode.READ_WRITE);
      try { await fileIo.copyFile(this.path(), target.fd); } finally { fileIo.closeSync(target); }
      if (generation === this.generation) { this.cancel(); }
    } finally { this.saving = false; }
  }
}
