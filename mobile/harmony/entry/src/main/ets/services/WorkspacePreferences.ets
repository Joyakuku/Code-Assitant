import { util } from '@kit.ArkTS';
import { OfflineArchive, ArchiveObject, ArchiveAccount } from './OfflineArchive';
import { ReadingStyle } from './ArchiveReader';
import { NativePreferences } from './NativePreferences';

export type DisplayValues = Record<string, string>;

// Display values come from the verified local archive. They cannot choose a host,
// grant capabilities, select a session or identify the owner of a draft.
export class WorkspacePreferences {
  static readonly groups: string[] = ['通用', '外观', '电脑与连接', '应用管理',
    '账号与中转', '通知', '数据与存储', '服务商额度', '关于'];
  static readonly quotaIndex: number = WorkspacePreferences.groups.indexOf('服务商额度');
  static readonly storageIndex: number = WorkspacePreferences.groups.indexOf('数据与存储');
  static columns(width: number, scale: number): number {
    if (!Number.isFinite(width) || !Number.isFinite(scale) || width < 600 || scale <= 0 || scale > 1.35) { return 0; }
    return Math.min(208, Math.max(168, Math.floor(width / 4), Math.ceil(scale * 96 + 48)));
  }
  static allowed(key: string, value: string): boolean {
    if (typeof value !== 'string') { return false; }
    if (key === 'background') { return ['off', 'smart', 'always'].includes(value); }
    if (key === 'startup') { return ['recent', 'empty'].includes(value); }
    if (['connect', 'preview', 'wrapBlocks', 'expandActivities'].includes(key)) { return value === 'on' || value === 'off'; }
    if (key === 'theme') { return ['system', 'light', 'dark'].includes(value); }
    return key === 'fontSize' && ReadingStyle.validSize(value);
  }
  static bytes(size: number): string {
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'];
    let index = 0;
    while (size >= 1024 && index < units.length - 1) { size /= 1024; index++; }
    return size.toFixed(index ? 1 : 0) + ' ' + units[index];
  }
  private origin: string;
  private owner: ArchiveAccount;
  private current: () => boolean;
  private archive: OfflineArchive;
  private theme: (mode: string) => void;
  private native: NativePreferences | null;
  constructor(base: string, owner: ArchiveAccount, current: () => boolean, archive: OfflineArchive,
    theme: (mode: string) => void, native: NativePreferences | null = null) {
    this.native = native;
    this.origin = base; this.owner = owner; this.current = current; this.archive = archive; this.theme = theme;
  }
  // Release the UI on a stalled local operation. A timed-out write is never
  // retried here. Serial ordering ensures later reads see its actual outcome.
  private async bounded(work: () => Promise<Object | null>): Promise<Object | null> {
    let timer: number = -1;
    try {
      const deadline = new Promise<Object | null>((_resolve, reject) => {
        timer = setTimeout(() => reject(new Error('工作台响应超时')), 4000);
      });
      return await Promise.race([this.archive.serial(work), deadline]);
    } finally { clearTimeout(timer); }
  }
  private async source(): Promise<ArchiveObject> {
    const account = await this.archive.current(this.owner);
    if (!this.current() || account.revision !== this.owner.revision) { throw new Error('电脑已切换'); }
    const route = await this.archive.forAddress(this.origin);
    if (!this.current() || !route || route.id !== account.id || route.epoch !== account.epoch) {
      throw new Error('电脑已切换');
    }
    const raw = await this.archive.appearance(account);
    if (!this.current()) { throw new Error('电脑已切换'); }
    return raw;
  }
  private async project(raw: ArchiveObject): Promise<DisplayValues> {
    const prior = ReadingStyle.archived(raw);
    const values: DisplayValues = { 'fontSize': prior['fontSize'] || '17', 'theme': prior['theme'] || 'system' };
    const rows = await this.archive.db.rows('SELECT mode,format,account,epoch FROM startup_preferences WHERE address=?', [this.origin]);
    const row = rows[0];
    values['startup'] = !row || row[1] === 1 && row[2] === this.owner.id && row[3] === this.owner.epoch &&
      row[0] === 'recent' ? 'recent' : 'empty';
    values['wrapBlocks'] = prior['wrapBlocks'] || 'off';
    values['expandActivities'] = prior['expandActivities'] || 'off';
    if (this.native) {
      values['background'] = this.native.backgroundMode();
      for (const name of ['connect', 'preview']) {
        values[name] = this.native.recoveryUnconfirmed(name) ? '' : this.native.enabled(name) ? 'on' : 'off';
      }
    }
    if (!this.current()) { throw new Error('连接已变化'); }
    return values;
  }
  async read(): Promise<DisplayValues> {
    const values = await this.bounded(async () => this.project(await this.source())) as DisplayValues;
    if (!this.current()) { throw new Error('登录已变化'); }
    this.theme(values['theme']);
    return values;
  }
  private async save(raw: ArchiveObject): Promise<void> {
    const text = JSON.stringify(raw);
    if (!this.current() || new util.TextEncoder().encodeInto(text).byteLength > 65536) { throw new Error('无法保存偏好'); }
    const rows = await this.archive.db.rows('SELECT ' + OfflineArchive.appearanceColumn + ' FROM appearance v WHERE v.account=?', [this.owner.id]);
    if (rows.length) {
      if (typeof rows[0][0] !== 'string') { throw new Error('原偏好超出大小限制'); }
      const previous = JSON.parse(rows[0][0] as string) as ArchiveObject;
      if (!previous || typeof previous !== 'object' || Array.isArray(previous)) { throw new Error('原偏好无法核对'); }
    }
    if (!this.current()) { throw new Error('电脑已切换'); }
    await this.archive.db.run('INSERT OR REPLACE INTO appearance(account,content) VALUES(?,?)', [this.owner.id, text]);
  }
  async change(key: string, expected: string, value: string): Promise<string> {
    if (!this.current() || !WorkspacePreferences.allowed(key, value)) { return 'blocked'; }
    if (key === 'connect' || key === 'preview') {
      const native = this.native;
      if (!native || !['on', 'off'].includes(expected) || native.recoveryUnconfirmed(key)) { return 'blocked'; }
      await this.bounded(async () => this.source());
      if (!this.current() || native.recoveryUnconfirmed(key) || native.enabled(key) !== (expected === 'on')) { return 'blocked'; }
      await native.setEnabled(key, expected === 'on', value === 'on');
      return this.current() ? 'applied' : 'unknown';
    }
    if (key === 'background') {
      // The authenticated workspace can edit this device option. Neither a
      // server display preference nor an imported archive can supply it.
      const native = this.native;
      if (!native) { return 'blocked'; }
      await this.bounded(async () => this.source());
      if (!this.current() || native.backgroundMode() !== expected) { return 'blocked'; }
      await native.setBackgroundMode(expected, value);
      return this.current() ? 'applied' : 'unknown';
    }
    return await this.bounded(async () => {
      const raw = await this.source(), values = await this.project(raw);
      if (!this.current() || values[key] !== expected) { return 'blocked'; }
      if (key === 'startup') {
        await this.archive.startupMode(this.owner, this.origin, value, true);
      } else {
        // Update only the selected field. Retired keys and foreign data stay inert and intact.
        const local = raw['nativeDisplay'] as ArchiveObject;
        if (local !== undefined && (!local || typeof local !== 'object' || Array.isArray(local))) { return 'blocked'; }
        const display: ArchiveObject = local || {};
        display[key] = value;
        raw['nativeDisplay'] = display;
        await this.save(raw);
      }
      return this.current() ? 'applied' : 'unknown';
    }) as string;
  }
  // A launch preview is disposable. Clearing it never touches a conversation,
  // its drafts or the display/notification preferences of any computer.
  async clearLaunchPreview(): Promise<string> {
    if (!this.current()) { return 'blocked'; }
    return await this.bounded(async () => {
      await this.archive.transaction(async () => {
        await this.source();
        const account = this.owner;
        const parameters: (string | number)[] = [this.origin, account.id, account.epoch, account.revision];
        await this.archive.db.run('DELETE FROM launch_pages WHERE address=? AND account=? AND epoch=? AND revision=?', parameters);
        await this.archive.db.run('DELETE FROM startup_candidates WHERE address=? AND account=? AND epoch=? AND revision=?', parameters);
        if (!this.current()) { throw new Error('电脑已切换'); }
      });
      return this.current() ? 'applied' : 'unknown';
    }) as string;
  }
  async resetDisplay(expected: DisplayValues): Promise<string> {
    const native = this.native;
    if (!native || !this.current()) { return 'blocked'; }
    const defaults: DisplayValues = { 'startup': 'recent', 'fontSize': '17', 'theme': 'system', 'wrapBlocks': 'off',
      'expandActivities': 'off', 'background': 'smart', 'connect': 'on', 'preview': 'on' };
    const result = await this.bounded(async () => {
      let written = false;
      await this.archive.transaction(async () => {
        const raw = await this.source(), values = await this.project(raw);
        const local = raw['nativeDisplay'] as ArchiveObject;
        if (!this.current() || (local !== undefined && (!local || typeof local !== 'object' || Array.isArray(local))) ||
            Object.keys(defaults).some((key: string) => !values[key] || values[key] !== expected[key])) { return; }
        const display: ArchiveObject = local || {};
        for (const key of ['fontSize', 'theme', 'wrapBlocks', 'expandActivities']) { display[key] = defaults[key]; }
        raw['nativeDisplay'] = display;
        await this.save(raw);
        if (values['startup'] !== defaults['startup']) {
          await this.archive.startupMode(this.owner, this.origin, defaults['startup'], true);
        }
        if (!this.current()) { throw new Error('电脑已切换'); }
        written = true;
      });
      return written;
    });
    if (!result) { return 'blocked'; }
    // Device preferences have their own compare-and-set stores. Stop at the
    // first changed or unconfirmed field. No compensating or replayed writes.
    try {
      for (const key of ['background', 'preview', 'connect']) {
        if (!this.current()) { return 'partial'; }
        if (defaults[key] !== expected[key] && await this.change(key, expected[key], defaults[key]) !== 'applied') {
          return 'partial';
        }
      }
      const actual = await this.read();
      return Object.keys(defaults).every((key: string) => actual[key] === defaults[key]) ? 'applied' : 'partial';
    } catch { return 'partial'; }
  }
  // Manual unread is local to the authenticated computer and account.
  async unread(key: string = '', marked: boolean = false): Promise<string[]> {
    return await this.bounded(async () => {
      const raw = await this.source(), stored = raw['nativeUnread'];
      const keys = Array.isArray(stored) ? (stored as string[]).filter((entry: string) => typeof entry === 'string') : [];
      if (key && keys.includes(key) !== marked) {
        if (marked) { keys.push(key); } else { keys.splice(keys.indexOf(key), 1); }
        raw['nativeUnread'] = keys;
        await this.save(raw);
      }
      return keys;
    }) as string[];
  }
  private hidden(raw: ArchiveObject): string[] {
    const stored = raw['nativeHidden'] as string[];
    return Array.isArray(stored) ? stored.filter((id: string) => typeof id === 'string') : [];
  }
  async hiddenApplications(): Promise<string[]> {
    return await this.bounded(async () => this.hidden(await this.source())) as string[];
  }
  async changeApplicationIcon(id: string, name: string, expected: boolean): Promise<boolean> {
    if (!id || !name || !this.current()) { return false; }
    return await this.bounded(async () => {
      const raw = await this.source(), hidden = this.hidden(raw);
      if (hidden.includes(id) === expected) { return false; }
      raw['nativeHidden'] = expected ? hidden.concat([id]) : hidden.filter((key: string) => key !== id);
      await this.save(raw);
      return this.current();
    }) === true;
  }
  async deliveryIdle(): Promise<boolean> { return this.current(); }
  async siteBytes(active: () => boolean): Promise<number | null> {
    if (!active() || !this.current()) { return null; }
    // Only count this account's settings. The old browser quota is unrelated.
    const rows = await this.bounded(async () => {
      await this.source();
      return this.archive.db.rows('SELECT length(CAST(content AS BLOB)) FROM appearance WHERE account=?', [this.owner.id]);
    }) as number[][];
    const bytes = rows.length ? rows[0][0] : 0;
    return active() && this.current() && Number.isSafeInteger(bytes) && bytes >= 0 ? bytes : null;
  }
}
