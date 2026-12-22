import native from 'libbridge_cloud.so';
import huks from '@ohos.security.huks';
import { util } from '@kit.ArkTS';
import { display } from '@kit.ArkUI';
import { DeviceAuthentication } from './DeviceAuthentication';
import { GatewayHttp } from './GatewayHttp';
import { MobileIdentity } from './MobileIdentity';
import { ArchiveObject } from './OfflineArchive';
import { PrivateNetwork } from './PrivateNetwork';

export interface StreamApp { app: string; name: string; available: boolean; registered: boolean; pin: string; icon?: string; reason?: string; }
export interface WindowChoice { title: string; window: string; }
const alias = 'bridge.window.view.v1';
const b64 = new util.Base64Helper();
const encoder = new util.TextEncoder();
const signing: huks.HuksParam[] = [
  { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ECC },
  { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_ECC_KEY_SIZE_256 },
  { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256 },
  { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN }
];
async function publicKey(): Promise<Uint8Array> {
  if (!await huks.hasKeyItem(alias, {})) {
    const options = signing.slice(0,3);
    options.push({ tag: huks.HuksTag.HUKS_TAG_PURPOSE,
      value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_VERIFY });
    await huks.generateKeyItem(alias, { properties: options });
  }
  const result = (await huks.exportKeyItem(alias, {})).outData;
  if (!result || result.length !== 91) { throw new Error('key'); }
  return result;
}
async function sign(message: string): Promise<string> {
  const handle = (await huks.initSession(alias, { properties: signing })).handle;
  try {
    const result = await huks.finishSession(handle, { properties: signing, inData: encoder.encodeInto(message) });
    if (!result.outData) { throw new Error('signature'); }
    return b64.encodeToStringSync(result.outData);
  } catch {
    try { await huks.abortSession(handle, {}); } catch {}
    throw new Error('sign');
  }
}

export const streamModes: string[] = ['1440p120','1440p90','1440p60','1080p120','1080p90','1080p60','1080p30','720p30'];
export class WindowLink {
  draftGateway: string = '';
  // v1 peers predate separate capability flags. A newer partial or unknown
  // declaration can only restrict the actions available for this link.
  pointerSupported: boolean = true;
  resizeSupported: boolean = true;
  negotiate(caps?: ArchiveObject): void {
    if (caps === undefined) { return; }
    if (!caps || caps['protocol'] !== 1 || caps['watch'] !== true) { throw new Error('stream-version'); }
    this.pointerSupported = this.pointerSupported && caps['pointer'] === true;
    this.resizeSupported = this.resizeSupported && caps['resize'] === true;
  }
  private base: string;
  private cookie: string;
  private gateway: string;
  private owner: string;
  private csrf: string;
  private proxy: string;
  private valid: () => boolean;
  private sameDevice: () => boolean;
  private http: GatewayHttp = new GatewayHttp(8500);
  private op: string = '';
  private ticket: string = '';
  private generation: number = 0;
  private codec: string = '';
  private mask: number = 0;
  private playing: boolean = false;
  width: number = 0;
  refresh: number = 0;
  windows: WindowChoice[] = [];
  restoreSize: string = '';
  constructor(base: string, cookie: string, gateway: string, owner: string, csrf: string, valid: () => boolean, sameDevice: () => boolean = valid) {
    this.base = base; this.cookie = cookie; this.gateway = gateway; this.owner = owner;
    this.csrf = csrf; this.valid = valid; this.sameDevice = sameDevice; this.proxy = PrivateNetwork.endpoint(base);
  }
  current(): boolean {
    try { return this.valid() && PrivateNetwork.endpoint(this.base) === this.proxy; } catch { return false; }
  }
  private async call(body?: ArchiveObject): Promise<ArchiveObject> {
    if (!this.current()) { throw new Error('expired'); }
    const result = await this.http.json(this.base, '/api/app-stream', this.cookie,
      body ? JSON.stringify(body) : undefined, { 'X-CSRF-Token': this.csrf }) as ArchiveObject;
    if (!this.current()) { throw new Error('expired'); }
    return result;
  }
  preferenceScope(): string { return this.gateway; }
  async prefer(mode: string): Promise<void> {
    const ticket = this.ticket;
    if (!this.playing || !ticket || !['auto','clarity','motion'].includes(mode)) { throw new Error('quality'); }
    const reply = await this.call({ 'action': 'quality', 'ticket': ticket, 'mode': mode });
    if (ticket !== this.ticket || reply['mode'] !== mode) { throw new Error('quality'); }
  }
  async catalog(change?: StreamApp): Promise<StreamApp[]> {
    const response = await this.call(change ? { 'action': 'remove', 'app': change.app } : undefined);
    if (!change) {
      if (response['protocol'] !== 1) { throw new Error('stream-version'); }
      this.negotiate(response['capabilities'] as ArchiveObject);
    }
    if (!Array.isArray(response['apps'])) { throw new Error('catalog'); }
    const apps = (response['apps'] as StreamApp[]).filter((item: StreamApp) => item && item.registered === true &&
      typeof item.app === 'string' && /^[a-z0-9-]{1,48}$/.test(item.app) && typeof item.name === 'string' &&
      item.name.length > 0 && item.name.length <= 96 && typeof item.pin === 'string' && /^[0-9a-f]{64}$/.test(item.pin));
    for (const app of apps) {
      if (typeof app.icon !== 'string' || app.icon.length > 65560 || !/^data:image\/png;base64,iVBORw0KGgo[A-Za-z0-9+/]+=*$/.test(app.icon)) {
        app.icon = '';
      }
    }
    return apps;
  }
  async choose(app: StreamApp, choice: string, smooth: boolean): Promise<boolean> {
    const masks = native.windowPlayer('caps').split(',').map((s: string) => Number(s));
    const screen = display.getDefaultDisplaySync();
    this.refresh = screen.refreshRate;
    const refresh = Math.max(this.refresh,...(screen.supportedRefreshRates ?? []));
    const levels: number[] = [];
    const rates = [120,90,60,120,90,60,30,30];
    const order = smooth ? [0,3,1,4,2,5,6,7] : [0,1,2,3,4,5,6,7];
    const supported = (mask: number, i: number): boolean => !!(mask & (1 << i)) && rates[i] <= Math.max(30, refresh + 1);
    const best = order.find(i => supported(masks[0] | masks[1],i));
    if (best === undefined) { throw new Error('decoder'); }
    this.codec = supported(masks[0],best) ? 'hevc' : 'avc';
    this.mask = this.codec === 'hevc' ? masks[0] : masks[1];
    for (const i of order) {
      if (supported(this.mask,i)) { levels.push(i); }
    }
    this.width = best < 3 ? 2560 : best < 7 ? 1920 : 1280;
    if (!levels.length) { throw new Error('decoder'); }
    const key = await publicKey();
    const op = util.generateRandomUUID().toLowerCase();
    this.op = op;
    const auth = await this.call({ 'action': 'challenge', 'app': app.app, 'operation': op, 'window': choice,
      'key': b64.encodeToStringSync(key), 'codec': this.codec, 'levels': levels });
    if (typeof auth['message'] !== 'string' || typeof auth['challenge'] !== 'string') {
      throw new Error('intent');
    }
    const message = auth['message'] as string, nonce = auth['challenge'] as string;
    const expiry = (JSON.parse(message) as Object[])[9] as number;
    const expected: Object[] = ['view-v1',this.gateway,this.owner,app.app,app.pin,choice,'view-only',op,nonce,expiry,this.codec,levels];
    if (JSON.stringify(expected) !== message || !/^[0-9a-f]{48}$/.test(nonce) || !Number.isSafeInteger(expiry) ||
      expiry*1000 <= Date.now() || expiry*1000 > Date.now()+35000 || !this.current() || this.op !== op) { throw new Error('intent'); }
    if (!await DeviceAuthentication.verify('启动或连接并观看 ' + app.name)) { this.op = ''; return false; }
    if (!this.current() || op !== this.op) { throw new Error('cancelled'); }
    const signature = await sign(message);
    if (op !== this.op || Date.now() >= expiry*1000) { throw new Error('timeout'); }
    const result = await this.call({ 'action': 'start', 'challenge': nonce, 'signature': signature });
    if (this.op !== op) { throw new Error('cancelled'); }
    this.windows = (result['windows'] as WindowChoice[]) || [];
    if (this.windows.length) { this.op = ''; return false; }
    const generation = result['generation'] as number;
    if (result['protocol'] !== 1 || result['codec'] !== this.codec ||
        typeof result['ticket'] !== 'string' || !/^[a-f0-9]{64}$/.test(result['ticket'] as string) ||
        typeof result['target'] !== 'string' || !/^[a-f0-9]{64}$/.test(result['target'] as string) ||
        !Number.isInteger(generation) || generation < 1 || generation > 2147483646) { throw new Error('stream'); }
    this.appId = app.app; this.appPin = app.pin; this.target = (result['target'] as string) || '';
    this.readRestoreSize(result);
    this.ticket = result['ticket'] as string; this.generation = result['generation'] as number;
    this.mask = levels.reduce((bits: number, level: number) => bits | (1 << level), 0);
    return true;
  }
  private readRestoreSize(result: ArchiveObject): void {
    const w = result['restoreWidth'] as number, h = result['restoreHeight'] as number;
    this.restoreSize = Number.isSafeInteger(w) && Number.isSafeInteger(h) && w > 0 && h > 0 &&
      w <= 16384 && h <= 16384 ? w + ' × ' + h : '';
  }
  private appId: string = '';
  private appPin: string = '';
  private target: string = '';
  private access: string = '';
  private sequence: number = 0;
  private offset: number = 0;
  private resizeKey: string = '';
  private resizeOffset: number = 0;
  private acceptSize(result: ArchiveObject): void {
    const key = result['resizeKey'] as string, clock = result['clock'] as number;
    if (!/^[a-f0-9]{64}$/.test(key) || !Number.isSafeInteger(clock)) { throw new Error('size'); }
    this.resizeKey = key; this.resizeOffset = clock - Date.now();
    this.readRestoreSize(result);
  }
  unfollow(): void {
    const key = this.resizeKey;
    this.resizeKey = '';
    if (key && this.playing && this.current()) {
      this.call({ 'action': 'unfollow', 'ticket': this.ticket, 'resizeKey': key }).catch(() => {});
    }
  }
  async resize(width: number, height: number): Promise<void> {
    const key = this.resizeKey, ticket = this.ticket;
    if (!key || !ticket || !this.playing || !this.healthy()) { throw new Error('closed'); }
    const result = await this.call({ 'action': 'resize', 'ticket': ticket, 'resizeKey': key,
      'width': width, 'height': height, 'deadline': Date.now()+this.resizeOffset+1100 });
    if (!this.playing || !this.healthy() || ticket !== this.ticket || key !== this.resizeKey) { throw new Error('expired'); }
    this.acceptSize(result);
  }
  private pointerHttp: GatewayHttp = new GatewayHttp(1100);
  private fastInput: boolean = false;
  private acknowledged: number = 0;
  private lastDelay: number = 0;
  private inputRates: number[] = [];
  private hostRates: number[] = [];
  private waits: number[] = [];
  private sample(values: number[], value: number): void {
    if (values.length >= 120) { values.shift(); }
    values.push(value);
  }
  private percentile(values: number[]): string {
    if (!values.length) { return '—'; }
    const ordered = values.slice().sort((a: number,b: number) => a-b);
    return ordered[Math.ceil(ordered.length * 0.95)-1].toFixed(1);
  }
  inputSummary(): string {
    if (!this.access) { return ''; }
    if (!this.fastInput) { return ' · 鼠标兼容模式'; }
    return ' · 鼠标上限 ' + this.inputHz() + ' Hz · 输入排队 P95 ' + this.percentile(this.waits) +
      ' ms · 回执往返 P95 ' + this.percentile(this.inputRates) + ' ms · 电脑处理 P95 ' +
      this.percentile(this.hostRates) + ' ms';
  }
  inputHz(): number {
    if (!this.fastInput || this.lastDelay > 44 || this.refresh < 89) { return 60; }
    return this.refresh >= 119 && this.lastDelay <= 32 ? 120 : 90;
  }
  private inputStatus(status: string): void {
    if (!/^\d+,\d+,\d+$/.test(status)) { throw new Error('input'); }
    const row = status.split(',').map((field: string) => Number(field));
    if (row[0] < this.acknowledged || row[0] > this.sequence) { throw new Error('ack'); }
    if (row[0] !== this.acknowledged) {
      this.acknowledged = row[0]; this.lastDelay = row[1]/1000;
      this.sample(this.inputRates,this.lastDelay); this.sample(this.hostRates,row[2]/1000);
    }
  }
  private async openInput(access: string): Promise<void> {
    const fields = [this.base,this.cookie,MobileIdentity.userAgent(),this.csrf,this.ticket,access,this.proxy];
    this.fastInput = true; this.acknowledged = 0; this.lastDelay = 0;
    this.inputRates = []; this.hostRates = []; this.waits = [];
    let status = native.privateNet('input|open\n' + access + '\n' + JSON.stringify(fields));
    for (let i = 0; i < 150 && status === 'opening'; i++) {
      await new Promise<void>(resolve => setTimeout(resolve,20));
      if (this.access !== access || !this.current() || !this.playing || !this.healthy()) { throw new Error('closed'); }
      status = native.privateNet('input|status\n' + access);
    }
    this.inputStatus(status);
  }
  controlling(): boolean {
    if (this.fastInput && this.access) {
      try { this.inputStatus(native.privateNet('input|status\n' + this.access)); }
      catch { this.release(); }
    }
    return !!this.access;
  }
  canSend(kind: string): boolean {
    if (!this.fastInput) { return true; }
    this.inputStatus(native.privateNet('input|status\n' + this.access));
    return this.sequence - this.acknowledged < (kind === 'move' ? 4 : 1);
  }
  private endInput(): void {
    const access = this.access;
    this.access = '';
    if (this.fastInput && access) { native.privateNet('input|close\n' + access); }
    this.fastInput = false;
  }
  release(): void {
    const access = this.access;
    this.endInput();
    this.pointerHttp.cancel();
    if (access && this.current() && this.playing) {
      this.call({ 'action': 'release', 'ticket': this.ticket, 'access': access }).catch(() => {});
    }
  }
  async interact(scope: string, width: number, height: number): Promise<string> {
    const op = this.op, ticket = this.ticket;
    const valid = (): boolean => this.playing && this.current() && this.op === op && this.ticket === ticket && this.healthy();
    if (!(scope === 'mouse' ? this.pointerSupported : this.resizeSupported) ||
        !valid() || !/^[a-f0-9]{64}$/.test(this.target) || !['mouse','fit','restore','follow'].includes(scope)) {
      throw new Error('unavailable');
    }
    const challenge = await this.call({ 'action': 'permit', 'scope': scope, 'ticket': ticket, 'width': width, 'height': height });
    const message = challenge['message'] as string, nonce = challenge['challenge'] as string;
    const expiry = (JSON.parse(message) as Object[])[12] as number;
    const expected: Object[] = ['interact-v1', this.gateway, this.owner, this.appId, this.appPin, op, this.generation,
      this.target, scope, width, height, nonce, expiry];
    if (!valid() || JSON.stringify(expected) !== message || !/^[a-f0-9]{48}$/.test(nonce) ||
      !Number.isSafeInteger(expiry) || expiry * 1000 <= Date.now() || expiry * 1000 > Date.now()+35000) {
      throw new Error('intent');
    }
    const title = scope === 'follow' ? '本次观看持续按平板比例调整电脑窗口' : scope === 'mouse' ? '聚焦此窗口并控制电脑鼠标' : scope === 'fit' ? '让电脑窗口适配平板' : '恢复电脑窗口尺寸 ' + this.restoreSize;
    if (!await DeviceAuthentication.verify(title)) { return '已取消'; }
    if (!valid()) { throw new Error('cancelled'); }
    const signature = await sign(message);
    const start = Date.now();
    if (!valid() || start >= expiry*1000) { throw new Error('timeout'); }
    const result = await this.call({ 'action': 'grant', 'ticket': ticket, 'challenge': nonce, 'signature': signature });
    if (!valid()) { throw new Error('cancelled'); }
    if (scope === 'mouse') {
      const access = result['access'] as string, clock = result['clock'] as number;
      if (!/^[a-f0-9]{64}$/.test(access) || !Number.isSafeInteger(clock)) { throw new Error('access'); }
      this.access = access; this.offset = clock - Date.now(); this.sequence = 0;
      if (result['inputProtocol'] === 1) {
        try { await this.openInput(access); }
        catch {
          if (this.access === access) { this.release(); }
          throw new Error('input unavailable');
        }
      }
      return '';
    }
    if (scope === 'follow') { this.acceptSize(result); } else { this.resizeKey = ''; }
    if (typeof result['restoreWidth'] === 'number') { this.readRestoreSize(result); }
    if (scope === 'restore' && result['restoreWidth'] === 0) { return '已恢复电脑窗口尺寸'; }
    return '已请求 ' + result['width'] + ' × ' + result['height'] + '，实际尺寸由电脑决定';
  }
  async gesture(kind: string, x: number, y: number, created: number): Promise<void> {
    const access = this.access;
    if (!access || !this.current() || !this.playing || !this.healthy() || Date.now()-created > 350) {
      throw new Error('expired');
    }
    if (this.fastInput) {
      const queued = Date.now()-created;
      if (queued < 0 || queued > 100 || !this.canSend(kind)) { throw new Error('stale input'); }
      const seq = ++this.sequence;
      const wire = JSON.stringify([seq,kind,x,y,created+this.offset+240]);
      this.sample(this.waits,queued);
      this.inputStatus(native.privateNet('input|send\n' + access + '\n' + wire));
      // Only moves can overlap. A discrete command is a barrier in both directions.
      if (kind !== 'move') {
        while (this.acknowledged < seq) {
          await new Promise<void>(resolve => setTimeout(resolve,4));
          if (this.access !== access || !this.current() || !this.playing) { throw new Error('closed'); }
          this.inputStatus(native.privateNet('input|status\n' + access));
        }
      }
      return;
    }
    const seq = ++this.sequence;
    const request: ArchiveObject = { 'action': 'pointer', 'ticket': this.ticket, 'access': access,
      'seq': seq, 'kind': kind, 'x': x, 'y': y, 'deadline': created + this.offset + 700 };
    const result = await this.pointerHttp.json(this.base, '/api/app-stream', this.cookie, JSON.stringify(request),
      { 'X-CSRF-Token': this.csrf }) as ArchiveObject;
    if (!this.current() || access !== this.access || result['seq'] !== seq) { throw new Error('unknown'); }
  }
  play(id: string): boolean {
    this.playing = this.current() && !!this.ticket && native.windowPlayer('play',this.base,this.proxy,this.cookie,
      MobileIdentity.userAgent(),this.ticket,id,String(this.generation),this.codec,String(this.mask)) === 'opening';
    return this.playing;
  }
  healthy(): boolean { return !this.playing || native.windowPlayer('health') === 'open'; }
  geometry(): number {
    return this.playing && this.current() ? Number(native.windowPlayer('geometry')) : 0;
  }
  stats(): number[] {
    const row = this.playing && this.current() ? native.windowPlayer('stats') : 'closed';
    return row === 'closed' ? [] : row.split(',').map((v: string) => Number(v));
  }
  async renew(stats: number[]): Promise<string> {
    this.refresh = display.getDefaultDisplaySync().refreshRate;
    const access = this.access;
    const feedback: ArchiveObject = { 'action': access ? 'renew-control' : 'renew', 'ticket': this.ticket, 'slow': !!stats[6], 'idr': !!stats[7],
      'displayHz': Math.min(480, Math.max(1, Math.round(this.refresh))), 'decoded': stats[1] };
    if (access) { feedback['access'] = access; }
    const r = await this.call(feedback);
    if (access && this.access === access && r['controlling'] !== true) { this.release(); }
    const level = r['level'] as number;
    if (!Number.isInteger(level) || level < 0 || level >= streamModes.length || !(this.mask & (1 << level)) ||
        !Number.isSafeInteger(r['rate'] as number) || Number(r['rate']) <= 0) { throw new Error('stream-version'); }
    this.width = level < 3 ? 2560 : level < 7 ? 1920 : 1280;
    const source = Number(r['sourceHz']) > 0 ? ' · 源上限 ' + r['sourceHz'] + ' Hz' : '';
    const counts = typeof r['sampled'] === 'number' && typeof r['encoded'] === 'number' ?
      ' · 采样 ' + r['sampled'] + ' · 编码 ' + r['encoded'] + ' 帧/秒' : '';
    const timing = typeof r['arrivalHz'] === 'number' ?
      ' · 源缓冲 ' + r['arrivalHz'] + ' 个/秒 · 异常时间戳 ' + r['invalidPts'] +
      ' · 最长源间隔 ' + Math.round(Number(r['sourceGapUs'])/1000) + ' ms · 采集至编码最长 ' +
      Math.round(Number(r['pipelinePeakUs'])/1000) + ' ms · 管道最长等待 ' +
      Math.round(Number(r['pipeWaitUs'])/1000) + ' ms' : ' · 源间隔与管道耗时 暂无数据';
    const waiting = typeof r['sendPeakUs'] === 'number' ?
      ' · 发送最长等待 ' + (Number(r['sendPeakUs']) / 1000).toFixed(1) + ' ms' : ' · 发送等待 暂无数据';
    return streamModes[level] + ' · ' + (Number(r['rate']) / 1000).toFixed(1) + ' Mbps ' + (r['reason'] || '') + source + (counts || ' · 采样与编码 暂无数据') + timing + waiting;
  }
  stop(): void {
    this.resizeKey = ''; this.endInput(); this.pointerHttp.cancel();
    if (this.playing) { native.windowPlayer('stop'); this.playing = false; }
    this.http.cancel();
    const operation = this.op;
    this.op = ''; this.ticket = ''; this.restoreSize = '';
    if (operation) {
      // A hidden panel may still release its operation on the same
      // authenticated route. Never issue any other request after hiding.
      try {
        if (this.sameDevice() && PrivateNetwork.endpoint(this.base) === this.proxy) {
          this.http.json(this.base, '/api/app-stream', this.cookie, JSON.stringify({ 'action': 'stop', 'operation': operation }),
            { 'X-CSRF-Token': this.csrf }).catch(() => {});
        }
      } catch {}
    }
  }
  async status(): Promise<string> {
    if (!this.op) { return ''; }
    const result = await this.call({ 'action': 'status', 'operation': this.op });
    if (result['state'] !== 'closed') { return ''; }
    switch (result['reason']) {
      case 'compositor': return '电脑端无法核验 niri，请检查图形会话和安装版本';
      case 'locked': return '请先解锁电脑并回到当前图形会话';
      case 'changed': return '窗口已关闭或已变化，请重新选择';
      case 'missing': return '电脑上未找到新窗口，请检查应用是否已打开';
      case 'identity': return '无法核实窗口所属应用，请检查电脑上的应用版本';
      default: return '观看已停止，请检查电脑上的应用和工作台授权';
    }
  }
}
