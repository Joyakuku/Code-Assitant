import { Digest } from './Digest';
import { util } from '@kit.ArkTS';
import { DeviceBinding } from './DeviceBinding';
import { ArchiveAccount, ArchiveObject, OfflineArchive } from './OfflineArchive';
import { ReadingPage, ReadingRoute, ReadingStyle, ReadingRow } from './ArchiveReader';
import { ReaderSnapshot, SessionTarget, StartupPreview } from './OnlineReader';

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
  matches(account: ArchiveAccount): boolean {
    return account.status === 'valid' && account.id === this.owner.id && account.epoch === this.owner.epoch &&
      account.revision === this.owner.revision && account.identity === this.owner.identity && account.gateway === this.owner.gateway;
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
    if (!owner || owner.status !== 'valid' || owner.id !== account.id || owner.epoch !== account.epoch ||
        owner.gateway !== account.gateway || owner.identity !== account.identity || owner.revision !== account.revision) { return false; }
    const rows = await archive.db.rows('SELECT account,epoch,mode,format FROM startup_preferences WHERE address=?', [base]);
    return !rows.length || (rows.length === 1 && rows[0][0] === account.id && rows[0][1] === account.epoch &&
      rows[0][2] === 'recent' && rows[0][3] === 1);
  }
  static async save(archive: OfflineArchive, account: ArchiveAccount, base: string, proof: ReaderSnapshot,
    current: () => boolean, visible: ReadingRow[] = []): Promise<void> {
    const page = proof.page;
    if (!page || !current() || proof.denied || proof.temporary || proof.sideParent || page.session !== proof.verifiedSession ||
        !page.session || page.cursor || page.gaps || !page.synced || account.status !== 'valid') { return; }
    const target = new SessionTarget(page.session);
    if (target.host !== 'local' || !['codex', 'deepseek'].includes(target.entry)) { return; }
    const rows: ArchiveObject[] = [];
    let size = 0;
    for (let i = page.rows.length - 1; i >= 0 && rows.length < 10; i--) {
      const row = page.rows[i];
      if (row.response || row.questionMirror || row.turnError ||
          !(row.originalQuestion || (row.role === 'assistant' && row.phase === 'final_answer' && row.completed))) { continue; }
      if (!row.key || !row.text.trim() || row.truncated || size + row.text.length > LocalChat.textLimit) { break; }
      size += row.text.length;
      const index = visible.findIndex((part: ReadingRow) => part === row || part.original === row);
      const before = index > 0 ? visible[index - 1] : null;
      const summary = before?.role === 'turnSummary' && row.role === 'assistant' ? before : null;
      rows.unshift({ 'key': row.key, 'role': row.role, 'text': row.text, 'order': i,
        'clock': row.role === 'user' ? row.messageTime : '', 'actions': index >= 0 && !!row.answer,
        'elapsed': summary?.text || '', 'disclosure': !!summary && !summary.timingOnly } as ArchiveObject);
    }
    // Escapes in an older message must not evict a usable newer answer.
    const snapshot: ArchiveObject = { 'id': page.session, 'rows': rows, 'title': page.title.slice(0, 100) };
    const owner = await LocalChat.editorScope(proof).catch(() => '');
    if (owner) { snapshot['editorScope'] = 'v2:' + owner; }
    let content = JSON.stringify(snapshot);
    while (rows.length && content.length > LocalChat.jsonLimit) {
      rows.shift();
      content = JSON.stringify(snapshot);
    }
    await archive.serial(async () => {
      if (!current() || !await LocalChat.allowed(archive, account, base) || !current()) { return false; }
      if (!rows.length) {
        await archive.db.run('DELETE FROM launch_pages WHERE address=?', [base]); return false;
      }
      await archive.transaction(async () => {
        // A watch update can change only the control surface. Keep the
        // original body timestamp and avoid rewriting the encrypted page.
        await archive.db.run('INSERT INTO launch_pages(address,account,epoch,revision,synced,content) VALUES(?,?,?,?,?,?) ' +
          'ON CONFLICT(address) DO UPDATE SET account=excluded.account,epoch=excluded.epoch,revision=excluded.revision,' +
          'synced=excluded.synced,content=excluded.content WHERE launch_pages.account<>excluded.account OR ' +
          'launch_pages.epoch<>excluded.epoch OR launch_pages.revision<>excluded.revision OR launch_pages.content<>excluded.content',
          [base, account.id, account.epoch, account.revision, page.synced, content]);
        if (!current()) { throw new Error('启动选择已变化'); }
      });
      return true;
    });
  }
  static async load(archive: OfflineArchive, ready: Promise<boolean>, base: string, current: () => boolean): Promise<LocalChat | null> {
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
    try {
      return await archive.serial(async () => {
        const launch = await archive.launch(base);
        if (!active() || !launch) { return null; }
        const account = archive.accountRow(launch);
        const display = OfflineArchive.decodeAppearance(launch[9]);
        let data: ArchiveObject | null = null;
        let layout: ArchiveObject[] = [];
        let editorScope = '';
        if (launch[7] !== null) {
          const stamp = Number(launch[7]);
          if (!Number.isSafeInteger(stamp) || stamp <= 0 || stamp > Date.now()) { return null; }
          const content = launch[8];
          if (typeof content !== 'string' || content.length > LocalChat.jsonLimit) { return null; }
          const raw = JSON.parse(content) as ArchiveObject;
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
        } else { data = await archive.startupPage(account, base, active); }
        if (!active() || !data) { return null; }
        const source = new SessionTarget(data['id'] as string);
        if (source.host !== 'local' || !['codex', 'deepseek'].includes(source.entry) ||
            Array.isArray(display['nativeHidden']) && (display['nativeHidden'] as string[]).includes(source.entry)) { return null; }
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
        return new LocalChat(account, page);
      }) as LocalChat | null;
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
