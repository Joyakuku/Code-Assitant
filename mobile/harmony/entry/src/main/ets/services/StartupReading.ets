import { Digest } from './Digest';
import { util } from '@kit.ArkTS';
import { DeviceBinding } from './DeviceBinding';
import { ArchiveAccount, ArchiveObject, OfflineArchive } from './OfflineArchive';
import { ReadingPage, ReadingRoute, ReadingStyle, ReadingRow } from './ArchiveReader';
import { ReaderSnapshot, SessionTarget, StartupPreview } from './OnlineReader';

// Only a verified archive snapshot can establish that no launch record
// exists. A route without a chat carries no display or editor authority.
class LaunchRecord {
  owner: ArchiveAccount;
  session: string;
  chat: LocalChat | null;
  constructor(owner: ArchiveAccount, session: string, chat: LocalChat | null = null) {
    this.owner = owner; this.session = session; this.chat = chat;
  }
}

// The encrypted first screen is a display-only projection, never an
// OnlineReader parent or a source of write grants. The displayed key must be
// confirmed in the live directory before resuming the same conversation.
export class LocalChat {
  // One disposable display page per route. The SQL byte limit also
  // accommodates three UTF-8 bytes per serialized UTF-16 unit.
  private static readonly textLimit: number = 131072;
  private static readonly jsonLimit: number = 163840;
  owner: ArchiveAccount;
  page: ReadingPage;
  constructor(owner: ArchiveAccount, page: ReadingPage) { this.owner = owner; this.page = page; }
  private static sameOwner(owner: ArchiveAccount, account: ArchiveAccount): boolean {
    return owner.status === 'valid' && account.status === 'valid' && account.id === owner.id && account.epoch === owner.epoch &&
      account.revision === owner.revision && account.identity === owner.identity && account.gateway === owner.gateway;
  }
  matches(account: ArchiveAccount): boolean { return LocalChat.sameOwner(this.owner, account); }
  private static permitted(session: string, display: ArchiveObject): boolean {
    const target = new SessionTarget(session);
    const hidden = display['nativeHidden'];
    return target.host === 'local' && ['codex', 'deepseek'].includes(target.entry) &&
      (hidden === undefined || (Array.isArray(hidden) && !(hidden as string[]).includes(target.entry)));
  }
  private static validStamp(stamp: number): boolean {
    return Number.isSafeInteger(stamp) && stamp > 0 && stamp <= Date.now();
  }
  private static activity(row: ReadingRow): boolean {
    if (!row.key || row.truncated) { return false; }
    if (row.role === 'process') { return true; }
    if (row.role === 'assistant') { return !!row.text.trim() && (row.phase === 'commentary' || !row.completed); }
    return ['activity', 'event', 'tool', 'reasoning', 'command'].includes(row.role) &&
      (!!row.text.trim() || !!row.toolName || !!row.activityType || row.command || !!row.changes?.length);
  }
  // The session key alone cannot distinguish a replaced writer or runtime.
  // Persist only a comparison value, never the grant or its input fields.
  static async editorScope(proof: ReaderSnapshot): Promise<string> {
    if (!proof.canCompose || proof.denied || proof.sideParent || proof.temporary || !proof.directory ||
        !proof.verifiedSession || proof.verifiedSession !== proof.page?.session ||
        !/^[a-f0-9]{64}$/.test(proof.writerScope) ||
        !/^[a-f0-9]{64}$/.test(proof.draftGateway) || !/^[a-f0-9]{64}$/.test(proof.draftAccount)) { return ''; }
    const scope = JSON.stringify([proof.verifiedSession, proof.directory, proof.draftGateway, proof.draftAccount, proof.writerScope]);
    return await Digest.sha256(new util.TextEncoder().encodeInto(scope));
  }
  private static async allowed(archive: OfflineArchive, account: ArchiveAccount, base: string): Promise<boolean> {
    const owner = await archive.forAddress(base);
    if (!owner || !LocalChat.sameOwner(owner, account)) { return false; }
    const rows = await archive.db.rows('SELECT account,epoch,mode,format FROM startup_preferences WHERE address=?', [base]);
    return !rows.length || (rows.length === 1 && rows[0][0] === account.id && rows[0][1] === account.epoch &&
      rows[0][2] === 'recent' && rows[0][3] === 1);
  }
  static async save(archive: OfflineArchive, account: ArchiveAccount, base: string, proof: ReaderSnapshot,
    current: () => boolean, visible: ReadingRow[] = []): Promise<void> {
    const page = proof.page;
    if (!page || !current() || proof.denied || proof.temporary || proof.sideParent || page.session !== proof.verifiedSession ||
        !page.session || page.cursor || page.gaps || !LocalChat.validStamp(page.synced) || account.status !== 'valid' ||
        !LocalChat.permitted(page.session, {})) { return; }
    const rows: ArchiveObject[] = [];
    let size = 0;
    let sawBodyCandidate = false, activity = false;
    for (let i = page.rows.length - 1; i >= 0 && rows.length < 10; i--) {
      const row = page.rows[i];
      if (row.response || row.questionMirror || row.turnError) { continue; }
      if (!(row.originalQuestion || (row.role === 'assistant' && row.phase === 'final_answer' && row.completed))) {
        activity = activity || LocalChat.activity(row); continue;
      }
      sawBodyCandidate = true;
      if (!row.key || !row.text.trim() || row.truncated || size + row.text.length > LocalChat.textLimit) { break; }
      size += row.text.length;
      const index = visible.findIndex((part: ReadingRow) => part === row || part.original === row);
      const before = index > 0 ? visible[index - 1] : null;
      const summary = before?.role === 'turnSummary' && row.role === 'assistant' ? before : null;
      rows.unshift({ 'key': row.key, 'role': row.role, 'text': row.text, 'order': i,
        'clock': row.role === 'user' ? row.messageTime : '', 'actions': index >= 0 && !!row.answer,
        'elapsed': summary?.text || '', 'disclosure': !!summary && !summary.timingOnly } as ArchiveObject);
    }
    let content = '';
    if (rows.length) {
      const snapshot: ArchiveObject = { 'id': page.session, 'rows': rows, 'title': page.title.slice(0, 100) };
      const owner = await LocalChat.editorScope(proof).catch(() => '');
      if (owner) { snapshot['editorScope'] = 'v2:' + owner; }
      content = JSON.stringify(snapshot);
      // Escapes in an older message must not evict a usable newer answer.
      while (rows.length && content.length > LocalChat.jsonLimit) {
        rows.shift();
        content = rows.length ? JSON.stringify(snapshot) : '';
      }
    } else if (!sawBodyCandidate && activity) {
      content = JSON.stringify({ 'routeV1': page.session } as ArchiveObject);
    }
    await archive.serial(async () => {
      if (!current() || !await LocalChat.allowed(archive, account, base) || !current()) { return false; }
      await archive.transaction(async () => {
        if (!current()) { throw new Error('启动选择已变化'); }
        if (!content) {
          await archive.db.run('DELETE FROM launch_pages WHERE address=?', [base]);
        } else {
          // Avoid rewriting an identical encrypted body or routing key.
          await archive.db.run('INSERT INTO launch_pages(address,account,epoch,revision,synced,content) VALUES(?,?,?,?,?,?) ' +
            'ON CONFLICT(address) DO UPDATE SET account=excluded.account,epoch=excluded.epoch,revision=excluded.revision,' +
            'synced=excluded.synced,content=excluded.content WHERE launch_pages.account<>excluded.account OR ' +
            'launch_pages.epoch<>excluded.epoch OR launch_pages.revision<>excluded.revision OR launch_pages.content<>excluded.content',
            [base, account.id, account.epoch, account.revision, page.synced, content]);
        }
        if (!current()) { throw new Error('启动选择已变化'); }
      });
      return true;
    });
  }
  static async load(archive: OfflineArchive, ready: Promise<boolean>, base: string, current: () => boolean): Promise<LocalChat | null> {
    const record = await LocalChat.read(archive, ready, base, current);
    return record?.chat || null;
  }
  // null blocks automatic selection. Only an owner-checked empty snapshot
  // may return '' and let a single visible app keep its default behaviour.
  static async locate(archive: OfflineArchive, ready: Promise<boolean>, base: string, current: () => boolean,
    account: ArchiveAccount, reading: ArchiveAccount): Promise<string | null> {
    if (!LocalChat.sameOwner(account, reading)) { return null; }
    const record = await LocalChat.read(archive, ready, base, current);
    return record && LocalChat.sameOwner(record.owner, account) && LocalChat.sameOwner(record.owner, reading) ?
      record.session : null;
  }
  private static async read(archive: OfflineArchive, ready: Promise<boolean>, base: string,
    current: () => boolean): Promise<LaunchRecord | null> {
    try {
      if (!current()) { return null; }
      // The asset store does not depend on the archive. Neither result can
      // publish a page by itself, even if the original cookie still exists.
      const revision = DeviceBinding.revision;
      const pending = DeviceBinding.load(base).catch(() => null);
      if (!await ready || !current()) { return null; }
      const binding = await pending;
      const active = (): boolean => !!binding && current() && revision === DeviceBinding.revision &&
        DeviceBinding.credential(DeviceBinding.cookies(base), binding.name)?.token === binding.token;
      if (!active()) { return null; }
      const record = await archive.serial(async () => {
        if (!active()) { return null; }
        const launch = await archive.launch(base);
        if (!active() || !launch) { return null; }
        const account = archive.accountRow(launch);
        if (account.status !== 'valid') { return null; }
        const display = OfflineArchive.decodeAppearance(launch[9]);
        let data: ArchiveObject | null = null;
        let layout: ArchiveObject[] = [];
        let editorScope = '';
        const hasPage = launch[10], hasCandidate = launch[11];
        if (hasPage === 1) {
          const stamp = launch[7];
          if (typeof stamp !== 'number' || !LocalChat.validStamp(stamp)) { return null; }
          const content = launch[8];
          if (typeof content !== 'string' || content.length > LocalChat.jsonLimit) { return null; }
          const raw = JSON.parse(content) as ArchiveObject;
          const route = raw['routeV1'];
          if (route !== undefined) {
            if (typeof route !== 'string' || JSON.stringify({ 'routeV1': route } as ArchiveObject) !== content ||
                !LocalChat.permitted(route, display)) { return null; }
            return new LaunchRecord(account, route);
          }
          const rows = raw['rows'] as ArchiveObject[];
          if (!Array.isArray(rows) || !rows.length || rows.length > 10 || typeof raw['id'] !== 'string' ||
              typeof raw['title'] !== 'string' || (raw['title'] as string).length > 100 || rows.some((row: ArchiveObject) => !row || typeof row['key'] !== 'string' ||
                !row['key'] || typeof row['text'] !== 'string' || !(row['text'] as string).trim() ||
                !['assistant', 'user'].includes(row['role'] as string)) ||
              rows.reduce((sum: number, row: ArchiveObject) => sum + (row['text'] as string).length, 0) > LocalChat.textLimit) { return null; }
          if (new Set(rows.map((row: ArchiveObject) => row['key'] as string)).size !== rows.length) { return null; }
          layout = rows;
          const owner = raw['editorScope'];
          // Older pages remain readable but their bare digest omitted the writer.
          if (typeof owner === 'string' && /^v2:[a-f0-9]{64}$/.test(owner)) { editorScope = owner.slice(3); }
          data = { 'id': raw['id'], 'title': raw['title'], 'syncedAt': stamp, 'turns': [], 'anchor': rows[rows.length - 1]['key'],
            'rows': rows.map((row: ArchiveObject, index: number) =>
              ({ 'key': row['key'], 'text': row['text'], 'role': row['role'], 'order': index } as ArchiveObject)) } as ArchiveObject;
        } else {
          if (hasPage !== 0 || launch[7] !== null || launch[8] !== null) { return null; }
          if (hasCandidate === 0) { return new LaunchRecord(account, ''); }
          if (hasCandidate !== 1) { return null; }
          data = await archive.startupPage(account, base, active);
        }
        if (!active() || !data) { return null; }
        if (!LocalChat.permitted(data['id'] as string, display)) { return null; }
        const page = new ReadingPage(new ReadingRoute('recent', data['id'] as string), data);
        for (let i = 0; i < page.rows.length; i++) {
          const item = page.rows[i], saved = layout[i];
          if (!saved || saved['key'] !== item.key) { continue; }
          const clock = saved['clock'], elapsed = saved['elapsed'];
          if (item.role === 'user' && typeof clock === 'string' && /^[0-9年/月日: .-]{1,24}$/.test(clock)) {
            item.messageTime = clock;
          }
          if (item.role === 'assistant') {
            item.previewActions = saved['actions'] === true;
            if (typeof elapsed === 'string' && /^(用时 [0-9hms小时分秒 ]{1,32}|用时不到 1 秒|思考与执行|执行过程)$/.test(elapsed)) {
              item.previewElapsed = elapsed; item.previewDisclosure = saved['disclosure'] === true;
            }
          }
        }
        if (!active()) { return null; }
        page.previewOwner = editorScope;
        page.display = ReadingStyle.archived(display); page.anchor = data['anchor'] as string;
        return new LaunchRecord(account, page.session, new LocalChat(account, page));
      }) as LaunchRecord | null;
      return record && active() ? record : null;
    } catch { return null; }
  }
}

// The catalog-verified fallback can still reuse an existing full archive.
export class StartupReading implements StartupPreview {
  allow: () => boolean = () => false;
  show: (page: ReadingPage) => void = () => {};
  display: Record<string, string> = {};
  verified(archive: OfflineArchive, account: ArchiveAccount, base: string, session: string, client: string,
    current: () => boolean): void {
    const active = (): boolean => current() && this.allow() && this.display['startup'] === 'recent';
    if (!active() || account.status !== 'valid') { return; }
    this.present(archive, account, base, session, client, active).catch(() => this.cancel());
  }
  private async present(archive: OfflineArchive, account: ArchiveAccount, base: string, session: string,
    client: string, active: () => boolean): Promise<void> {
    if (!await this.prepare(archive, Promise.resolve(true), base, active, session) || !active()) { return; }
    const page = await archive.serial(() => this.take(archive, account, base, session, client, active)) as ReadingPage | null;
    if (!page || !active() || page.session !== session) { return; }
    if (page.rows.some((row: ReadingRow) => row.key === page.anchor && !row.truncated &&
        (row.role === 'user' || row.role === 'assistant') && !!row.text.trim())) { this.show(page); }
  }
  private generation: number = 0;
  private account: ArchiveAccount | null = null;
  private base: string = '';
  private data: ArchiveObject | null = null;
  cancel(): void {
    this.generation++; this.account = null; this.data = null; this.base = '';
  }
  async prepare(archive: OfflineArchive, ready: Promise<boolean>, base: string, selected: () => boolean,
    expected: string = ''): Promise<boolean> {
    this.cancel();
    const ticket = this.generation;
    const current = (): boolean => ticket === this.generation && selected();
    if (!await ready || !current() || !await DeviceBinding.load(base) || !current()) { return false; }
    return await archive.serial(async () => {
      if (!current()) { return false; }
      const account = await archive.forAddress(base);
      if (!current() || !account || account.status !== 'valid') { return false; }
      const data = await archive.startupPage(account, base, current, expected);
      if (!data || !current()) { return false; }
      this.account = account; this.base = base; this.data = data;
      return true;
    }) === true;
  }
  // Invoked inside the archive queue, before retiring the previous index.
  async take(archive: OfflineArchive, account: ArchiveAccount, base: string, session: string, client: string,
    current: () => boolean): Promise<ReadingPage | null> {
    const owner = this.account, data = this.data, source = this.base;
    this.cancel();
    const ticket = this.generation;
    if (!owner || !data || source !== base || !current() || owner.id !== account.id || owner.epoch !== account.epoch ||
        owner.identity !== account.identity || owner.gateway !== account.gateway || owner.revision !== account.revision ||
        account.status !== 'valid' || data['id'] !== session || new SessionTarget(session).entry !== client) { return null; }
    const saved = await DeviceBinding.load(base);
    if (!saved || !current() || DeviceBinding.credential(DeviceBinding.cookies(base), saved.name)?.token !== saved.token) { return null; }
    const rows = await archive.db.rows('SELECT ' + OfflineArchive.appearanceColumn +
      " FROM startup_candidates c JOIN startup_preferences p ON c.address=p.address " +
      "JOIN accounts a ON a.id=c.account AND a.epoch=c.epoch AND a.revision=c.revision AND a.status='valid' " +
      "LEFT JOIN appearance v ON v.account=a.id " +
      "JOIN routes r ON r.address=c.address AND r.account=c.account JOIN sessions s ON s.account=c.account AND s.id=c.session " +
      "JOIN records m ON m.account=c.account AND m.session=c.session AND m.key=c.anchor AND m.version=c.version " +
      "WHERE a.gateway=? AND a.identity=? AND c.address=? AND c.account=? AND c.session=? AND c.anchor=? AND c.epoch=? AND c.revision=? AND c.synced=? " +
      "AND s.synced=c.synced AND s.epoch=c.epoch AND p.mode='recent' AND p.account=c.account AND p.epoch=c.epoch AND p.format=1 AND c.format=1",
      [owner.gateway, owner.identity, base, account.id, session, data['anchor'] as string, owner.epoch, owner.revision, data['syncedAt'] as number]);
    if (rows.length !== 1 || ticket !== this.generation || !current()) { return null; }
    const page = new ReadingPage(new ReadingRoute('recent', session), data);
    page.display = ReadingStyle.archived(OfflineArchive.decodeAppearance(rows[0][0]));
    page.anchor = data['anchor'] as string;
    return page.rows.some((row: ReadingRow) => row.key === page.anchor) ? page : null;
  }
}
