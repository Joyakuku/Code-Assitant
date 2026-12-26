import { util } from '@kit.ArkTS';
import { OfflineArchive, ArchiveAccount } from './OfflineArchive';
import { GatewayHttp, GatewayResponse } from './GatewayHttp';
import { DocumentGuard } from './DocumentGuard';
import { DeviceBinding } from './DeviceBinding';

interface SyncIdentity { version: number; gatewayId: string; identity: string; }
interface ComputerName { name?: string; }
interface AuthProof { authenticated?: boolean; authStatus?: string; sessionSync?: SyncIdentity; computer?: ComputerName; cookieName?: string; }

// No document participates in authentication. A restored binding is a
// candidate until the selected Serve origin confirms the account and epoch.
export class NativeIdentity {
  private archive: OfflineArchive;
  private guard: DocumentGuard;
  private account: ArchiveAccount | null = null;
  private cookie: string = '';
  private authorizationRevision: number = 0;
  private resumeRevision: number = 0;
  private http: GatewayHttp = new GatewayHttp();
  private resumeHttp: GatewayHttp = new GatewayHttp(8000);
  authorized: ((account: ArchiveAccount, base: string, cookie: string, gateway: string) => void) | undefined = undefined;
  unauthorized: (() => void) | undefined = undefined;
  constructor(archive: OfflineArchive, guard: DocumentGuard) {
    this.archive = archive; this.guard = guard;
  }
  cancelResume(): void { this.resumeRevision++; this.resumeHttp.cancel(); }
  detach(): void {
    this.authorizationRevision++; this.account = null; this.cookie = '';
    this.cancelResume(); this.http.cancel();
  }
  private current(generation: number, cookie: string): boolean {
    const base = this.guard.base;
    return this.guard.accepts(base, base, generation) && DeviceBinding.cookies(base) === cookie;
  }
  private async rejectBinding(base: string, cookie: string, valid: () => boolean): Promise<void> {
    this.unauthorized?.();
    const revision = DeviceBinding.revision;
    const saved = await DeviceBinding.load(base);
    if (!saved || !valid() || revision !== DeviceBinding.revision ||
        DeviceBinding.credential(cookie, saved.name)?.token !== saved.token) { return; }
    await DeviceBinding.clear(base).catch(() => {});
  }
  async connect(base: string, generation: number, selected: () => boolean): Promise<boolean> {
    const revision = this.authorizationRevision;
    const valid = (): boolean => revision === this.authorizationRevision && selected() &&
      this.guard.accepts(base, this.guard.base, generation);
    if (!valid()) { throw new Error('电脑已切换'); }
    let bindingRevision = DeviceBinding.revision;
    let cookie = DeviceBinding.cookies(base);
    const current = (): boolean => valid() && bindingRevision === DeviceBinding.revision &&
      this.current(generation, cookie);
    // A saved token is only a candidate. Send it on the one full identity
    // request, without installing it or publishing any account in advance.
    const savedToken = /(?:^|;\s*)codex_mobile_session(?:_[a-f0-9]{24})?=/.test(cookie) ?
      null : await DeviceBinding.load(base);
    if (!current()) { throw new Error('登录已变化'); }
    const candidate = savedToken ? savedToken.name + '=' + savedToken.token : cookie;
    // Only a temporary loss of transport can defer proof. An invalid
    // credential, redirect or certificate must still fail closed.
    let response: GatewayResponse;
    try { response = await this.http.request(base, '/api/auth', candidate, 2097152); }
    catch (error) {
      if (current() && GatewayHttp.temporary(error as Error)) { return false; }
      throw error as Error;
    }
    if (!current()) { throw new Error('登录已变化'); }
    if (response.reason === 'revoked') {
      await this.rejectBinding(base, candidate, current); throw new Error('无法核对连接');
    }
    if ([408, 429, 502, 503, 504].includes(response.status)) { return false; }
    if (response.status === 401 || response.status === 403) { await this.rejectBinding(base, candidate, current); }
    if (response.status !== 200) { throw new Error('无法核对连接'); }
    const auth = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(response.data)) as AuthProof;
    const sync = auth.sessionSync, name = auth.cookieName || 'codex_mobile_session';
    if (auth.authStatus === 'revoked' || auth.authenticated === false) {
      await this.rejectBinding(base, candidate, current); throw new Error('无法确认电脑身份');
    }
    if (auth.authenticated !== true || sync?.version !== 1 || !/^[a-f0-9]{32}$/.test(sync.gatewayId) ||
        !/^[a-f0-9]{64}$/.test(sync.identity)) {
      throw new Error('无法确认电脑身份');
    }
    const keys = Object.keys(response.headers).filter((key: string) => key.toLowerCase() === 'set-cookie');
    if (keys.length > 1 || (savedToken && keys.length !== 1)) { throw new Error('无法核对设备绑定'); }
    if (keys.length === 1) {
      const raw = String(response.headers[keys[0]]);
      const issued = DeviceBinding.issued(raw, name);
      if (!issued) { throw new Error('无法核对设备绑定'); }
      if (DeviceBinding.credential(cookie, name)?.token !== issued.token) {
        await DeviceBinding.install(base, issued);
        if (!valid() || bindingRevision !== DeviceBinding.revision) { throw new Error('连接已切换'); }
        cookie = DeviceBinding.cookies(base);
        if (DeviceBinding.credential(cookie, name)?.token !== issued.token) { throw new Error('设备身份未保存'); }
      }
    }
    if (!DeviceBinding.credential(cookie, name)) { throw new Error('请重新连接电脑'); }
    const account = await this.archive.serial(() => {
      if (!current()) { throw new Error('登录已变化'); }
      return this.archive.bind(base, auth.computer?.name || base, sync.gatewayId, sync.identity);
    }) as ArchiveAccount;
    if (!current()) { throw new Error('登录已变化'); }
    const capture = DeviceBinding.capture(base, cookie, name);
    bindingRevision = DeviceBinding.revision;
    await capture;
    if (!current()) { throw new Error('连接已切换'); }
    const saved = await DeviceBinding.load(base);
    if (!current() || !saved || saved.name !== name || saved.token !== DeviceBinding.credential(cookie, name)?.token) {
      throw new Error('无法确认设备绑定');
    }
    this.account = account; this.cookie = cookie;
    this.authorized?.(account, base, cookie, sync.gatewayId);
    return true;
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
  // null is an obsolete attempt. Never let it revoke a successor, including
  // one reusing the same cookie after an intervening login or asset change.
  async verifyResume(base: string, generation: number): Promise<boolean | null> {
    const account = this.account, cookie = this.cookie, revision = this.authorizationRevision;
    const attempt = ++this.resumeRevision, login = DeviceBinding.revision;
    if (base !== this.guard.base || !this.guard.accepts(base, this.guard.base, generation)) { return false; }
    if (!account || !cookie || !this.current(generation, cookie)) { return false; }
    const current = (): boolean => attempt === this.resumeRevision && login === DeviceBinding.revision &&
      revision === this.authorizationRevision && this.account === account &&
      this.cookie === cookie && this.current(generation, cookie);
    let auth: AuthProof;
    try { auth = await this.resumeHttp.json(base, '/api/auth', cookie) as AuthProof; }
    catch (error) {
      if (!current()) { return null; }
      if (!/ (401|403)$/.test((error as Error).message) && GatewayHttp.reason(error as Error) !== 'revoked') { throw error as Error; }
      auth = { authenticated: false };
    }
    if (!current()) { return null; }
    const matched = auth.authStatus !== 'revoked' && auth.authenticated === true && auth.sessionSync?.version === 1 &&
      auth.sessionSync.gatewayId === account.gateway && auth.sessionSync.identity === account.identity;
    let rejected = false;
    const verified = await this.archive.serial(async () => {
      if (!current()) { return null; }
      const bound = await this.archive.forAddress(base);
      if (!current()) { return null; }
      if (!bound || bound.id !== account.id || bound.status !== 'valid' || bound.revision !== account.revision ||
        bound.epoch !== account.epoch || bound.gateway !== account.gateway || bound.identity !== account.identity) {
        return false;
      }
      if (!matched) {
        rejected = true;
        // A mismatched proof cannot authorize a second account on this page.
        this.account = null; this.cookie = ''; this.authorizationRevision++;
        this.unauthorized?.();
        DeviceBinding.clear(base).catch(() => {});
        await this.archive.status(bound, 'unknownRejected').catch(() => {});
        return false;
      }
      return true;
    });
    if (rejected) { return false; }
    return current() ? verified === true : null;
  }
}
