import { util } from '@kit.ArkTS';
import { OfflineArchive, ArchiveAccount } from './OfflineArchive';
import { GatewayHttp } from './GatewayHttp';
import { DocumentGuard } from './DocumentGuard';
import { DeviceBinding } from './DeviceBinding';

interface SyncIdentity { version: number; gatewayId: string; identity: string; }
interface ComputerName { name?: string; }
interface AuthProof { authenticated?: boolean; sessionSync?: SyncIdentity; computer?: ComputerName; cookieName?: string; }

// No document participates in authentication. A restored binding is a
// candidate until the selected Serve origin confirms the account and epoch.
export class NativeIdentity {
  private archive: OfflineArchive;
  private guard: DocumentGuard;
  private account: ArchiveAccount | null = null;
  private cookie: string = '';
  private authorizationRevision: number = 0;
  private http: GatewayHttp = new GatewayHttp();
  private resumeHttp: GatewayHttp = new GatewayHttp(8000);
  authorized: ((account: ArchiveAccount, base: string, cookie: string, gateway: string) => void) | undefined = undefined;
  unauthorized: (() => void) | undefined = undefined;
  constructor(archive: OfflineArchive, guard: DocumentGuard) {
    this.archive = archive; this.guard = guard;
  }
  cancelResume(): void { this.resumeHttp.cancel(); }
  detach(): void {
    this.authorizationRevision++; this.account = null; this.cookie = '';
    this.cancelResume(); this.http.cancel();
  }
  private current(generation: number, cookie: string): boolean {
    const base = this.guard.base;
    return this.guard.accepts(base, base, generation) && DeviceBinding.cookies(base) === cookie;
  }
  async connect(base: string, generation: number, selected: () => boolean): Promise<void> {
    const revision = this.authorizationRevision;
    const valid = (): boolean => revision === this.authorizationRevision && selected() &&
      this.guard.accepts(base, this.guard.base, generation);
    if (!valid()) { throw new Error('电脑已切换'); }
    await DeviceBinding.restore(base, valid);
    if (!valid()) { throw new Error('登录已变化'); }
    let cookie = DeviceBinding.cookies(base);
    const response = await this.http.request(base, '/api/auth', cookie, 2097152);
    if (!valid() || !this.current(generation, cookie) || response.status !== 200) { throw new Error('无法核对连接'); }
    const auth = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(response.data)) as AuthProof;
    const sync = auth.sessionSync, name = auth.cookieName || 'codex_mobile_session';
    if (auth.authenticated !== true || sync?.version !== 1 || !sync.gatewayId || !sync.identity) {
      throw new Error('无法确认电脑身份');
    }
    const keys = Object.keys(response.headers).filter((key: string) => key.toLowerCase() === 'set-cookie');
    if (keys.length === 1) {
      const raw = String(response.headers[keys[0]]);
      const issued = DeviceBinding.credential(raw.split(';')[0], name);
      if (!issued || /[\r\n]/.test(raw) || !/;\s*Secure(?:;|$)/i.test(raw) || !/;\s*HttpOnly(?:;|$)/i.test(raw)) {
        throw new Error('无法核对设备绑定');
      }
      if (DeviceBinding.credential(cookie, name)?.token !== issued.token) {
        await DeviceBinding.install(base, issued);
        if (!valid()) { throw new Error('连接已切换'); }
        cookie = DeviceBinding.cookies(base);
        if (DeviceBinding.credential(cookie, name)?.token !== issued.token) { throw new Error('设备身份未保存'); }
      }
    }
    if (!DeviceBinding.credential(cookie, name)) { throw new Error('请重新连接电脑'); }
    const current = (): boolean => valid() && this.current(generation, cookie);
    const account = await this.archive.serial(() => {
      if (!current()) { throw new Error('登录已变化'); }
      return this.archive.bind(base, auth.computer?.name || base, sync.gatewayId, sync.identity);
    }) as ArchiveAccount;
    if (!current()) { throw new Error('登录已变化'); }
    await DeviceBinding.capture(base, cookie, name);
    if (!current()) { throw new Error('连接已切换'); }
    const saved = await DeviceBinding.load(base);
    if (!current() || !saved || saved.name !== name || saved.token !== DeviceBinding.credential(cookie, name)?.token) {
      throw new Error('无法确认设备绑定');
    }
    this.account = account; this.cookie = cookie;
    this.authorized?.(account, base, cookie, sync.gatewayId);
  }
  owns(account: ArchiveAccount, base: string): boolean {
    return this.guard.base === base && this.account?.id === account.id && this.account.epoch === account.epoch &&
      this.account.gateway === account.gateway && this.account.identity === account.identity &&
      this.account.revision === account.revision && !!this.cookie && this.cookie === DeviceBinding.cookies(base);
  }
  async readable(base: string, generation: number): Promise<boolean> {
    const account = this.account, cookie = this.cookie, revision = this.authorizationRevision;
    if (!account || !cookie || base !== this.guard.base || !this.current(generation, cookie)) { return false; }
    const saved = await DeviceBinding.load(base);
    if (!saved || DeviceBinding.credential(cookie, saved.name)?.token !== saved.token) { return false; }
    const bound = await this.archive.serial(() => this.archive.forAddress(base)) as ArchiveAccount | null;
    return !!bound && bound.status === 'valid' && bound.id === account.id && bound.gateway === account.gateway &&
      bound.identity === account.identity && bound.epoch === account.epoch && bound.revision === account.revision &&
      this.account === account && revision === this.authorizationRevision && this.current(generation, cookie);
  }
  async verifyResume(base: string, generation: number): Promise<boolean> {
    const account = this.account, cookie = this.cookie, revision = this.authorizationRevision;
    if (base !== this.guard.base || !this.guard.accepts(base, this.guard.base, generation)) { return false; }
    if (!account || !cookie || !this.current(generation, cookie)) { return false; }
    let auth: AuthProof;
    try { auth = await this.resumeHttp.json(base, '/api/auth', cookie) as AuthProof; }
    catch (error) {
      if (!/ (401|403)$/.test((error as Error).message)) { throw error as Error; }
      auth = { authenticated: false };
    }
    const current = (): boolean => revision === this.authorizationRevision && this.account === account &&
      this.cookie === cookie && this.current(generation, cookie);
    if (!current()) { return false; }
    const matched = auth.authenticated === true && auth.sessionSync?.version === 1 &&
      auth.sessionSync.gatewayId === account.gateway && auth.sessionSync.identity === account.identity;
    return await this.archive.serial(async () => {
      const bound = await this.archive.forAddress(base);
      if (!current() || !bound || bound.id !== account.id || bound.status !== 'valid' ||
        bound.epoch !== account.epoch || bound.gateway !== account.gateway || bound.identity !== account.identity) {
        return false;
      }
      if (!matched) {
        // A mismatched proof cannot authorize a second account on this page.
        this.account = null; this.cookie = ''; this.authorizationRevision++;
        this.unauthorized?.();
        DeviceBinding.clear(base).catch(() => {});
        await this.archive.status(bound, 'unknownRejected').catch(() => {});
        return false;
      }
      return bound.revision === account.revision;
    }) === true && current();
  }
}
