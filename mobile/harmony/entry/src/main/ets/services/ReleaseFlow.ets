import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { ArchiveObject } from './OfflineArchive';
import { NativePreferences } from './NativePreferences';
import { Digest } from './Digest';
import { MobileIdentity } from './MobileIdentity';
import { OnlineReader } from './OnlineReader';

interface Asset {
  name: string;
  url: string;
  platform: string;
  channel: string;
  version: string;
  build: number;
  size: number;
  sha256: string;
  minProtocol: number;
  maxProtocol: number;
}
interface Manifest {
  keyId: string;
  tag: string;
  schema: number;
  seq: number;
  notes: string;
  assets: Asset[];
}

class Policy {
  check: boolean = true;
  download: boolean = false;
  skip: number = 0;
  seq: number = 0;
  digest: string = '';
  operation: string = '';
  transfer: string = '';
  target: number = 0;
  next: number = 0;
  available: number = 0;
}

class ComputerUpdate {
  current: string = '';
  installed: number = 0;
  seq: number = 0;
  version: string = '';
  build: number = 0;
  compatible: boolean = false;
  size: number = 0;
  received: number = 0;
  state: string = '';
  issue: string = '';
}

export class ReleaseView {
  computer: ComputerUpdate = new ComputerUpdate();
  check: boolean = true;
  download: boolean = false;
  skipped: boolean = false;
  seq: number = 0;
  state: string = '';
  device: string = '';
  authorized: boolean = false;
  compatible: boolean = false;
  version: string = '';
  build: number = 0;
  sha256: string = '';
  notes: string = '';
  size: number = 0;
  received: number = 0;
  busy: boolean = false;
  message: string = '';
  pending: boolean = false;
  transfer: string = '';
}

// Only the pinned publication key can describe a candidate. The gateway
// supplies local availability and progress independently of the signed bytes.
export async function verifiedRelease(raw: ArchiveObject, floor: number, prior: string, computer: boolean = false): Promise<ReleaseView> {
  const blob = raw['manifest'] as string, signature = raw['signature'] as string;
  if (typeof blob !== 'string' || blob.length > 524288 || typeof signature !== 'string' || signature.length > 100) {
    throw new Error('manifest');
  }
  const codec = new util.Base64Helper();
  const bytes = codec.decodeSync(blob), sig = codec.decodeSync(signature);
  const der = new Uint8Array(44);
  der.set([48, 42, 48, 5, 6, 3, 43, 101, 112, 3, 33, 0]);
  der.set(codec.decodeSync('kErkXJSNnqbPSO30gFpBhWiJTowzxqcLc91OcTLq8QI='), 12);
  const key = await cryptoFramework.createAsyKeyGenerator('Ed25519').convertKey({ data: der }, null);
  const verify = cryptoFramework.createVerify('Ed25519');
  await verify.init(key.pubKey);
  if (sig.length !== 64 || !await verify.verify({ data: bytes }, { data: sig })) { throw new Error('signature'); }
  const doc = JSON.parse(util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(bytes)) as Manifest;
  if (doc.schema !== 1 || doc.keyId !== 'v1' || !/^v[0-9]+\.[0-9]+\.[0-9]+$/.test(doc.tag) || !Number.isSafeInteger(doc.seq) || doc.seq < 1 || doc.seq < floor ||
      raw['seq'] !== doc.seq || !Array.isArray(doc.assets) || typeof doc.notes !== 'string' || doc.notes.length > 65536 ||
      raw['notes'] !== doc.notes || (doc.seq === floor && prior !== await Digest.sha256(bytes))) { throw new Error('version'); }
  const assets = doc.assets.filter((item: Asset) => computer ?
    item.platform === 'gateway' && item.channel === 'public' : item.platform === 'harmony' && item.channel === 'local');
  const a = assets[0];
  if (assets.length !== 1 || a.name !== (computer ? 'Code-Assitant-Gateway.zip' : 'Code-Assitant-HarmonyOS-arm64-unsigned.hap') ||
      a.url !== 'https://github.com/Joyakuku/Code-Assitant/releases/download/' + doc.tag + '/' + a.name ||
      !Number.isSafeInteger(a.build) || a.build <= 0 || !Number.isSafeInteger(a.size) || a.size <= 0 ||
      !Number.isSafeInteger(a.minProtocol) || a.minProtocol < 1 || !Number.isSafeInteger(a.maxProtocol) || a.minProtocol > a.maxProtocol || !/^[0-9a-f]{64}$/.test(a.sha256) ||
      typeof a.version !== 'string' || !/^[0-9a-zA-Z.+-]{1,64}$/.test(a.version) ||
      a.build !== raw['build'] || a.size !== raw['size'] || a.sha256 !== raw['sha256'] || a.version !== raw['version']) {
    throw new Error('target');
  }
  const out = new ReleaseView();
  out.seq = doc.seq; out.build = a.build; out.version = a.version; out.size = a.size;
  out.notes = doc.notes; out.sha256 = a.sha256;
  out.compatible = a.minProtocol <= 1 && a.maxProtocol >= 1 && raw['compatible'] === true;
  out.device = raw['device'] as string;
  out.state = raw['state'] as string; out.received = raw['received'] as number;
  if (!/^[a-f0-9]{16}$/.test(out.device) || !Number.isSafeInteger(out.received) || out.received < 0 ||
      out.received > out.size || !['idle', 'downloading', 'ready', 'installing', 'installed', 'failed', 'unknown'].includes(out.state)) {
    throw new Error('status');
  }
  out.authorized = raw['authorized'] === true;
  const version = raw['gatewayVersion'] as string, build = raw['gatewayBuild'] as number;
  if (typeof version === 'string' && /^[0-9a-zA-Z.+-]{1,64}$/.test(version) && Number.isSafeInteger(build) && build > 0) {
    out.computer.current = version; out.computer.installed = build;
  } else if (computer) { throw new Error('gateway'); }
  if (computer) {
    out.computer.seq = out.seq; out.computer.version = out.version; out.computer.build = out.build;
    out.computer.size = out.size; out.computer.received = out.received;
    out.computer.state = out.state; out.computer.compatible = out.compatible;
  }
  return out;
}

export class ReleaseFlow {
  private policy: Policy = new Policy();
  private stored: string = '';
  private scope: string;
  private prefs: NativePreferences;
  private view: ReleaseView = new ReleaseView();
  private online: OnlineReader;
  private change: (view: ReleaseView) => void;
  private reject: () => void;
  private idle: () => boolean;
  private active: boolean = true;
  private opened: boolean = false;
  private timer: number = -1;
  private build: number = MobileIdentity.buildNumber();
  constructor(reader: OnlineReader, prefs: NativePreferences, change: (view: ReleaseView) => void,
    reject: () => void, idle: () => boolean) {
    this.online = reader.projectReader(); this.scope = this.online.releaseScope();
    this.prefs = prefs; this.change = change; this.reject = reject; this.idle = idle;
    this.stored = prefs.releaseState(this.scope);
    if (this.stored) {
      const p = JSON.parse(this.stored) as Policy;
      if (p.transfer === undefined) { p.transfer = ''; }
      if (!['', 'download', 'cancel', 'gateway-download'].includes(p.transfer) ||
          (p.transfer && (!p.seq || !!p.operation)) ||
          typeof p.check !== 'boolean' || typeof p.download !== 'boolean' ||
          ![p.seq, p.next, p.skip, p.target, p.available].every((v: number) => Number.isSafeInteger(v) && v >= 0) ||
          typeof p.operation !== 'string' || (p.operation && !/^[0-9a-f-]{36}$/i.test(p.operation)) ||
          typeof p.digest !== 'string' || (p.seq && !/^[a-f0-9]{64}$/.test(p.digest))) { throw new Error('policy'); }
      this.policy = p;
    }
  }
  private current(): boolean { return this.active && this.online.releaseScope() === this.scope; }
  private emit(): void {
    if (!this.current()) { return; }
    this.view.check = this.policy.check; this.view.download = this.policy.download;
    this.view.skipped = this.view.build > 0 && this.policy.skip === this.view.build;
    this.view.transfer = this.policy.transfer;
    this.view.pending = !!this.policy.operation || !!this.policy.transfer;
    this.change(JSON.parse(JSON.stringify(this.view)) as ReleaseView);
  }
  private async save(): Promise<void> {
    if (!this.current()) { throw new Error('expired'); }
    const value = JSON.stringify(this.policy);
    if (this.stored !== value) { await this.prefs.saveRelease(this.scope, this.stored, value); this.stored = value; }
    if (!this.current()) { throw new Error('expired'); }
  }
  start(): void {
    // A verified local version survives both gateway restarts and manifest rotation.
    if (this.policy.operation && this.policy.target > 0 && this.build >= this.policy.target) {
      this.policy.operation = ''; this.policy.target = 0;
    }
    this.emit();
    if (this.policy.operation || this.policy.transfer) { this.request('status'); }
    else if (this.policy.check && this.policy.next <= Date.now()) { this.request('check'); }
    else if (this.policy.check && this.policy.available > this.build && this.policy.skip !== this.policy.available) {
      this.request('status');
    } else { this.schedule(); }
  }
  private schedule(): void {
    clearTimeout(this.timer);
    if (!this.current()) { return; }
    if (this.policy.transfer) { return; }
    if (this.opened && ['downloading', 'installing'].includes(this.view.state) && !this.view.message) {
      this.timer = setTimeout(() => this.request('status'), 1800);
    } else if (this.opened && this.view.computer.state === 'downloading' && !this.view.computer.issue && !this.policy.operation) {
      this.timer = setTimeout(() => this.request('gateway-status'), 1800);
    } else if (this.policy.check && !this.policy.operation) {
      this.timer = setTimeout(() => this.request('check'), Math.max(60000, Math.min(21600000, this.policy.next - Date.now())));
    }
  }
  open(visible: boolean): void {
    this.opened = visible;
    if (visible && (this.policy.operation || this.policy.seq)) { this.request('status'); }
    else { this.schedule(); }
  }
  close(): void { this.active = false; clearTimeout(this.timer); this.online.cancel(); }
  async option(name: string): Promise<void> {
    if (this.view.busy || this.policy.operation || this.policy.transfer || !this.current()) { return; }
    this.view.busy = true; this.emit();
    const old = JSON.stringify(this.policy);
    try {
      if (name === 'check') { this.policy.check = !this.policy.check; }
      else if (name === 'download') { this.policy.download = !this.policy.download; }
      else if (name === 'skip') { this.policy.skip = this.view.skipped ? 0 : this.view.build; }
      else { return; }
      await this.save();
    } catch {
      this.policy = JSON.parse(old) as Policy; this.view.message = '设置保存未确认，请重新打开应用核对。';
    } finally { this.view.busy = false; this.emit(); this.schedule(); }
  }
  async request(action: string, manual: boolean = false): Promise<void> {
    if (!this.current() || this.view.busy) { return; }
    const install = action === 'install', view = this.view, p = this.policy;
    if ((p.operation || p.transfer) && action !== 'status') { return; }
    const gatewayRecovery = action === 'status' && p.transfer === 'gateway-download';
    if (gatewayRecovery) { action = 'gateway-status'; }
    const computer = action.startsWith('gateway-');
    if (computer) {
      if ((!this.opened && !gatewayRecovery) || !['gateway-check', 'gateway-download', 'gateway-status'].includes(action)) { return; }
      action = action.slice(8);
      if (action === 'download' && (!view.computer.compatible || view.computer.build <= view.computer.installed ||
          !view.computer.installed || view.computer.seq !== p.seq || view.computer.issue ||
          !['idle', 'failed'].includes(view.computer.state))) { return; }
    }
    if (install && (view.message || !this.opened || !view.authorized || view.state !== 'ready' || !view.compatible || view.build <= this.build)) { return; }
    if (!computer && action === 'download' && (!view.compatible || view.build <= this.build || view.seq !== p.seq ||
        !!view.message || !['idle', 'failed'].includes(view.state))) { return; }
    if (!computer && action === 'cancel' && (!this.opened || !view.compatible || view.seq !== p.seq ||
        !!view.message || view.state !== 'downloading')) { return; }
    clearTimeout(this.timer); view.busy = true;
    if (computer) { view.computer.issue = ''; } else { view.message = ''; }
    this.emit();
    let download = false;
    try {
      const fields: ArchiveObject = { 'platform': computer ? 'gateway' : 'harmony', 'channel': computer ? 'public' : 'local' };
      if ((manual || computer) && action === 'check') { fields['manual'] = true; }
      if (action === 'download' || action === 'cancel' || install) { fields['seq'] = computer ? view.computer.seq : view.seq; }
      if (action === 'status' && p.operation) { fields['operation'] = p.operation; }
      // A transfer may already be running even if the HTTP response or the
      // app is lost. Persist the intent before dispatch and reconcile by a
      // read on return. Never turn an unknown result into another download.
      if (action === 'download' || action === 'cancel') {
        p.transfer = computer ? 'gateway-download' : action;
        await this.save();
      }
      if (install) {
        const usage = await this.online.archiveUsage();
        if (!this.current() || !this.opened || !this.idle() || !usage || usage['pending'] !== 0) {
          view.message = '请先保存输入并核对待发消息、终端和传输，然后重新检查更新。'; return;
        }
        p.operation = util.generateRandomUUID(); p.target = view.build;
        fields['operation'] = p.operation; fields['sha256'] = view.sha256;
        await this.save();
      }
      const raw = await this.online.releaseRequest(action, fields,
        () => this.current() && (!install || this.opened && this.idle()), this.reject);
      const result = await verifiedRelease(raw, p.seq, p.digest, computer);
      if (!this.current()) { return; }
      if (p.operation && (p.target !== result.build || p.seq !== result.seq)) { throw new Error('receipt'); }
      if (p.transfer && (result.state === 'unknown' || (result.seq !== p.seq && action !== 'status'))) {
        throw new Error('transfer');
      }
      p.transfer = '';
      if (result.seq !== p.seq) {
        p.digest = await Digest.sha256(new util.Base64Helper().decodeSync(raw['manifest'] as string));
        p.seq = result.seq;
      }
      if (computer) {
        await this.save();
        if (view.seq && result.seq > view.seq) { this.view = new ReleaseView(); }
        this.view.computer = result.computer; return;
      }
      if (view.computer.seq === result.seq) { result.computer = view.computer; }
      p.available = result.build;
      if (action === 'check') { p.next = Date.now() + 21600000; }
      if (p.operation && (this.build >= p.target || result.state === 'failed' || result.state === 'installed')) {
        p.operation = ''; p.target = 0;
      }
      await this.save();
      this.view = result;
      download = action === 'check' && p.download && p.skip !== result.build &&
        result.state === 'idle' && result.compatible && result.build > this.build;
    } catch (error) {
      if (computer) {
        view.computer.issue = p.transfer ? '网关下载结果待核对，请刷新下载状态。' :
          (error as Error).message === 'no-release-service' ? '当前网关不支持更新，请先在电脑上升级。' : '无法核对网关更新，请重新检查。';
        return;
      }
      if (action === 'check') { p.next = Date.now() + 3600000; }
      view.message = p.operation ? '安装结果待核对。请检查设备版本，再查询原请求。' :
        p.transfer ? (p.transfer === 'cancel' ? '取消下载结果待核对，请刷新下载状态。' : '下载结果待核对，请刷新下载状态。') :
        (error as Error).message === 'no-release-service' ? '当前网关不支持版本更新，请先在电脑上升级。' :
        (error as Error).message === 'signature' ? '更新清单签名未通过，请重新检查更新。' :
        ['version', 'target', 'manifest'].includes((error as Error).message) ? '更新清单或版本已变化，请重新检查更新。' :
          '暂时无法验证更新，请检查电脑连接后重试。';
    } finally {
      this.view.busy = false; this.emit(); this.schedule();
      if (download && this.current()) { this.request('download'); }
    }
  }
}
