import { webview } from '@kit.ArkWeb';
import { DocumentGuard } from './DocumentGuard';
import { ReadingPage } from './ArchiveReader';
import { StartupReading } from './StartupReading';
import { OnlineReader } from './OnlineReader';
import { GatewayHttp } from './GatewayHttp';
import { OfflineArchive, ArchiveObject, ArchiveAccount } from './OfflineArchive';
import { GatewayUrl } from './GatewayUrl';
import { DeviceBinding } from './DeviceBinding';
import { HistoryTransfer } from './HistoryTransfer';
import { NetworkPolicy } from './NetworkPolicy';
import { common } from '@kit.AbilityKit';

interface SyncIdentity { version: number; gatewayId: string; identity: string; }
interface ComputerName { name?: string; }
interface AuthProof { enabledClients?: string[]; authenticated?: boolean; sessionSync?: SyncIdentity; computer?: ComputerName; cookieName?: string; }

export class OfflineBridge {
  ready: Promise<boolean> = Promise.resolve(true);
  private archive: OfflineArchive;
  private guard: DocumentGuard;
  private controller: webview.WebviewController;
  private token: string;
  private http: GatewayHttp = new GatewayHttp();
  startup: StartupReading | null = null;
  previewEnabled: boolean = true;
  showStartup: ((page: ReadingPage | null) => void) | undefined = undefined;
  private verifiedClients: string[] = [];
  private startupEnded: boolean = false;
  private startupReader: OnlineReader | null = null;
  private startupRevision: number = 0;
  private startupUsed: boolean = false;
  private cancelStartup(): void {
    this.startupRevision++; this.startupReader?.cancel(); this.startupReader = null;
  }
  private resumeHttp: GatewayHttp = new GatewayHttp(8000);
  cancelResume(): void { this.resumeHttp.cancel(); }
  private account: ArchiveAccount | null = null;
  private cookie: string = '';
  private proof: Promise<ArchiveAccount> | null = null;
  private authorizationRevision: number = 0;
  private transfers: HistoryTransfer | null = null;
  private network: NetworkPolicy | null = null;
  private context: common.UIAbilityContext | null = null;
  authorized: ((account: ArchiveAccount, base: string, cookie: string, gateway: string) => void) | undefined = undefined;
  unauthorized: (() => void) | undefined = undefined;
  constructor(archive: OfflineArchive, guard: DocumentGuard, controller: webview.WebviewController, token: string) {
    this.archive = archive; this.guard = guard; this.controller = controller; this.token = token;
  }
  enableTransfers(transfers: HistoryTransfer, network: NetworkPolicy, context: common.UIAbilityContext): void {
    this.transfers = transfers; this.network = network; this.context = context;
  }
  detach(enteringInitialDocument: boolean = false): void {
    if (!enteringInitialDocument) { this.startup?.cancel(); this.showStartup?.(null); }
    this.verifiedClients = []; this.startupEnded = false; this.cancelStartup(); this.startupUsed = false;
    this.authorizationRevision++; this.account = null; this.cookie = ''; this.proof = null;
    this.cancelResume(); this.http.cancel(); this.transfers?.cancel();
  }
  private current(generation: number, cookie: string): boolean {
    return this.guard.accepts(this.controller.getUrl(), this.controller.getUrl(), generation) &&
      DeviceBinding.cookies(this.guard.base) === cookie;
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
    if (base !== this.guard.base || !this.guard.accepts(base, this.controller.getUrl(), generation)) { return false; }
    // An unbound document may be a sign-in page, a stale account, or a
    // workspace whose archive failed. Only a new load may resume it.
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
  enqueue(value: string): string | null {
    if (value.length > 2000000) { return null; }
    const event = JSON.parse(value) as ArchiveObject, id = event['requestId'] as string;
    if (!/^[0-9]{1,16}$/.test(id)) { return null; }
    const generation = this.guard.generation;
    const cookie = DeviceBinding.cookies(this.guard.base);
    this.handle(event, generation, cookie).then(result => {
      if (this.current(generation, cookie)) { this.reply(id, true, result); }
    }).catch(() => { if (this.current(generation, cookie)) { this.reply(id, false, null); } });
    return 'queued';
  }
  private reply(id: string, ok: boolean, value: Object | null): void {
    this.controller.runJavaScript('window.CodexBridgeNativeOffline?.receive(' + JSON.stringify(this.token) + ',' +
      JSON.stringify({ id, ok, value }) + ')').catch(() => {});
  }
  private async authorize(event: ArchiveObject, generation: number, cookie: string): Promise<ArchiveAccount> {
    if (!cookie || !this.current(generation, cookie)) { throw new Error('登录已变化'); }
    const requestRevision = this.authorizationRevision;
    while (this.proof) {
      await this.proof;
      if (requestRevision !== this.authorizationRevision || !this.current(generation, cookie)) { throw new Error('登录已变化'); }
    }
    if (!this.account || this.cookie !== cookie || event['type'] === 'auth') {
      const base = this.guard.base;
      const revision = this.authorizationRevision;
      const proof = (async () => {
        const auth = await this.http.json(base, '/api/auth', cookie) as AuthProof;
        const sync = auth.sessionSync;
        if (revision !== this.authorizationRevision || !auth.authenticated || sync?.version !== 1 || !this.current(generation, cookie) ||
          sync.gatewayId !== event['gatewayId'] || sync.identity !== event['identity']) { throw new Error('离线身份核验失败'); }
        const account = await this.archive.serial(() => {
          if (revision !== this.authorizationRevision || !this.current(generation, cookie)) { throw new Error('登录已变化'); }
          return this.archive.bind(base, auth.computer?.name || base, sync.gatewayId, sync.identity);
        }) as ArchiveAccount;
        if (revision !== this.authorizationRevision || !this.current(generation, cookie)) { throw new Error('登录已变化'); }
        this.verifiedClients = Array.isArray(auth.enabledClients) ? auth.enabledClients.slice() : [];
        this.account = account; this.cookie = cookie;
        this.authorized?.(account, base, cookie, sync.gatewayId);
        DeviceBinding.capture(base, cookie, auth.cookieName || 'codex_mobile_session').catch(() => {});
        return account;
      })();
      this.proof = proof;
      try { await proof; } finally { if (this.proof === proof) { this.proof = null; } }
    }
    if (!this.account || this.account.gateway !== event['gatewayId'] || this.account.identity !== event['identity'] || !this.current(generation, cookie)) {
      throw new Error('离线身份不匹配');
    }
    return this.archive.current(this.account);
  }
  private async handle(event: ArchiveObject, generation: number, cookie: string): Promise<Object | null> {
    const type = event['type'] as string;
    if (type === 'startupSettled' || type === 'clear' || type === 'auth' && event['status'] !== 'valid' ||
        type === 'startupMode' && (event['explicit'] || event['mode'] !== 'recent')) {
      this.startupEnded = true; this.startup?.cancel(); this.showStartup?.(null);
      if (type === 'startupSettled') { return null; }
    }
    if (type === 'preview') { throw new Error('缓存预览不可用'); }
    if (type === 'auth' && event['status'] !== 'valid') {
      this.cancelStartup(); this.startupUsed = true; this.authorizationRevision++;
      this.proof = null; this.http.cancel(); this.transfers?.cancel();
      this.cancelResume();
      this.account = null; this.cookie = '';
      this.unauthorized?.();
      const base = this.guard.base, gateway = event['gatewayId'] as string;
      DeviceBinding.clear(base).catch(() => {});
      if (!await this.ready) { return this.facts(); }
      await this.archive.serial(async () => {
        const previous = await this.archive.forAddress(base);
        if (previous && gateway === previous.gateway && event['identity'] === previous.identity) {
          await this.archive.status(previous, event['status'] as string);
        }
        return null;
      });
      return this.facts();
    }
    if (type === 'startupMode') { this.cancelStartup(); }
    if (type === 'auth' && this.account) { this.showStartup?.(null); }
    const startupRevision = this.startupRevision;
    const revision = this.authorizationRevision;
    if (!await this.ready || revision !== this.authorizationRevision || !this.current(generation, cookie)) {
      throw new Error('本机归档不可用');
    }
    const account = await this.authorize(event, generation, cookie);
    const current = (): boolean => revision === this.authorizationRevision && this.account?.id === account.id &&
      this.account.epoch === account.epoch && this.current(generation, cookie);
    if (!current()) { throw new Error('登录已变化'); }
    if (type === 'startupCandidate') {
      if (!this.previewEnabled || this.startupUsed || this.startupRevision !== startupRevision || !this.network?.available ||
          typeof event['sessionId'] !== 'string' || typeof event['client'] !== 'string') { return null; }
      this.startupUsed = true;
      const base = this.guard.base, route = this.network.route, epoch = this.network.epoch;
      const selected = (): boolean => current() && this.startupRevision === startupRevision &&
        !!this.network?.available && this.network.route === route && this.network.epoch === epoch && this.guard.base === base;
      const reader = new OnlineReader(this.archive, account, base, selected);
      this.startupReader = reader;
      try {
        const saved = await reader.candidate(event['sessionId'] as string, event['client'] as string);
        return { 'saved': saved } as ArchiveObject;
      } finally { if (this.startupReader === reader) { this.startupReader = null; } }
    }
    if (this.transfers && type === 'transferChunkFetch') { return this.transfers.fetch(account, event, this.guard.base, cookie, current); }
    if (this.transfers && (type === 'transferRecordCommit' || type === 'transferAttachmentCommit')) {
      return this.transfers.commit(account, event, type === 'transferAttachmentCommit', current);
    }
    if (this.transfers && this.context && type === 'transferAttachmentOpen') { return this.transfers.exportAttachment(this.context, account, event, current); }
    return this.archive.serial(async () => {
      if (revision !== this.authorizationRevision || !this.current(generation, cookie)) { throw new Error('登录已变化'); }
      const current = await this.archive.current(account);
      if (type === 'startupMode') {
        if (startupRevision !== this.startupRevision) { return null; }
        const base = this.guard.base;
        const active = (): boolean => !this.startupEnded && startupRevision === this.startupRevision &&
          revision === this.authorizationRevision && this.current(generation, cookie) && this.guard.base === base;
        if (this.previewEnabled && this.startup && active() && event['mode'] === 'recent' && event['explicit'] === false &&
            typeof event['sessionId'] === 'string' && this.verifiedClients.includes(event['client'] as string)) {
          const page = await this.startup.take(this.archive, current, base, event['sessionId'] as string,
            event['client'] as string, active).catch(() => null);
          if (page && active()) { this.showStartup?.(page); }
        }
        if (revision !== this.authorizationRevision || !this.current(generation, cookie) ||
            base !== this.guard.base || startupRevision !== this.startupRevision) { return null; }
        await this.archive.forgetCandidate(base);
        const mode = await this.archive.startupMode(current, base, event['mode'] as string, event['explicit'] === true);
        return { 'mode': mode } as ArchiveObject;
      }
      if (OfflineArchive.composerAction(type)) { return this.archive.composer(current, type, event); }
      if (type === 'merge') {
        if (!['manual', 'live'].includes(event['source'] as string) && !(event['source'] === 'prefetch' && this.network?.unmetered)) { throw new Error('不允许后台预取'); }
        await this.archive.merge(current, event); return { 'saved': true } as ArchiveObject;
      }
      if (type === 'appearance' || type === 'auth') {
        if (event['appearance']) { await this.archive.db.run('INSERT OR REPLACE INTO appearance VALUES(?,?)', [current.id, JSON.stringify(event['appearance'])]); }
        return this.state(current, event['sessionId'] as string || '');
      }
      if (type === 'read') {
        const session = event['sessionId'] as string;
        if (event['page']) { return { 'page': await this.archive.page(current, session, event) } as ArchiveObject; }
        if (event['body']) { return { 'body': await this.archive.body(current, session, event['body'] as ArchiveObject) } as ArchiveObject; }
        return { 'turns': [] } as ArchiveObject;
      }
      if (type === 'list') { return this.archive.list(current); }
      if (type === 'session') { return this.archive.page(current, event['sessionId'] as string, event); }
      if (type === 'state') { return this.state(current, event['sessionId'] as string || ''); }
      if (this.transfers && type.startsWith('transfer')) { return this.transfers.command(current, type, event); }
      throw new Error('不支持的离线命令');
    });
  }
  private facts(): ArchiveObject {
    return { 'recordPages': 1, 'foreground': this.guard.foreground,
      'allowPrefetch': this.guard.foreground && this.network?.unmetered === true,
      'allowTransfer': !!this.transfers && this.guard.foreground && this.network?.unmetered === true,
      'networkAvailable': this.network?.available === true, 'networkEpoch': this.network?.epoch || '' };
  }
  private async state(account: ArchiveAccount, session: string): Promise<ArchiveObject> {
    const state = await this.archive.state(account, session);
    for (const key of Object.keys(this.facts())) { state[key] = this.facts()[key]; } return state;
  }
  publish(): void {
    if (!this.guard.base || !GatewayUrl.sameOrigin(this.controller.getUrl(), this.guard.base)) { return; }
    this.controller.runJavaScript('window.CodexBridgeNativeOffline?.receive(' + JSON.stringify(this.token) + ',' +
      JSON.stringify({ state: this.facts() }) + ')').catch(() => {});
  }
}
