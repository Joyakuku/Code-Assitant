import { BusinessError, systemDateTime, zlib } from '@kit.BasicServicesKit';
import { PrivateNetwork } from './PrivateNetwork';
import { rcp } from '@kit.RemoteCommunicationKit';
import { util } from '@kit.ArkTS';
import { GatewayUrl } from './GatewayUrl';
import { MobileIdentity } from './MobileIdentity';
import { DeviceBinding } from './DeviceBinding';

export interface GatewayOperation {
  epoch: number;
  id: string;
  mark: (stage: string) => void;
}

// A token belongs to one verified read. Its owner always releases it in finally.
export interface GatewayReadBatch {
  owner?: GatewayHttp;
  finish?: () => void;
  auth?: GatewayAuthGroup;
  member?: GatewayAuthGroup;
  memberScope?: string;
}

// Created by one verified workspace and passed only to passive reads. No
// global result cache, no sharing with initial login or action checks.
export interface GatewayAuthGroup {
  active?: PendingRead;
}

interface PendingRead {
  gzip: boolean;
  path: string;
  scope: string;
  base: string;
  proxy: string;
  route: number;
  revision: number;
  cookie: string;
  worker: GatewayHttp;
  batch: GatewayReadBatch;
  result: Promise<GatewayResponse>;
  observers: number;
}

interface IdleRead {
  batch: GatewayReadBatch;
  route: number;
  revision: number;
  base: string;
  proxy: string;
  cookie: string;
  session: rcp.Session;
}

export interface GatewayResponse {
  status: number;
  headers: rcp.ResponseHeaders;
  data: Uint8Array;
  reason?: string;
}

interface AuthError { code?: string; authStatus?: string; }

// Keep machine-readable decisions out of the visible message. Do not retain
// the response object, URL, cookie or arbitrary text from an unsuccessful read.
class GatewayFailure extends Error {
  readonly reason: string;
  constructor(status: number, reason: string) {
    super('网关请求失败 ' + status);
    this.reason = reason;
  }
}

/** Private native requests never inherit redirects, a page's fetch, or its JS auth claims. */
export class GatewayHttp {
  static readonly UPGRADE: string = '请升级电脑网关后重新连接';
  static failure(response: GatewayResponse): Error {
    return new GatewayFailure(response.status, response.reason || '');
  }
  static reason(error: Error): string { return error instanceof GatewayFailure ? error.reason : ''; }
  private static errorReason(status: number, headers: rcp.ResponseHeaders, data: Uint8Array): string {
    if (!data.length || data.length > 4096) { return ''; }
    try {
      // Accept only the complete, small JSON error. A prefix can look like a
      // valid object, and a compressed length is not a decoded byte count.
      const sizes = Object.keys(headers).filter((key: string) => key.toLowerCase() === 'content-length');
      if (sizes.length > 1 || (sizes.length && String(headers[sizes[0]]) !== String(data.length))) { return ''; }
      const payload = JSON.parse(util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(data)) as AuthError;
      if (payload?.authStatus === 'revoked') { return 'revoked'; }
      if (!payload || payload.authStatus !== undefined) { return ''; }
      if (status === 403 && payload.code === 'session_denied') { return 'session_denied'; }
      if (status === 409 && (payload.code === 'desktop_unavailable' || payload.code === 'background_unavailable' ||
          payload.code === 'sync_cursor_changed')) { return payload.code; }
    } catch { /* Preserve the original status on malformed or incomplete input. */ }
    return '';
  }
  // Only passive projection owners call this. Explicit status and server
  // codes take precedence over any words in a transport error.
  static retryRead(error: Error): boolean {
    const reason = GatewayHttp.reason(error);
    if (reason) { return reason === 'desktop_unavailable' || reason === 'background_unavailable'; }
    if (/ [1-5][0-9]{2}$/.test(error.message)) {
      return / (408|429|5[0-9]{2})$/.test(error.message) && !/ 501$/.test(error.message);
    }
    return GatewayHttp.temporary(error) || /timeout|timed out|connection reset|network (?:error|unavailable)/i.test(error.message);
  }
  static temporary(error: Error): boolean {
    return [1007900005, 1007900006, 1007900007, 1007900028, 1007900052, 1007900055, 1007900056]
      .includes((error as BusinessError).code);
  }
  private static legacyAuth(data: Uint8Array): boolean {
    if (data.length > 1024) { return false; }
    try {
      const payload = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(data)) as AuthError;
      return payload?.code === 'unauthenticated' && payload.authStatus === 'anonymous';
    } catch { return false; }
  }
  static readSample: ((kind: number, ms: number, status: number, bytes: number) => void) | null = null;
  private static level: number = 0;
  private static epoch: number = 0;
  private static samples: string[] = [];
  private static originMs: number = -1;
  private static windows: Map<number, Map<string, number>> = new Map();
  static diagnostics(level: number): void {
    GatewayHttp.epoch++;
    GatewayHttp.level = level === 2 || level === 1 ? level : 0;
    GatewayHttp.samples = [];
    GatewayHttp.windows.clear();
    GatewayHttp.originMs = -1;
    if (GatewayHttp.level === 2) {
      try { GatewayHttp.originMs = GatewayHttp.now(); } catch { /* Request results remain independent. */ }
    }
  }
  static report(): string {
    const label = ['已关闭', '轻量', '详细'][GatewayHttp.level];
    return '网络诊断 · ' + label + (GatewayHttp.samples.length ? '\n' + GatewayHttp.samples.join('\n') : '');
  }
  static diagnosticLevel(): number { return GatewayHttp.level; }
  // Export only coarse network counters, never diagnostic IDs, paths,
  // connection timestamps, server headers or request correlation fields.
  static summary(): string {
    const rows: string[] = [];
    for (const sample of GatewayHttp.samples) {
      const fields = /^(GET|POST) (recent|body|older|range|process|watch|auth|sessions|list|side-chat|delivery|send|message-management|updates|upload|download|preview|draft-upload|reply-request|interrupt-turn|asset|other) ([0-9]{1,3}) ([0-9]{1,16}) B ([0-9]{1,10}) ms(?: |$)/.exec(sample);
      if (fields) { rows.push(fields.slice(1, 5).join(' ') + ' B ' + fields[5] + ' ms'); }
    }
    return rows.slice(-12).join('\n');
  }
  private static now(): number { return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP); }
  private static category(path: string): string {
    const route = path.split('?')[0].split('/').pop() || '';
    const mode = /[?&]mode=(recent|body|older|range|process|watch)(&|$)/.exec(path);
    return route === 'sync' && mode ? mode[1] :
      ['auth', 'sessions', 'list', 'side-chat', 'delivery', 'send', 'message-management', 'updates',
        'upload', 'download', 'preview', 'draft-upload', 'reply-request', 'interrupt-turn'].includes(route) ? route :
      /\/(desktop-images|files)\//.test(path) ? 'asset' : 'other';
  }
  // Count callback bytes while a request is still live. Retain bounded
  // one-second bins, never the URL, response buffer or a user's object id.
  private static received(epoch: number, key: string, bytes: number): void {
    if (epoch !== GatewayHttp.epoch || GatewayHttp.originMs < 0 || !bytes) { return; }
    try {
      const index = Math.floor((GatewayHttp.now() - GatewayHttp.originMs) / 1000);
      if (!Number.isSafeInteger(index) || index < 0) { return; }
      let bin = GatewayHttp.windows.get(index);
      if (!bin) {
        for (const n of GatewayHttp.windows.keys()) {
          if (n < index - 30) { GatewayHttp.windows.delete(n); }
        }
        bin = new Map<string, number>();
        GatewayHttp.windows.set(index, bin);
      }
      const field = bin.size >= 8 && !bin.has(key) ? 'overflow' : key;
      bin.set(field, (bin.get(field) || 0) + bytes);
    } catch { /* Missing counters cannot change the response. */ }
  }
  static traffic(): string {
    if (GatewayHttp.level !== 2 || GatewayHttp.originMs < 0) { return ''; }
    try {
      const end = Math.floor((GatewayHttp.now() - GatewayHttp.originMs) / 1000);
      if (!Number.isSafeInteger(end) || end < 1) { return ''; }
      const lines: string[] = ['RX1 ' + Math.min(end, 30)];
      for (let i = Math.max(0, end - 30); i < end; i++) {
        let line = 'RX ' + (GatewayHttp.originMs + i * 1000);
        const bin = GatewayHttp.windows.get(i);
        if (bin) { bin.forEach((size: number, key: string) => { line += ' ' + key + '=' + size; }); }
        lines.push(line);
      }
      return lines.join('\n');
    } catch { return ''; }
  }
  private record(epoch: number, id: string, start: number, path: string, post: boolean,
    status: number, bytes: number, server: string, phases: string): void {
    if (!start || epoch !== GatewayHttp.epoch || !GatewayHttp.level) { return; }
    const category = GatewayHttp.category(path);
    const elapsed = Math.max(0, GatewayHttp.now() - start);
    let line = (post ? 'POST ' : 'GET ') + category + ' ' + status + ' ' + bytes + ' B ' + elapsed + ' ms';
    if (id) {
      line += ' id=' + id + ' at=' + start + phases;
      if (server.startsWith(id + ',') && /^[0-9a-f]{16}(,[0-9]{1,16}){5}$/.test(server)) {
        const fields = server.split(',');
        const a = Number(fields[1]), b = Number(fields[2]), c = Number(fields[3]);
        if (Number.isSafeInteger(c) && a <= b && b <= c && c - a <= (elapsed + 2) * 1000) {
          line += ' gw_us=' + a + ',' + (b - a) + ',' + (c - b) + ' B=' + fields[4] + ',' + fields[5];
        }
      }
    }
    GatewayHttp.append(line);
  }
  private static append(line: string): void {
    GatewayHttp.samples.push(line);
    if (GatewayHttp.samples.length > 96) { GatewayHttp.samples.shift(); }
  }
  // One token per interaction, passed explicitly across awaits. Never use
  // a global "current operation" shared by the root and side composers.
  static begin(kind: string): GatewayOperation | undefined {
    if (GatewayHttp.level !== 2 || !['main', 'side', 'check', 'open', 'stream'].includes(kind)) { return undefined; }
    try {
      const epoch = GatewayHttp.epoch, id = util.generateRandomUUID().replace(/-/g, '').slice(0, 16);
      if (!/^[a-f0-9]{16}$/.test(id)) { return undefined; }
      const mark = (stage: string): void => {
        if (epoch !== GatewayHttp.epoch || !['begin', 'feedback', 'saved', 'verify', 'verified', 'claimed',
          'dispatch', 'receipt', 'settled', 'unknown', 'blocked', 'waiting', 'review', 'confirmed', 'submitted',
          'preview', 'ready', 'closed', 'textHit', 'subscribeStart', 'firstBytes'].includes(stage)) { return; }
        try { GatewayHttp.append('OP ' + kind + ' ' + stage + ' op=' + id + ' at=' + GatewayHttp.now()); }
        catch { /* Timing cannot change a draft or abort a network operation. */ }
      };
      mark('begin');
      return { epoch: epoch, id: id, mark: mark };
    } catch { return undefined; }
  }
  private sessions: Set<rcp.Session> = new Set();
  private readWaiters: Set<() => void> = new Set();
  private idle: IdleRead | null = null;
  private timeout: number;
  private generation: number = 0;
  private compressReads: boolean = true;
  constructor(timeout: number = 45000, compressReads: boolean = true) {
    this.timeout = timeout; this.compressReads = compressReads;
  }

  private close(session: rcp.Session): void { if (this.sessions.delete(session)) { session.close(); } }
  cancel(): void {
    this.generation++;
    for (const stop of this.readWaiters) { stop(); }
    this.idle = null;
    for (const session of this.sessions) { this.close(session); }
  }
  private take(batch: GatewayReadBatch, base: string, proxy: string, cookie: string): rcp.Session | undefined {
    const idle = this.idle;
    if (!idle || idle.batch !== batch) { return undefined; }
    this.idle = null;
    batch.owner = undefined;
    if (idle.base === base && idle.proxy === proxy && idle.cookie === cookie &&
        idle.route === PrivateNetwork.revision && idle.revision === DeviceBinding.revision) {
      // The recipient assumes cancellation ownership synchronously, before fetch.
      return this.sessions.delete(idle.session) ? idle.session : undefined;
    }
    this.close(idle.session);
    return undefined;
  }
  private park(batch: GatewayReadBatch, base: string, proxy: string, cookie: string, session: rcp.Session): void {
    if (batch.owner && batch.owner !== this) { batch.finish?.(); }
    if (this.idle) { this.close(this.idle.session); }
    batch.owner = this;
    this.idle = { batch: batch, base: base, proxy: proxy, cookie: cookie, session: session,
      route: PrivateNetwork.revision, revision: DeviceBinding.revision };
    batch.finish = (): void => {
      if (batch.owner === this) { batch.owner = undefined; }
      if (this.idle?.batch === batch) {
        const client = this.idle.session;
        this.idle = null;
        this.close(client);
      }
    };
  }

  // Only requests still in flight can be joined. Each subscriber verifies
  // membership, identity and view ownership against its own snapshot.
  private async readOnce(base: string, path: string, cookie: string, limit: number, operation: GatewayOperation | undefined,
    reads: GatewayReadBatch, group: GatewayAuthGroup, gzip: boolean): Promise<GatewayResponse> {
    const proxy = PrivateNetwork.endpoint(base), route = PrivateNetwork.revision, revision = DeviceBinding.revision;
    const active = group.active, scope = path === '/api/auth' ? '' : reads.memberScope || '';
    if (!active || active.gzip !== gzip || active.path !== path || active.scope !== scope ||
        active.base !== base || active.proxy !== proxy || active.route !== route ||
        active.revision !== revision || active.cookie !== cookie) {
      const worker = new GatewayHttp(this.timeout), batch: GatewayReadBatch = {};
      const inherited = reads.owner?.take(reads, base, proxy, cookie);
      if (inherited) {
        worker.sessions.add(inherited);
        worker.park(batch, base, proxy, cookie, inherited);
      }
      const result = worker.request(base, path, cookie, limit, undefined, undefined, {}, operation, batch, gzip);
      group.active = { gzip, path, scope, base, proxy, route, revision, cookie, worker, batch, result, observers: 0 };
    }
    const pending = group.active;
    if (!pending) { throw new Error('连接已切换'); }
    pending.observers++;
    let rejectWait: (error: Error) => void = () => {};
    const cancelled = new Promise<GatewayResponse>((_resolve, reject) => { rejectWait = reject; });
    const release = (): void => {
      if (!this.readWaiters.delete(stop)) { return; }
      if (--pending.observers === 0) {
        if (group.active === pending) { group.active = undefined; }
        pending.worker.cancel();
      }
    };
    const stop = (): void => { release(); rejectWait(new Error('已取消')); };
    this.readWaiters.add(stop);
    try {
      const response = await Promise.race([pending.result, cancelled]);
      if (!this.readWaiters.has(stop) || route !== PrivateNetwork.revision || revision !== DeviceBinding.revision ||
          proxy !== PrivateNetwork.endpoint(base)) { throw new Error('连接已切换'); }
      // At most one still-active reader inherits the verified connection.
      // Each caller decodes its own response and independently checks scope.
      const session = pending.worker.take(pending.batch, base, proxy, cookie);
      if (session) { this.sessions.add(session); this.park(reads, base, proxy, cookie, session); }
      return response;
    } finally { release(); }
  }

  private projectBlock(path: string, size: number): boolean {
    const prefix = /^\/api\/(?:sessions\/[a-f0-9-]{36}\/workspace\/upload\?host=[^&#?]+|desktop-sessions\/(?:claude|deepseek|zcode|antigravity)\/workspace\/upload\?sessionId=[^&#?]+(?:&entry=[^&#?]+)?)&path=[^&#?]+&uploadId=[a-f0-9-]{36}&uploadAction=(start|append|finish|cancel)&total=(\d{1,13})&offset=(\d{1,13})&digest=[a-f0-9]{64}$/;
    const match = prefix.exec(path);
    if (!match || /[\r\n]/.test(path)) { return false; }
    const total = Number(match[2]), offset = Number(match[3]);
    if (total > 1099511627776 || offset > total) { return false; }
    if (match[1] === 'append') {
      return offset % 1048576 === 0 && size > 0 && size === Math.min(1048576, total - offset);
    }
    return size === 0 && offset === (match[1] === 'finish' ? total : 0);
  }

  async request(base: string, path: string, cookie: string, limit: number,
    consume?: (data: ArrayBuffer) => void, body?: string | ArrayBuffer, extra: Record<string, string> = {},
    operation?: GatewayOperation, reads?: GatewayReadBatch, gzip: boolean = false,
    remaining?: number): Promise<GatewayResponse> {
    if (GatewayUrl.origin(base) !== base || !path.startsWith('/api/') || /^\/api\/v\d+(?:[/?]|$)/.test(path) ||
      /[%\\]|(?:^|\/)\.{1,2}(?:\/|$)/.test(path.split('?')[0]) || /[\r\n#]/.test(path) || /[\r\n]/.test(cookie)) {
      throw new Error('无效网关请求');
    }
    const binary = body !== undefined && typeof body !== 'string';
    if (binary) {
      const draft = (/^\/api\/sketch-upload\?grant=[a-f0-9-]{36}&account=[a-f0-9]{64}&submission=[a-f0-9-]{36}&client=(codex|deepseek)&sid=[^&#?]+&host=[^&#?]+$/.test(path) ||
        /^\/api\/sessions\/[a-f0-9-]{36}\/draft-upload\?/.test(path) ||
        /^\/api\/desktop-sessions\/deepseek\/uploads\?sessionId=[^&#?]+&webVersion=[a-f0-9]{24}&account=[a-f0-9]{64}&id=[a-f0-9-]{36}&name=[^&#?]+$/.test(path)) &&
        body.byteLength >= 1 && body.byteLength <= 20971520;
      if (!extra['X-CSRF-Token'] || (!draft && !this.projectBlock(path, body.byteLength))) {
        throw new Error('请核对附件请求');
      }
    }
    const sample = !consume && body === undefined ? GatewayHttp.readSample : null;
    const sampleKind = sample ? ['auth', 'sessions', 'recent', 'process', 'body', 'watch', 'older', 'range'].indexOf(GatewayHttp.category(path)) : -1;
    const epoch = GatewayHttp.epoch, detail = GatewayHttp.level === 2;
    let id = '', start = 0, status = 0, server = '', phases = '';
    if (GatewayHttp.level || sampleKind >= 0) {
      try {
        start = GatewayHttp.now();
        if (detail) { id = util.generateRandomUUID().replace(/-/g, '').slice(0, 16); }
      } catch { start = 0; }
    }
    const receiveKey = detail && /^[a-f0-9]{16}$/.test(id) ? GatewayHttp.category(path) + ':' + id : '';
    const correlation = id && operation && operation.epoch === epoch && /^[a-f0-9]{16}$/.test(operation.id) ?
      ' op=' + operation.id : '';
    const chunks: Uint8Array[] = []; let bytes = 0, overflow = false, failed = false;
    let client: rcp.Session | undefined = undefined;
    const proxy = PrivateNetwork.endpoint(base);
    // Conditional previews still use the caller's credential and origin.
    // The exact route, validator format and header values are checked below.
    const fields = Object.keys(extra);
    const previewRead = fields.length > 0 && fields.every((key: string) =>
      key === 'If-None-Match' || key === 'X-Bridge-Preview');
    const batch = body === undefined && !consume && cookie && (!fields.length || previewRead) ? reads : undefined;
    const route = PrivateNetwork.revision, revision = batch ? DeviceBinding.revision : -1;
    // RCP hands us stream bytes before the final HTTP status. Save only the
    // first bounded JSON envelope and discard it once it is clearly an SSE.
    let streamError: Uint8Array | null = consume && path === '/api/updates' ? new Uint8Array(4096) : null;
    let receiving = true, reusable = false;
    const config: rcp.Configuration = {
      proxy: { url: proxy, createTunnel: 'always' },
      transfer: { autoRedirect: false, timeout: { connectMs: Math.min(15000, this.timeout), transferMs: this.timeout } },
      tracing: { collectTimeInfo: detail, httpEventsHandler: { onDataReceive: (data: ArrayBuffer): number => {
        if (!receiving) { return 0; }
        if (correlation && !bytes && data.byteLength && consume) { operation?.mark('firstBytes'); }
        if (receiveKey) { GatewayHttp.received(epoch, receiveKey, data.byteLength); }
        bytes += data.byteLength;
        if (bytes > limit) { overflow = true; if (client) { this.close(client); } return 0; }
        if (streamError && data.byteLength) {
          const part = new Uint8Array(data);
          if (bytes > streamError.length || (bytes === part.length && part[0] !== 123)) { streamError = null; }
          else { streamError.set(part, bytes - part.length); }
        }
        try { if (consume) { consume(data); } else { chunks.push(new Uint8Array(data)); } }
        catch { failed = true; if (client) { this.close(client); } return 0; }
        return data.byteLength;
      } } }
    };
    // Only a completed GET can lend its connection. Each fetch owns its
    // callbacks, limit, counters and full proxy/redirect configuration.
    if (batch) { client = batch.owner?.take(batch, base, proxy, cookie); }
    if (!client) { client = rcp.createSession({ requestConfiguration: config }); }
    const session = client; this.sessions.add(session);
    // A continuation can have less time left than one native RCP timeout.
    // Close only this GET, never its sibling reader, the node or a writer.
    let expiry = -1;
    try {
      const headers: Record<string, string> = {
        'Origin': GatewayUrl.httpOrigin(base), 'User-Agent': MobileIdentity.userAgent(),
        'Content-Type': binary ? 'application/octet-stream' : 'application/json', 'Cache-Control': 'no-store', 'Accept-Encoding': gzip && body === undefined && !consume && !fields.length ? 'gzip' : 'identity'
      };
      headers['Cookie'] = cookie;
      if (id) { headers['X-Bridge-Sample'] = id; }
      for (const key of Object.keys(extra)) {
        const artifact = body === undefined && !consume && ['revalidate', 'thumbnail'].includes(extra['X-Bridge-Preview']) &&
          /^\/api\/sessions\/[a-f0-9-]{36}\/files\/[a-f0-9]{64}\?/.test(path) &&
          (key === 'X-Bridge-Preview' || (key === 'If-None-Match' && /^"sha256-[a-f0-9]{64}"$/.test(extra[key])));
        const preview = key === 'If-None-Match' && body === undefined && !consume &&
          /^"[a-f0-9]{64}"$/.test(extra[key]) &&
          (/^\/api\/sessions\/[a-f0-9-]{36}\/(?:desktop-images\/[a-f0-9]{64}|uploads\/[a-f0-9-]{36}\/preview)\?/.test(path) ||
          /^\/api\/desktop-sessions\/deepseek\/images\/[a-f0-9]{64}\?sessionId=[^&#?]+$/.test(path));
        if ((!artifact && !preview && !['Range', 'If-Range', 'X-CSRF-Token'].includes(key)) || /[\r\n]/.test(extra[key])) { throw new Error('无效请求头'); }
        headers[key] = extra[key];
      }
      // Keep capability checks and local attachment links on logical paths.
      // Only the final transport owns the protocol prefix, including SSE.
      const url = base + '/api/v2/' + path.slice('/api/'.length);
      const request = new rcp.Request(url, body === undefined ? 'GET' : 'POST', headers);
      if (batch) { request.configuration = config; }
      if (body !== undefined) { request.content = body; }
      const responseTask = session.fetch(request).catch((error: Error) => {
        if (overflow) { throw new Error('网关响应超过限制'); }
        throw error;
      });
      let response: rcp.Response;
      if (remaining !== undefined && batch && body === undefined && !consume) {
        const limitMs = remaining;
        const deadline = new Promise<rcp.Response>((_resolve, reject) => {
          expiry = setTimeout(() => {
            receiving = false;
            reject(new Error('历史仍在准备'));
            this.close(session);
          }, limitMs);
        });
        response = await Promise.race([responseTask, deadline]);
      } else { response = await responseTask; }
      if (overflow) { throw new Error('网关响应超过限制'); }
      if (failed) { throw new Error('无法安全接收网关响应'); }
      // Fail closed even if the platform ever ignores the redirect option.
      if (response.effectiveUrl && response.effectiveUrl.toString() !== url) {
        throw new Error('网关地址发生跳转');
      }
      status = response.statusCode;
      if (path === '/api/auth' && (status === 404 || status === 426)) { throw new Error(GatewayHttp.UPGRADE); }
      if (id) {
        try {
          for (const key of Object.keys(response.headers)) {
            if (key.toLowerCase() === 'x-bridge-sample') { server = String(response.headers[key]); }
            if (key.toLowerCase() === 'x-bridge-connection') {
              const value = String(response.headers[key]);
              if (/^[a-f0-9]{16},[1-9][0-9]{0,8}$/.test(value)) { phases += ' conn=' + value; }
            }
          }
          const info = response.timeInfo;
          if (info) {
            phases += ' rcp_ms=' + [info.nameLookupTimeMs, info.connectTimeMs, info.tlsHandshakeTimeMs,
              info.startTransferTimeMs, info.totalTimeMs].map((n: number) => Number.isFinite(n) ? Math.round(n) : -1).join(',');
          }
        } catch { /* Diagnostics cannot change a delivery result. */ }
      }
      const joined = new Uint8Array(consume ? 0 : bytes); let offset = 0;
      if (!consume) { for (const part of chunks) { joined.set(part, offset); offset += part.length; } }
      // An old gateway treats the v2 auth path as a protected business
      // route. This exact response is not a revocation of the saved account.
      if (path === '/api/auth' && !cookie && body === undefined && status === 401 && GatewayHttp.legacyAuth(joined)) {
        throw new Error(GatewayHttp.UPGRADE);
      }
      reusable = (status === 200 || (previewRead && status === 304 && bytes === 0 &&
        !!extra['If-None-Match'])) && this.sessions.has(session);
      const responseBody: GatewayResponse = { status: status, headers: response.headers, data: joined };
      if (status >= 400) {
        responseBody.reason = GatewayHttp.errorReason(status, response.headers, streamError ? streamError.slice(0, bytes) : joined);
      }
      return responseBody;
    } finally {
      if (expiry !== -1) { clearTimeout(expiry); }
      receiving = false;
      if (batch && reusable && route === PrivateNetwork.revision && revision === DeviceBinding.revision) {
        this.park(batch, base, proxy, cookie, session);
      }
      else { this.close(session); }
      if (start && sampleKind >= 0 && sample && sample === GatewayHttp.readSample) {
        try { sample(sampleKind, GatewayHttp.now() - start, status, bytes); } catch { /* Debug only. */ }
      }
      if (start && GatewayHttp.level) {
        try { this.record(epoch, id, start, path, body !== undefined, status, bytes, server, correlation + phases); }
        catch { /* A missing timing never retries a write. */ }
      }
    }
  }

  async json(base: string, path: string, cookie: string, body?: string, extra: Record<string, string> = {},
    operation?: GatewayOperation, reads?: GatewayReadBatch, remaining?: number): Promise<Object> {
    const started = remaining === undefined ? 0 : Date.now();
    const limit = 2 * 1024 * 1024, generation = this.generation;
    const gzip = this.compressReads && body === undefined && !Object.keys(extra).length &&
      /^\/api\/(?:sessions(?:\?|\/[a-f0-9-]{36}\/sync\?)|desktop-sessions\/[a-z]+\/(?:list|sync)\?)/.test(path);
    const passive = !!cookie && body === undefined && !Object.keys(extra).length;
    // Treat delayed refusals and successes alike. A retired batch cannot
    // alter its successor's login or retry decoding over a different route.
    const scoped = passive && !!reads;
    const route = scoped ? PrivateNetwork.revision : 0, login = scoped ? DeviceBinding.revision : 0;
    const active = (): boolean => generation === this.generation &&
      (!scoped || (route === PrivateNetwork.revision && login === DeviceBinding.revision));
    const group = path === '/api/auth' ? reads?.auth :
      (reads?.memberScope && path.startsWith('/api/sessions?scope=host&') && /&member=[a-f0-9-]{36}$/.test(path) ? reads.member : undefined);
    let response = passive && reads && group ?
      await this.readOnce(base, path, cookie, limit, operation, reads, group, gzip) :
      await this.request(base, path, cookie, limit, undefined, body, extra, operation, reads, gzip, remaining);
    if (!active()) { throw new Error('已取消'); }
    if (response.status !== 200) { throw GatewayHttp.failure(response); }
    if (path === '/api/auth' && cookie && response.headers) {
      // A passwordless server can create a replacement session. Only the
      // explicit connection flow can install, persist and read it back.
      const keys = Object.keys(response.headers).filter((key: string) => key.toLowerCase() === 'set-cookie');
      if (keys.length) {
        const raw = String(response.headers[keys[0]]), name = raw.split('=')[0];
        const issued = DeviceBinding.issued(raw, name);
        if (keys.length !== 1 || !issued || DeviceBinding.credential(cookie, name)?.token !== issued.token) {
          throw new Error('网关请求失败 401');
        }
      }
    }
    let bytes = response.data;
    // Some RCP versions already return decoded bytes to onDataReceive.
    // For raw gzip never trust the advertised size as an allocation bound.
    if (gzip && bytes[0] === 31 && bytes[1] === 139) {
      const encoding = Object.keys(response.headers).find((key: string) => key.toLowerCase() === 'content-encoding');
      if (!encoding || String(response.headers[encoding]).toLowerCase() !== 'gzip' || bytes.length < 18) {
        throw new Error('无效压缩响应');
      }
      const size = new DataView(bytes.buffer).getUint32(bytes.length - 4, true);
      if (size > limit) { throw new Error('网关响应超过限制'); }
      const decoded = await this.inflateJson(bytes, size);
      if (!active()) { throw new Error('已取消'); }
      if (decoded) { bytes = decoded; }
      else {
        // Only a missing decoder may downgrade a safe GET. A malformed
        // stream, transport failure or denial never causes a retry.
        this.compressReads = false;
        const elapsed = Date.now() - started;
        if (remaining !== undefined && (elapsed < 0 || elapsed >= remaining)) { throw new Error('历史仍在准备'); }
        response = await this.request(base, path, cookie, limit, undefined, undefined, {}, operation, reads, false,
          remaining === undefined ? undefined : remaining - elapsed);
        if (!active()) { throw new Error('已取消'); }
        if (response.status !== 200) { throw GatewayHttp.failure(response); }
        bytes = response.data;
      }
    }
    if (bytes.length > limit) { throw new Error('网关响应已失效'); }
    return JSON.parse(util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(bytes)) as Object;
  }

  private async inflateJson(bytes: Uint8Array, size: number): Promise<Uint8Array | null> {
    let zip: zlib.Zip;
    const output = new ArrayBuffer(size + 1);
    const stream: zlib.ZStream = { nextIn: bytes.buffer, availableIn: bytes.length, nextOut: output, availableOut: size + 1 };
    try {
      zip = await zlib.createZip();
      if (await zip.inflateInit2(stream, 31) !== zlib.ReturnStatus.OK) { return null; }
    } catch { return null; }
    try {
      if (await zip.inflate(stream, zlib.CompressFlushMode.FINISH) !== zlib.ReturnStatus.STREAM_END ||
          stream.totalOut !== size || stream.totalIn !== bytes.length) { throw new Error('无效压缩响应'); }
      return new Uint8Array(output, 0, size);
    } finally { await zip.inflateEnd(stream); }
  }
}
