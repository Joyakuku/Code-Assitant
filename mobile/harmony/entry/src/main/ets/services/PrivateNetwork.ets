import { common } from '@kit.AbilityKit';
import { connection } from '@kit.NetworkKit';
import { webview } from '@kit.ArkWeb';
import { preferences } from '@kit.ArkData';
import native from 'libbridge_cloud.so';
import { GatewayUrl } from './GatewayUrl';

export class PrivateNetwork {
  stage: ((name: string) => void) | undefined = undefined;
  private prefs?: preferences.Preferences;
  private generation: number = 0;
  private running: boolean = false;
  private parked: boolean = false;
  private resuming: boolean = false;
  private granting: boolean = false;
  private waitingLogin: (() => void) | null = null;
  private releaseLogin(): void {
    const wake = this.waitingLogin;
    this.waitingLogin = null;
    wake?.();
  }
  // ArkWeb applies overrides process-wide, including across window replacement.
  private static chain: Promise<void> = Promise.resolve();
  private selected: string = '';
  private static active: string = '';
  private static routeRevision: number = 0;
  static get revision(): number { return PrivateNetwork.routeRevision; }
  private static proxy: string = '';
  private static routes: string[] = [];

  async init(context: common.Context): Promise<void> {
    this.prefs = await preferences.getPreferences(context, 'bridge_tsnet');
    PrivateNetwork.routes = this.prefs.getSync('serve', []) as string[];
    for (const base of PrivateNetwork.routes) { GatewayUrl.privateRoutes.add(base); }
  }

  static address(raw: string): string {
    const origin = GatewayUrl.connection(raw).replace(/\/$/, '');
    if (!/^https:\/\/[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.ts\.net$/.test(origin)) {
      throw new Error('请使用电脑上「私有组网 · Serve」的 HTTPS 根地址');
    }
    return origin;
  }

  static endpoint(base: string): string {
    if (!PrivateNetwork.proxy || base !== PrivateNetwork.active) { throw new Error('请先连接 Tailscale 私网'); }
    return PrivateNetwork.proxy;
  }

  async remember(base: string): Promise<void> {
    if (!this.prefs || PrivateNetwork.address(base) !== base) { throw new Error('私网配置不可用'); }
    if (!GatewayUrl.privateRoutes.has(base)) {
      const routes = [...PrivateNetwork.routes, base];
      this.prefs.putSync('serve', routes);
      await this.prefs.flush();
      PrivateNetwork.routes = routes;
      GatewayUrl.privateRoutes.add(base);
    }
  }

  private configure(port: number): Promise<void> {
    // Keep inactive private hosts on a closed proxy, never send them to public DNS.
    const proxy = 'http://127.0.0.1:' + port;
    PrivateNetwork.chain = PrivateNetwork.chain.catch(() => {}).then(() => new Promise<void>((resolve, reject) => {
      const config = new webview.ProxyConfig();
      config.insertProxyRule(proxy);
      for (const base of PrivateNetwork.routes) { config.insertBypassRule(base.slice(8)); }
      config.enableReverseBypass(true);
      const timer = setTimeout(() => reject(new Error('私网代理设置超时')), 8000);
      webview.ProxyController.applyProxyOverride(config, () => { clearTimeout(timer); resolve(); });
    }));
    return PrivateNetwork.chain;
  }

  stop(): void {
    this.generation++;
    this.releaseLogin();
    this.granting = false;
    this.selected = ''; this.parked = false; this.resuming = false;
    if (!this.running) { return; }
    this.running = false;
    PrivateNetwork.routeRevision++;
    PrivateNetwork.active = ''; PrivateNetwork.proxy = '';
    native.privateNet('stop');
    this.configure(1).catch(() => {});
  }
  suspend(): void {
    if (this.parked) { return; }
    if (!this.running || (!this.granting && !this.resuming && !this.connected(this.selected))) { this.stop(); return; }
    if (native.privateNet('suspend') !== 'parked') { this.stop(); return; }
    this.parked = true; this.resuming = false;
    if (this.granting) { return; } // Keep the original, bounded login attempt.
    this.generation++;
    PrivateNetwork.routeRevision++;
    PrivateNetwork.active = ''; PrivateNetwork.proxy = '';
    this.configure(1).catch(() => {});
  }
  resume(): void {
    this.releaseLogin();
    if (this.granting && this.parked) {
      this.parked = false;
      if (native.privateNet('resume|' + this.selected.slice(8)) !== 'resuming') { this.stop(); }
    }
    this.granting = false;
  }
  connected(base: string): boolean { return !!base && PrivateNetwork.active === base; }
  async authorize(context: common.UIAbilityContext): Promise<void> {
    const url = native.privateNet('login');
    if (!this.running || !url.startsWith('https://login.tailscale.com/')) { throw new Error('请重新连接'); }
    this.granting = true;
    try { await context.startAbility({ action: 'ohos.want.action.viewData', uri: url }); }
    catch { this.granting = false; throw new Error('无法打开 Tailscale 授权页'); }
  }
  private retryable: boolean = false;
  get retryTransport(): boolean { return this.retryable; }
  private interrupted(message: string): Error {
    this.retryable = true;
    return new Error(message);
  }
  private failedBase: string = '';
  private failedRevision: number = -1;
  canRecover(base: string): boolean {
    return !this.running && !!base && base === this.failedBase && this.failedRevision >= 0;
  }
  retainIdentity(base: string): void {
    if (!this.canRecover(base)) { throw new Error('连接状态已变化，请重试'); }
    const result = native.privateNet('backup|' + this.failedRevision);
    if (result === 'exists') { throw new Error('已有私网身份备份，已保留现有文件'); }
    if (result !== 'retained') { throw new Error('未能备份私网身份，请重试连接'); }
    this.failedBase = '';
    this.failedRevision = -1;
  }
  private storageError(status: string): Error {
    // The Go library can report a storage failure after the key query succeeds.
    // Do not show raw native errors or paths.
    if (status === 'storage') { return new Error('无法打开或校验私网身份文件（F2）'); }
    if (status === 'storage:format') { return new Error('私网身份文件为空或类型异常（F1）'); }
    if (status === 'storage:missing') { return new Error('私网身份文件还在，系统未找到原密钥（K1）'); }
    if (status === 'storage:invalid') { return new Error('系统返回的私网密钥无效（K2）'); }
    if (status === 'storage:random') { return new Error('无法生成私网密钥（K3）'); }
    if (/^storage:(file|query|add):[0-9]{1,10}$/.test(status)) {
      const fields = status.split(':');
      const reason = fields[1] === 'file' ? '无法访问私网身份文件' :
        fields[1] === 'query' ? '系统无法读取私网密钥' : '系统无法保存私网密钥';
      return new Error(reason + '（' + fields[2] + '）');
    }
    return new Error('无法读取私网身份（S1）');
  }
  private snapshot(): string {
    const handle = connection.getDefaultNetSync();
    const props = connection.getConnectionPropertiesSync(handle);
    const addresses = props.linkAddresses.map((a: connection.LinkAddress): string =>
      a.address.address + '/' + a.prefixLength).sort();
    return [String(handle.netId), props.interfaceName, ...addresses].join('|');
  }
  private startedOn: string = '';
  routeCurrent(): boolean {
    try { return this.startedOn === this.snapshot(); } catch { return false; }
  }
  private revision(): number {
    if (!native.waitPhase) { return -1; }
    const value = native.privateNet('revision');
    return /^[0-9]{1,15}$/.test(value) ? Number(value) : -1;
  }
  private async wait(revision: number, until: number, fallback: number): Promise<void> {
    const left = until - Date.now();
    if (left <= 0) { return; }
    if (revision >= 0) {
      try { await native.waitPhase(revision, Math.min(1000, left)); return; } catch {}
    }
    await new Promise<void>(resolve => setTimeout(resolve, Math.min(left, fallback)));
  }
  async open(context: common.UIAbilityContext, base: string, visible: () => boolean,
    message: (value: string) => void, deadline: number = Date.now() + 300000,
    retryCold?: () => boolean, rebuilt: boolean = false): Promise<boolean> {
    this.retryable = false;
    if (!visible()) { return false; }
    this.failedBase = '';
    this.failedRevision = -1;
    if (this.connected(base) && this.routeCurrent()) { return true; }
    let reuse = false;
    if (this.parked && this.selected === base) {
      try { reuse = this.startedOn === this.snapshot(); } catch { reuse = false; }
    }
    if (reuse) { this.generation++; this.parked = false; this.resuming = true; }
    else { this.stop(); }
    if (PrivateNetwork.address(base) !== base) { throw new Error('私网地址无效'); }
    const id = this.generation;
    this.selected = base;
    const current = (): boolean => this.generation === id && this.selected === base;
    try {

      if (!current() || !visible()) { return false; }
      message('正在连接 Tailscale 私网…');

      let revision = this.revision();
      while (current() && native.privateNet('status') === 'closing' && Date.now() < deadline) {
        await this.wait(revision, deadline, 200);
        revision = this.revision();
      }
      if (!current() || !visible()) { return false; }
      if (Date.now() >= deadline) { throw this.interrupted('私网连接超时'); }
      let status = '';
      let previous = '';
      let startingOnly = !reuse;
      const resumeUntil = Date.now() + 3500;
      if (reuse) {
        this.stage?.('检查保留节点');
        status = native.privateNet('resume|' + base.slice(8));
      } else {
        this.startedOn = this.snapshot();
        const input = context.filesDir + '|' + base.slice(8) + '|' + this.startedOn.slice(this.startedOn.indexOf('|') + 1);
        this.running = true;
        this.stage?.('节点启动');
        status = native.privateNet(input);
      }
      const fastStart = Date.now() + 700;
      while (current() && Date.now() < deadline) {
        if (reuse && !status.startsWith('ready:') && (Date.now() >= resumeUntil ||
          (status !== 'resuming' && status !== 'dialing'))) {
          // Only restart the transport. No application request has been sent.
          this.stage?.('节点重新建立');
          return await this.open(context, base, visible, message, deadline, undefined, true);
        }
        if (status.startsWith('ready:') && visible()) {
          const port = Number(status.slice(6));
          if (!Number.isInteger(port) || port < 1024 || port > 65535) { throw new Error('私网端口无效'); }
          this.stage?.('发现节点就绪');
          await this.remember(base);
          if (!current() || !visible()) { return false; }
          await this.configure(port);
          if (!current() || !visible()) { return false; }
          if (this.startedOn !== this.snapshot()) {
            if (rebuilt || Date.now() >= deadline) { throw new Error('网络变化，请重新连接'); }
            return await this.open(context, base, visible, message, deadline, undefined, true);
          }
          if (reuse) { this.resuming = false; this.stage?.('节点已复用'); }
          this.stage?.('代理就绪');
          PrivateNetwork.routeRevision++;
          PrivateNetwork.active = base;
          PrivateNetwork.proxy = 'http://127.0.0.1:' + port;
          return true;
        }
        if (status === 'timeout') {
          // Go has already closed this generation. Only a silent startup
          // timeout, before login, probing or any HTTP, can spend one retry.
          if (startingOnly && previous === 'starting') { this.stage?.('节点启动超时'); }
          if (startingOnly && previous === 'starting' && visible() && !this.granting &&
              GatewayUrl.privateRoutes.has(base) && retryCold?.() && this.routeCurrent()) {
            this.stage?.('节点重新建立');
            return await this.open(context, base, visible, message, deadline, undefined, true);
          }
          throw this.interrupted('私网连接超时');
        }
        if (status !== 'starting') { startingOnly = false; }
        if (status === 'resuming') { message('正在核对私网连接…'); }
        else if (status === 'login') { this.stage?.('等待授权'); message('login'); }
        else if (status === 'dialing') {
          if (previous !== status) { this.stage?.('尝试连接电脑'); message('正在连接电脑的私网 HTTPS 服务…'); }
        }
        else if (status === 'offline') { throw this.interrupted('无法连接电脑，请检查 Tailscale 在线状态和 Serve 设置'); }
        else if (status === 'missing') { throw new Error('私网中找不到该电脑，请核对账号、域名与访问权限'); }
        else if (status === 'storage' || status.startsWith('storage:')) {
          if (status === 'storage' && visible()) {
            this.failedBase = base;
            this.failedRevision = this.revision();
          }
          throw this.storageError(status);
        }
        else if (status === 'unavailable') { throw new Error('此安装包缺少 Tailscale 组件'); }
        else if (!status.startsWith('ready:') && status !== 'starting' && !(status === 'parked' && this.granting)) { throw new Error('私网连接失败，请检查网络后重试'); }
        // Observe only local state. Connecting to the selected host and
        // validating its current peer map remain owned by the Go probe.
        previous = status;
        await this.wait(revision, reuse ? Math.min(resumeUntil, deadline) : deadline, reuse || status === 'dialing' ? 50 :
          status === 'starting' && Date.now() < fastStart ? 100 : 350);
        // The Go startup deadline already bounds browser authorization.
        // While hidden wait for the ability event, without a polling timer.
        if (current() && this.granting && this.parked) {
          await new Promise<void>(resolve => { this.waitingLogin = resolve; });
        }
        if (!current() || (!visible() && !this.granting)) { return false; }
        revision = this.revision();
        status = native.privateNet('status');
      }
      if (current()) { throw this.interrupted('私网连接超时'); }
      return false;
    } finally {
      if (current() && !this.connected(base)) { this.stop(); }
    }
  }
}
