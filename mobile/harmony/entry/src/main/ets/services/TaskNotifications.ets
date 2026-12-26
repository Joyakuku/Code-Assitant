import { common, wantAgent, bundleManager } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { ArchiveAccount, ArchiveObject } from './OfflineArchive';
import { GatewayHttp } from './GatewayHttp';
import { DeviceBinding } from './DeviceBinding';
import { GatewayUrl } from './GatewayUrl';
import { Digest } from './Digest';

class DeliveryNote {
  label: string;
  result: string = '投递未确认';
  constructor(kind: string) {
    this.label = kind === 'request' ? '请求处理' : kind === 'completion' ? '运行完成' :
      kind === 'attention' ? '运行异常' : kind === 'security' ? '安全提醒' : kind === 'address' ? '入口通知' : '任务提醒';
  }
}

/** A foreground-only receiver. It never registers a cloud push or starts a task. */
export class TaskNotifications {
  private journal: DeliveryNote[] = [];
  private preparing: Set<string> = new Set();
  report(): string {
    return this.journal.map((item: DeliveryNote) => item.label + ' · ' + item.result).join('\n');
  }
  permission(): boolean | null {
    try { return notificationManager.isNotificationEnabledSync(); } catch { return null; }
  }

  private prefs: preferences.Preferences | null = null;
  private context: common.UIAbilityContext | null = null;
  private http: GatewayHttp = new GatewayHttp(75000);
  private changes: GatewayHttp = new GatewayHttp(3600000);
  private generation: number = 0;
  private settingRevision: number = 0;
  private watchdog: number = -1;
  private timer: number = -1;
  private foreground: boolean = true;
  private base: string = '';
  private cookie: string = '';
  private identity: string = '';
  private gateway: string = '';
  private archiveGateway: string = '';
  private account: ArchiveAccount | null = null;
  private key(): string { return (this.account ? 'direct:' + this.account.gateway + ':' + this.account.identity : this.base); }
  async init(context: common.UIAbilityContext): Promise<void> {
    this.context = context; this.prefs = await preferences.getPreferences(context, 'bridge_task_notifications');
  }
  enabled(): boolean { return !!this.base && this.prefs?.getSync('enabled:' + this.key(), false) === true; }
  async enable(value: boolean): Promise<void> {
    if (!this.context || !this.prefs || !this.base) { throw new Error('请先登录电脑网关'); }
    const revision = ++this.settingRevision, key = this.key(), cookie = this.cookie;
    const current = (): boolean => revision === this.settingRevision && !!this.base && this.key() === key &&
      cookie === this.cookie && DeviceBinding.cookies(this.base) === cookie;
    if (!current()) { throw new Error('通知账号已变化'); }
    if (value) {
      await notificationManager.requestEnableNotification(this.context);
      if (!current()) { throw new Error('通知账号已变化'); }
      const allowed = await notificationManager.isNotificationEnabled();
      if (!current()) { throw new Error('通知账号已变化'); }
      if (allowed !== true) { throw new Error('系统通知权限已关闭'); }
    }
    if (!current()) { throw new Error('通知账号已变化'); }
    this.prefs.putSync('enabled:' + key, value);
    await this.prefs.flush();
    if (current()) { this.restart(); }
  }
  configure(account: ArchiveAccount, base: string, cookie: string, gateway: string = account.gateway): void {
    if (this.base === base && this.cookie === cookie && this.identity === account.identity &&
      this.archiveGateway === account.gateway && this.gateway === gateway && this.account?.epoch === account.epoch) { return; }
    this.settingRevision++;
    if (this.identity !== account.identity || this.archiveGateway !== account.gateway ||
        this.account?.epoch !== account.epoch) { this.journal = []; }
    this.account = account;
    const key = 'direct:' + account.gateway + ':' + account.identity;
    if (this.prefs?.getSync('enabled:' + key, '') === '') {
      this.prefs?.putSync('enabled:' + key, this.prefs?.getSync('enabled:' + base, false) === true); this.prefs?.flush().catch(() => {});
    }
    this.base = base; this.cookie = cookie; this.identity = account.identity; this.gateway = gateway; this.archiveGateway = account.gateway; this.restart();
  }
  recover(): void { this.restart(); }
  route(key: string): ArchiveObject | null {
    if (!/^[a-f0-9]{64}$/.test(key)) { return null; }
    try { return JSON.parse(this.prefs?.getSync('route:' + key, '') as string) as ArchiveObject; } catch { return null; }
  }
  detach(): void { this.journal = []; this.settingRevision++; this.stop(); this.base = ''; this.cookie = ''; this.identity = ''; this.account = null; }
  visibility(foreground: boolean): void { if (this.foreground !== foreground) { this.foreground = foreground; this.restart(); } }
  private stop(): void { this.generation++; clearTimeout(this.watchdog); this.watchdog = -1; clearTimeout(this.timer); this.timer = -1; this.http.cancel(); this.changes.cancel(); }
  private current(generation: number): boolean {
    if (!this.base || !this.cookie) { return false; }
    return generation === this.generation && this.foreground && this.enabled() && DeviceBinding.cookies(this.base) === this.cookie;
  }
  private restart(): void {
    this.stop(); const generation = this.generation;
    if (this.current(generation)) { this.subscribe(generation, 1).catch(() => {}); }
  }
  private async checkpoint(binding: string): Promise<ArchiveObject> {
    try {
      const raw = this.prefs?.getSync('checkpoint:' + this.key(), '') as string;
      const saved = JSON.parse(raw) as ArchiveObject;
      if (saved['binding'] === binding && typeof saved['streamId'] === 'string' && (saved['streamId'] as string).length <= 128 &&
        Number.isSafeInteger(saved['cursor']) && (saved['cursor'] as number) >= 0) { return saved; }
    } catch {}
    return { 'binding': binding, 'streamId': '', 'cursor': 0 };
  }
  private async save(checkpoint: ArchiveObject, generation: number): Promise<void> {
    if (!this.current(generation) || !this.prefs) { throw new Error('通知连接已变化'); }
    this.prefs.putSync('checkpoint:' + this.key(), JSON.stringify(checkpoint)); await this.prefs.flush();
  }
  private async post(stream: string, event: ArchiveObject, generation: number): Promise<void> {
    if (!this.context || !this.current(generation)) { throw new Error('通知连接已变化'); }
    if (event['kind'] === 'appUpdate') { return; }
    const messageId = await Digest.sha256(new util.TextEncoder().encodeInto(JSON.stringify([this.gateway, this.identity, stream, event['sequence']])));
    if (!this.current(generation)) { return; }
    // A rejected acknowledgement or a lost checkpoint must never publish
    // the same opaque event twice. The route is already bounded and scoped.
    if (this.preparing.has(messageId)) { throw new Error('通知记录正在核对'); }
    if (this.route(messageId)?.['attempted'] === true) { return; }
    const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    const thread = typeof event['threadId'] === 'string' ? event['threadId'] as string : '';
    const host = typeof event['host'] === 'string' ? event['host'] as string : 'local';
    if (thread) { GatewayUrl.chat(this.base, thread, host); }
    const agent = await wantAgent.getWantAgent({ wants: [{ bundleName: info.name, abilityName: 'EntryAbility', parameters: { 'bridgeNotification': messageId } }],
      operationType: wantAgent.OperationType.START_ABILITY, requestCode: parseInt(messageId.slice(0, 7), 16), wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG] });
    if (!this.current(generation)) { return; }
    if (this.preparing.has(messageId)) { throw new Error('通知记录正在核对'); }
    if (this.route(messageId)?.['attempted'] === true) { return; }
    const prefs = this.prefs;
    if (!prefs) { throw new Error('通知记录暂时无法保存'); }
    this.preparing.add(messageId);
    try {
      const keys = JSON.parse(prefs.getSync('routes', '[]') as string) as string[];
      const next = [messageId, ...keys.filter(key => key !== messageId)];
      for (const key of next.slice(64)) { prefs.deleteSync('route:' + key); }
      prefs.putSync('routes', JSON.stringify(next.slice(0, 64)));
      prefs.putSync('route:' + messageId, JSON.stringify({ 'base': this.base, 'gateway': this.archiveGateway,
        'epoch': this.account?.epoch, 'identity': this.identity, 'thread': thread, 'host': host, 'attempted': true }));
      await prefs.flush();
      if (!this.current(generation)) {
        // No call was made. Leave a still-unseen event available on resume.
        prefs.deleteSync('route:' + messageId); await prefs.flush(); return;
      }
    } catch {
      prefs.deleteSync('route:' + messageId); throw new Error('通知记录暂时无法保存');
    } finally { this.preparing.delete(messageId); }
    const note = new DeliveryNote(String(event['kind'] || ''));
    this.journal.unshift(note); if (this.journal.length > 64) { this.journal.pop(); }
    if (this.permission() === false) { note.result = '系统未接受'; return; }
    try {
      await notificationManager.publish({ id: parseInt(messageId.slice(0, 7), 16), label: messageId, appMessageId: messageId,
        notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION, tapDismissed: true, isAlertOnce: true, wantAgent: agent,
        content: { notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: { title: String(event['title'] || '任务提醒').slice(0, 160), text: String(event['body'] || '电脑任务有新进展').slice(0, 600) } } });
      note.result = '已提交系统';
    } catch {
      // An exception alone cannot distinguish a refused publication from a
      // missing acknowledgement. Only explicit permission denial is final.
      if (this.permission() === false) { note.result = '系统未接受'; }
    }
  }
  private async subscribe(generation: number, backoff: number): Promise<void> {
    if (!this.current(generation)) { return; }
    let dirty = false, reading = false, line = '', bodyFailed = false, invalid = false;
    let frame = false, changed = false, watching = false;
    const arm = (): void => {
      clearTimeout(this.watchdog);
      this.watchdog = setTimeout(() => {
        if (watching && generation === this.generation) { watching = false; this.changes.cancel(); }
      }, 35000);
    };
    const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
    const refresh = async (): Promise<void> => {
      dirty = true;
      if (reading) { return; }
      reading = true;
      try {
        while (dirty && this.current(generation)) {
          dirty = false; await this.receive(generation); backoff = 1;
        }
      } catch { bodyFailed = true; if (watching && this.current(generation)) { this.changes.cancel(); } }
      finally { reading = false; }
    };
    try {
      const proof = await this.http.json(this.base, '/api/auth', this.cookie) as ArchiveObject;
      const sync = proof['sessionSync'] as ArchiveObject;
      if (!this.current(generation) || proof['authenticated'] !== true) { return; }
      if (sync?.['version'] !== 1 || sync['gatewayId'] !== this.gateway || sync['identity'] !== this.identity) { return; }
      watching = true; arm();
      const result = await this.changes.request(this.base, '/api/updates', this.cookie, 1024 * 1024, chunk => {
        if (!watching || !this.current(generation) || bodyFailed) { throw new Error('通知连接已变化'); }
        // RCP supplies body chunks before the final HTTP status. Error pages
        // must not hide a definite capability or authentication response.
        if (invalid) { return; }
        for (const char of decoder.decodeToString(new Uint8Array(chunk))) {
          if (char !== '\n') {
            if (line.length >= 128) { invalid = true; return; }
            line += char;
          } else {
            if (line.endsWith('\r')) { line = line.slice(0, -1); }
            if (line === 'data: changed') { frame = true; changed = true; }
            else if (line === ': heartbeat') { frame = true; }
            else if (line.startsWith(':')) { line = ''; continue; }
            else if (line) { invalid = true; return; }
            else if (frame) {
              arm();
              if (changed) { refresh().catch(() => {}); }
              frame = false; changed = false;
            }
            line = '';
          }
        }
      });
      if ([401, 403, 426].includes(result.status)) { return; }
      if ([404, 405, 501].includes(result.status)) { this.poll(generation).catch(() => {}); return; }
    } catch (error) {
      const message = (error as Error).message;
      if (message === GatewayHttp.UPGRADE || /^网关请求失败 (401|403)$/.test(message)) { return; }
    }
    finally {
      watching = false;
      if (generation === this.generation) { clearTimeout(this.watchdog); this.watchdog = -1; }
    }
    if (this.current(generation)) {
      this.timer = setTimeout(() => { this.subscribe(generation, Math.min(30, backoff * 2)).catch(() => {}); }, backoff * 1000);
    }
  }

  private async poll(generation: number): Promise<void> {
    if (!this.current(generation)) { return; }
    let delay = 3000;
    try { delay = await this.receive(generation, true); }
    catch (error) { if (error instanceof Error && /^网关请求失败 (401|403)$/.test(error.message)) { return; } }
    if (this.current(generation)) {
      this.timer = setTimeout(() => { this.poll(generation).catch(() => {}); }, delay);
    }
  }

  private async receive(generation: number, legacy: boolean = false): Promise<number> {
      const binding = await Digest.sha256(new util.TextEncoder().encodeInto(this.key()));
      if (!this.current(generation)) { return 0; }
      const checkpoint = await this.checkpoint(binding), stream = checkpoint['streamId'] as string;
      if (!this.current(generation)) { return 0; }
      const revision = checkpoint['revision'] as string;
      const waiting = legacy && !!stream && /^[a-f0-9]{32}$/.test(revision || '');
      const query = '?after=' + checkpoint['cursor'] + (waiting ? '&wait=60&streamId=' + encodeURIComponent(stream) + '&revision=' + revision : '');
      const started = Date.now();
      const data = await this.http.json(this.base, '/api/mobile/events' + query, this.cookie) as ArchiveObject;
      if (!this.current(generation)) { return 0; }
      if (typeof data['streamId'] !== 'string' || !(data['streamId'] as string).length || (data['streamId'] as string).length > 128 ||
        !Number.isSafeInteger(data['cursor']) || (data['cursor'] as number) < 0 || !Array.isArray(data['events'])) { throw new Error('无效通知快照'); }
      const same = stream === data['streamId']; let previous = checkpoint['cursor'] as number;
      if (same && (data['cursor'] as number) < previous) { throw new Error('通知游标倒退'); }
      if (same && data['enabled'] === true && this.enabled()) {
        for (const event of data['events'] as ArchiveObject[]) {
          const sequence = event['sequence'] as number;
          if (!Number.isSafeInteger(sequence) || sequence <= previous || sequence > (data['cursor'] as number)) { throw new Error('无效通知顺序'); }
          if (event['unread'] !== false) { await this.post(stream, event, generation); }
          previous = sequence; await this.save({ 'binding': binding, 'streamId': stream, 'cursor': sequence }, generation);
        }
      }
      // First use and stream replacement establish a baseline, never replay old alerts.
      await this.save({ 'binding': binding, 'streamId': data['streamId'], 'cursor': data['cursor'],
        'revision': data['enabled'] === true && data['longPoll'] === 60 ? data['revision'] || '' : '' }, generation);
      return waiting ? Math.max(250, 1000 - (Date.now() - started)) : 3000;
  }
}
