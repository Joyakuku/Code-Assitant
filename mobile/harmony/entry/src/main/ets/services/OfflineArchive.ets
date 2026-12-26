import { util } from '@kit.ArkTS';
import { ArchiveDatabase, ArchiveValue } from './ArchiveDatabase';

export type ArchiveObject = Record<string, Object | null>;
export class ArchiveAccount {
  id: number = 0;
  gateway: string = '';
  identity: string = '';
  name: string = '';
  status: string = '';
  epoch: number = 0;
  revision: string = '0';
}

/** Indexed records and body parts, rather than one JSON document per chat. */
export class OfflineArchive {
  // Bound online drafts use a private key. Its contents count toward storage,
  // but the key is neither a conversation ID nor a legacy delivery target.
  static readonly onlineDraftPrefix: string = 'native-draft-v1:';
  static readonly copyDraftPrefix: string = 'offline-copy-v1:';
  db: ArchiveDatabase;
  readonly captures: Set<number> = new Set<number>();
  private tail: Promise<void> = Promise.resolve();
  constructor(database: ArchiveDatabase) { this.db = database; }

  async init(): Promise<void> {
    await this.db.run('PRAGMA foreign_keys=ON');
    await this.db.run('PRAGMA secure_delete=ON');
    // Read only the five migration columns along with object names. The
    // column checks come first so a crowded schema cannot hide a migration.
    const existing = new Set<string>();
    const objects = "SELECT type,name FROM sqlite_master WHERE type IN ('table','index','trigger') LIMIT 256";
    try {
      const schema = await this.db.rows("SELECT 'record' AS type,name FROM pragma_table_info('records') " +
        "WHERE name IN ('needs_parts','process_notice') UNION ALL " +
        "SELECT 'part',name FROM pragma_table_info('parts') WHERE name IN ('characters','code_points','next_offset') UNION ALL " +
        objects);
      for (const row of schema) { existing.add(String(row[0]) + ':' + String(row[1])); }
    } catch {
      // Older RDB adapters can reject table-valued PRAGMAs. Still avoid
      // issuing every CREATE on each open if the schema table is readable.
      try {
        const schema = await this.db.rows(objects);
        for (const row of schema) { existing.add(String(row[0]) + ':' + String(row[1])); }
      } catch { /* Use the idempotent DDL below. */ }
    }
    for (const sql of [
      'CREATE TABLE IF NOT EXISTS accounts(id INTEGER PRIMARY KEY,gateway TEXT NOT NULL,identity TEXT NOT NULL,name TEXT NOT NULL,status TEXT NOT NULL,epoch INTEGER NOT NULL DEFAULT 0,revision INTEGER NOT NULL DEFAULT 0,UNIQUE(gateway,identity))',
      'CREATE TABLE IF NOT EXISTS routes(address TEXT PRIMARY KEY,account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE)',
      'CREATE TABLE IF NOT EXISTS preview_cache(key TEXT PRIMARY KEY,address TEXT NOT NULL REFERENCES routes(address) ON DELETE CASCADE,account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,epoch INTEGER NOT NULL,revision TEXT NOT NULL,tag TEXT NOT NULL,mime TEXT NOT NULL,size INTEGER NOT NULL,used INTEGER NOT NULL)',
      'CREATE TABLE IF NOT EXISTS preview_blocks(key TEXT NOT NULL REFERENCES preview_cache(key) ON DELETE CASCADE,part INTEGER NOT NULL,data BLOB NOT NULL,PRIMARY KEY(key,part))',
      "CREATE TRIGGER IF NOT EXISTS preview_retire AFTER UPDATE OF status,epoch,revision ON accounts WHEN NEW.status<>'valid' OR OLD.epoch<>NEW.epoch OR OLD.revision<>NEW.revision BEGIN DELETE FROM preview_cache WHERE account=OLD.id; END",
      'CREATE TABLE IF NOT EXISTS launch_pages(address TEXT PRIMARY KEY REFERENCES routes(address) ON DELETE CASCADE,account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,epoch INTEGER NOT NULL,revision TEXT NOT NULL,synced INTEGER NOT NULL,content TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS startup_preferences(address TEXT PRIMARY KEY REFERENCES routes(address) ON DELETE CASCADE,account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,epoch INTEGER NOT NULL,format INTEGER NOT NULL,mode TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS sessions(account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,id TEXT NOT NULL,title TEXT NOT NULL,synced INTEGER NOT NULL,complete INTEGER NOT NULL,epoch INTEGER NOT NULL,PRIMARY KEY(account,id))',
      'CREATE TABLE IF NOT EXISTS startup_candidates(address TEXT PRIMARY KEY REFERENCES startup_preferences(address) ON DELETE CASCADE,account INTEGER NOT NULL,epoch INTEGER NOT NULL,revision TEXT NOT NULL,format INTEGER NOT NULL,session TEXT NOT NULL,anchor TEXT NOT NULL,version TEXT NOT NULL,synced INTEGER NOT NULL,FOREIGN KEY(account,session) REFERENCES sessions(account,id) ON DELETE CASCADE)',
      'CREATE TABLE IF NOT EXISTS turns(account INTEGER NOT NULL,session TEXT NOT NULL,id TEXT NOT NULL,asked INTEGER NOT NULL,suppressed INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(account,session,id),FOREIGN KEY(account,session) REFERENCES sessions(account,id) ON DELETE CASCADE)',
      'CREATE TABLE IF NOT EXISTS records(account INTEGER NOT NULL,session TEXT NOT NULL,key TEXT NOT NULL,turn TEXT NOT NULL,asked INTEGER NOT NULL,position REAL NOT NULL,visible INTEGER NOT NULL,version TEXT NOT NULL,synced INTEGER NOT NULL,content TEXT NOT NULL,bytes INTEGER NOT NULL,PRIMARY KEY(account,session,key),FOREIGN KEY(account,session,turn) REFERENCES turns(account,session,id) ON DELETE CASCADE)',
      'CREATE INDEX IF NOT EXISTS records_recent ON records(account,session,visible,asked DESC,turn DESC,position DESC,key DESC)',
      'CREATE INDEX IF NOT EXISTS records_process ON records(account,session,turn,position,key)',
      'CREATE TABLE IF NOT EXISTS parts(account INTEGER NOT NULL,session TEXT NOT NULL,key TEXT NOT NULL,offset INTEGER NOT NULL,version TEXT NOT NULL,content TEXT NOT NULL,PRIMARY KEY(account,session,key,offset),FOREIGN KEY(account,session,key) REFERENCES records(account,session,key) ON DELETE CASCADE)',
      'CREATE TABLE IF NOT EXISTS finished_records(account INTEGER NOT NULL,session TEXT NOT NULL,key TEXT NOT NULL,version TEXT NOT NULL,length INTEGER NOT NULL,PRIMARY KEY(account,session,key),FOREIGN KEY(account,session,key) REFERENCES records(account,session,key) ON DELETE CASCADE)',
      'CREATE TABLE IF NOT EXISTS deleted(account INTEGER NOT NULL,session TEXT NOT NULL,key TEXT NOT NULL,synced INTEGER NOT NULL,PRIMARY KEY(account,session,key),FOREIGN KEY(account,session) REFERENCES sessions(account,id) ON DELETE CASCADE)',
      'CREATE TABLE IF NOT EXISTS clears(account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,revision INTEGER NOT NULL,start INTEGER NOT NULL,end INTEGER NOT NULL,PRIMARY KEY(account,revision))',
      'CREATE TABLE IF NOT EXISTS transfer_tasks(account INTEGER PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,content TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS offline_scopes(account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,session TEXT NOT NULL,owner TEXT NOT NULL,stamp INTEGER NOT NULL,PRIMARY KEY(account,session))',
      'CREATE TABLE IF NOT EXISTS offline_jobs(account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,session TEXT NOT NULL,owner TEXT NOT NULL,source TEXT NOT NULL,job TEXT NOT NULL,PRIMARY KEY(account,session))',
      'CREATE TABLE IF NOT EXISTS chunks(account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,version TEXT NOT NULL,part INTEGER NOT NULL,data BLOB NOT NULL,PRIMARY KEY(account,version,part))',
      'CREATE TABLE IF NOT EXISTS items(account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,version TEXT NOT NULL,session TEXT NOT NULL,turn TEXT NOT NULL,asked INTEGER NOT NULL,content TEXT NOT NULL,PRIMARY KEY(account,version,session,turn))',
      'CREATE TABLE IF NOT EXISTS offline_files(account INTEGER NOT NULL,version TEXT NOT NULL,session TEXT NOT NULL,turn TEXT NOT NULL,owner TEXT NOT NULL,PRIMARY KEY(account,version,session,turn),FOREIGN KEY(account,version,session,turn) REFERENCES items(account,version,session,turn) ON DELETE CASCADE)',
      'CREATE TABLE IF NOT EXISTS attachment_keys(account INTEGER NOT NULL,version TEXT NOT NULL,session TEXT NOT NULL,turn TEXT NOT NULL,key TEXT NOT NULL,PRIMARY KEY(account,session,turn,key),FOREIGN KEY(account,version,session,turn) REFERENCES items(account,version,session,turn) ON DELETE CASCADE)',
      'CREATE TABLE IF NOT EXISTS composer(account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,session TEXT NOT NULL,revision INTEGER NOT NULL,content TEXT NOT NULL,pending INTEGER NOT NULL,active INTEGER NOT NULL,title TEXT NOT NULL,changed INTEGER NOT NULL,PRIMARY KEY(account,session))',
      'CREATE TABLE IF NOT EXISTS creation_receipts(account INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,entry TEXT NOT NULL,host TEXT NOT NULL,attempt TEXT NOT NULL,PRIMARY KEY(account,entry,host))',
      'CREATE TABLE IF NOT EXISTS appearance(account INTEGER PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,content TEXT NOT NULL)'
    ]) {
      const match = /^CREATE (TABLE|INDEX|TRIGGER) IF NOT EXISTS ([a-z_]+)(?:\(| ON | AFTER )/.exec(sql);
      if (!match || !existing.has(match[1].toLowerCase() + ':' + match[2])) { await this.db.run(sql); }
    }
    if (existing.has('table:records') && existing.has('table:parts') &&
        existing.has('record:needs_parts') && existing.has('record:process_notice') &&
        existing.has('part:characters') && existing.has('part:code_points') && existing.has('part:next_offset')) { return; }
    const recordColumns = await this.db.rows('PRAGMA table_info(records)');
    if (!recordColumns.some(row => row[1] === 'needs_parts')) { await this.db.run('ALTER TABLE records ADD COLUMN needs_parts INTEGER NOT NULL DEFAULT 0'); }
    // Old rows have no trustworthy per-step status. Leave them unknown until
    // their next merge instead of decoding the entire archive on startup.
    if (!recordColumns.some(row => row[1] === 'process_notice')) {
      await this.db.run('ALTER TABLE records ADD COLUMN process_notice INTEGER NOT NULL DEFAULT -1');
    }
    const partColumns = await this.db.rows('PRAGMA table_info(parts)');
    if (!partColumns.some(row => row[1] === 'characters')) { await this.db.run('ALTER TABLE parts ADD COLUMN characters INTEGER NOT NULL DEFAULT -1'); }
    if (!partColumns.some(row => row[1] === 'code_points')) { await this.db.run('ALTER TABLE parts ADD COLUMN code_points INTEGER NOT NULL DEFAULT -1'); }
    if (!partColumns.some(row => row[1] === 'next_offset')) { await this.db.run('ALTER TABLE parts ADD COLUMN next_offset INTEGER DEFAULT -2'); }
  }

  // Only disposable, encrypted previews participate in this budget.
  // Keep blocks below the native result set's per-row size limit.
  private static readonly previewBlock: number = 256 * 1024;
  private static readonly previewBudget: number = 128 * 1024 * 1024;
  private static readonly previewCount: number = 512;
  private newestPreview: string = '';
  // Used only to rank disposable copies. Consecutive validations of the
  // newest copy cannot change the order, including after a memory hit.
  async touchPreview(key: string, tag: string): Promise<void> {
    if (this.newestPreview === key) { return; }
    await this.db.run('UPDATE preview_cache SET used=MAX(?,(SELECT MAX(used)+1 FROM preview_cache)) WHERE key=? AND tag=?',
      [Date.now(), key, tag]);
    this.newestPreview = key;
  }
  async readPreview(account: ArchiveAccount, address: string, key: string): Promise<ArchiveValue[] | null> {
    const meta = await this.db.rows('SELECT p.tag,p.mime,p.size FROM preview_cache p ' +
      'JOIN routes r ON r.address=p.address AND r.account=p.account JOIN accounts a ON a.id=r.account ' +
      "WHERE p.key=? AND p.address=? AND p.account=? AND a.status='valid' AND a.gateway=? AND a.identity=? " +
      'AND p.epoch=a.epoch AND p.revision=CAST(a.revision AS TEXT) AND p.epoch=? AND p.revision=?',
      [key, address, account.id, account.gateway, account.identity, account.epoch, account.revision]);
    if (meta.length !== 1) { return null; }
    const size = meta[0][2] as number, block = OfflineArchive.previewBlock;
    if (!Number.isSafeInteger(size) || size < 1 || size > 8 * 1024 * 1024) { return null; }
    const rows = await this.db.rows('SELECT part,CASE WHEN length(data)<=? THEN data END FROM preview_blocks ' +
      'WHERE key=? ORDER BY part LIMIT 33', [block, key]);
    if (rows.length !== Math.ceil(size / block)) { return null; }
    if (rows.length === 1) {
      const first = rows[0][1];
      return rows[0][0] === 0 && first instanceof Uint8Array && first.length === size ?
        [meta[0][0], meta[0][1], first] : null;
    }
    const data = new Uint8Array(size);
    for (let i = 0; i < rows.length; i++) {
      const bytes = rows[i][1];
      if (rows[i][0] !== i || !(bytes instanceof Uint8Array) ||
          bytes.length !== Math.min(block, size - i * block)) { return null; }
      data.set(bytes, i * block);
    }
    return [meta[0][0], meta[0][1], data];
  }
  private async trimPreviews(): Promise<void> {
    // Most writes fit. Avoid copying the whole directory into ArkTS on each insert.
    const totals = await this.db.rows('SELECT COUNT(*),TOTAL(size),MIN(size),MAX(size) FROM preview_cache');
    if ((totals[0][0] as number) <= OfflineArchive.previewCount && (totals[0][1] as number) <= OfflineArchive.previewBudget &&
        (totals[0][2] as number) >= 1 && (totals[0][3] as number) <= 8 * 1024 * 1024) { return; }
    const order = await this.db.rows('SELECT rowid,size FROM preview_cache ORDER BY used DESC,rowid DESC');
    let total = 0, count = 0;
    const remove: ArchiveValue[] = [];
    for (const row of order) {
      const size = row[1] as number;
      if (count >= OfflineArchive.previewCount || !Number.isSafeInteger(size) || size < 1 ||
          size > 8 * 1024 * 1024 || total + size > OfflineArchive.previewBudget) {
        remove.push(row[0]);
      } else { total += size; count++; }
    }
    while (remove.length) {
      const batch = remove.splice(0, 128);
      await this.db.run('DELETE FROM preview_cache WHERE rowid IN (' + batch.map(() => '?').join(',') + ')', batch);
    }
  }
  async keepPreview(account: ArchiveAccount, address: string, key: string, tag: string, mime: string,
    data: Uint8Array, current: () => boolean): Promise<void> {
    if (!current() || !data.length || data.length > 8 * 1024 * 1024) { return; }
    const owner = await this.forAddress(address);
    if (!owner || owner.status !== 'valid' || owner.epoch !== account.epoch || owner.revision !== account.revision ||
        owner.id !== account.id || owner.identity !== account.identity || owner.gateway !== account.gateway || !current()) { return; }
    await this.transaction(async () => {
      await this.db.run('INSERT OR REPLACE INTO preview_cache(key,address,account,epoch,revision,tag,mime,size,used) ' +
        'VALUES(?,?,?,?,?,?,?,?,MAX(?,COALESCE((SELECT MAX(used)+1 FROM preview_cache),0)))',
        [key, address, account.id, account.epoch, account.revision, tag, mime, data.length, Date.now()]);
      const block = OfflineArchive.previewBlock;
      for (let offset = 0; offset < data.length; offset += block) {
        if (!current()) { throw new Error('图片已关闭'); }
        await this.db.run('INSERT INTO preview_blocks(key,part,data) VALUES(?,?,?)',
          [key, offset / block, data.slice(offset, offset + block)]);
      }
      await this.trimPreviews();
      if (!current()) { throw new Error('图片已关闭'); }
    });
    this.newestPreview = key;
  }
  async serial(work: () => Promise<Object | null>): Promise<Object | null> {
    const operation = this.tail.then(work); this.tail = operation.then(() => {}, () => {}); return operation;
  }
  async transaction(work: () => Promise<void>): Promise<void> {
    await this.db.run('BEGIN');
    try { await work(); await this.db.run('COMMIT'); } catch (error) { await this.db.run('ROLLBACK'); throw error as Error; }
  }
  accountRow(row: ArchiveValue[]): ArchiveAccount {
    const account = new ArchiveAccount();
    account.id = row[0] as number; account.gateway = row[1] as string; account.identity = row[2] as string;
    account.name = row[3] as string; account.status = row[4] as string; account.epoch = row[5] as number; account.revision = String(row[6]);
    return account;
  }
  async account(id: number): Promise<ArchiveAccount | null> {
    const rows = await this.db.rows('SELECT * FROM accounts WHERE id=?', [id]); return rows.length ? this.accountRow(rows[0]) : null;
  }
  // A single statement snapshots the binding, display preference and
  // bounded first screen. A row excluded by the owner join must remain
  // distinguishable from a confirmed first visit to this address.
  async launch(address: string): Promise<ArchiveValue[] | null> {
    const rows = await this.db.rows('SELECT a.id,a.gateway,a.identity,a.name,a.status,a.epoch,a.revision,' +
      "l.synced,CASE WHEN typeof(l.content)='text' AND length(CAST(l.content AS BLOB))<=491520 THEN l.content ELSE NULL END," +
      OfflineArchive.appearanceColumn + ',' +
      'EXISTS(SELECT 1 FROM launch_pages WHERE address=r.address) AS has_launch,' +
      'EXISTS(SELECT 1 FROM startup_candidates WHERE address=r.address) AS has_candidate ' +
      'FROM routes r JOIN accounts a ON a.id=r.account ' +
      'LEFT JOIN startup_preferences p ON p.address=r.address ' +
      'LEFT JOIN launch_pages l ON l.address=r.address AND l.account=a.id AND l.epoch=a.epoch AND l.revision=CAST(a.revision AS TEXT) ' +
      'LEFT JOIN appearance v ON v.account=a.id ' +
      "WHERE r.address=? AND a.status='valid' AND (p.address IS NULL OR " +
      "(p.account=a.id AND p.epoch=a.epoch AND p.format=1 AND p.mode='recent'))", [address]);
    return rows.length === 1 ? rows[0] : null;
  }
  async forAddress(address: string): Promise<ArchiveAccount | null> {
    const rows = await this.db.rows('SELECT a.* FROM accounts a JOIN routes r ON r.account=a.id WHERE r.address=?', [address]);
    return rows.length ? this.accountRow(rows[0]) : null;
  }
  async bind(address: string, name: string, gateway: string, identity: string): Promise<ArchiveAccount> {
    if (!/^(?:[a-f0-9]{32}|cloud:[a-f0-9]{64})$/.test(gateway) || !/^[a-f0-9]{64}$/.test(identity)) { throw new Error('无效离线身份'); }
    await this.transaction(async () => {
      const prior = await this.forAddress(address);
      if (prior && (prior.gateway !== gateway || prior.identity !== identity)) { await this.db.run("UPDATE accounts SET status=CASE WHEN status='valid' THEN 'loggedOut' ELSE status END WHERE id=?", [prior.id]); }
      await this.db.run("INSERT OR IGNORE INTO accounts(gateway,identity,name,status) VALUES(?,?,?,'valid')", [gateway, identity, name]);
      await this.db.run("UPDATE accounts SET name=?,epoch=epoch+CASE WHEN status='valid' THEN 0 ELSE 1 END,status='valid' WHERE gateway=? AND identity=?", [name, gateway, identity]);
      if (prior && (prior.gateway !== gateway || prior.identity !== identity)) {
        await this.db.run('DELETE FROM launch_pages WHERE address=?', [address]);
        await this.db.run('DELETE FROM startup_preferences WHERE address=?', [address]);
      }
      await this.db.run('INSERT INTO routes(address,account) SELECT ?,id FROM accounts WHERE gateway=? AND identity=? ON CONFLICT(address) DO UPDATE SET account=excluded.account', [address, gateway, identity]);
    });
    const account = await this.forAddress(address); if (!account) { throw new Error('无法绑定离线身份'); } return account;
  }
  // A legacy build can still change the web setting independently. An absent
  // value, a rollback conflict or an unverified document never opts in.
  async startupMode(account: ArchiveAccount, address: string, webMode: string, explicit: boolean): Promise<string> {
    const active = await this.current(account);
    const bound = await this.forAddress(address);
    if (!bound || bound.id !== active.id || bound.epoch !== active.epoch) { throw new Error('启动身份已变化'); }
    const rows = await this.db.rows('SELECT mode,format,account,epoch FROM startup_preferences WHERE address=?', [address]);
    const saved = rows[0];
    const known = saved && saved[1] === 1 && saved[2] === active.id && saved[3] === active.epoch;
    let mode = webMode === 'empty' || webMode === 'recent' ? webMode : 'unknown';
    if (!explicit && saved && (!known || saved[0] !== mode)) {
      mode = webMode === 'empty' || known && saved[0] === 'empty' ? 'empty' : 'unknown';
    }
    if (explicit && mode === 'unknown') { throw new Error('无效的启动方式'); }
    if (mode !== 'recent') { await this.db.run('DELETE FROM launch_pages WHERE address=?', [address]); }
    if (!known || saved[0] !== mode) {
      await this.db.run('INSERT OR REPLACE INTO startup_preferences(address,account,epoch,format,mode) VALUES(?,?,?,1,?)',
        [address, active.id, active.epoch, mode]);
    }
    return mode;
  }
  private async startupAllowed(account: ArchiveAccount, address: string): Promise<boolean> {
    const active = await this.current(account);
    if (active.revision !== account.revision) { return false; }
    const rows = await this.db.rows("SELECT 1 FROM routes r JOIN startup_preferences p ON p.address=r.address AND p.account=r.account " +
      "WHERE r.address=? AND r.account=? AND p.epoch=? AND p.mode='recent' AND p.format=1", [address, active.id, active.epoch]);
    return rows.length === 1;
  }
  async saveCandidate(account: ArchiveAccount, address: string, session: string, key: string, version: string,
    current: () => boolean): Promise<boolean> {
    if (!current() || !key || !version || !await this.startupAllowed(account, address)) { return false; }
    const rows = await this.db.rows('SELECT s.synced FROM sessions s JOIN records r ON s.account=r.account AND s.id=r.session ' +
      'WHERE s.account=? AND s.id=? AND s.epoch=? AND r.visible=1 AND r.key=? AND r.version=? AND s.synced>0',
      [account.id, session, account.epoch, key, version]);
    if (!current() || rows.length !== 1) { return false; }
    await this.transaction(async () => {
      await this.db.run('INSERT OR REPLACE INTO startup_candidates(address,account,epoch,revision,format,session,anchor,version,synced) VALUES(?,?,?,?,1,?,?,?,?)',
        [address, account.id, account.epoch, account.revision, session, key, version, rows[0][0]]);
      if (!current()) { throw new Error('启动选择已变化'); }
    });
    return true;
  }
  async startupPage(account: ArchiveAccount, address: string, current: () => boolean,
    expected: string = ''): Promise<ArchiveObject | null> {
    if (!current() || !await this.startupAllowed(account, address)) { return null; }
    const rows = await this.db.rows('SELECT session,anchor,version,synced FROM startup_candidates WHERE address=? AND account=? AND epoch=? AND revision=? AND format=1',
      [address, account.id, account.epoch, account.revision]);
    if (!current() || rows.length !== 1 || (expected && rows[0][0] !== expected)) { return null; }
    const page = await this.page(account, rows[0][0] as string, {});
    if (!page || page['syncedAt'] !== rows[0][3] || !current()) { return null; }
    const anchor = (page['rows'] as ArchiveObject[]).find((row: ArchiveObject) => row['key'] === rows[0][1] &&
      row['version'] === rows[0][2] && ['assistant', 'user'].includes(row['role'] as string) &&
      typeof row['text'] === 'string' && !!(row['text'] as string).trim() && !row['truncated']);
    if (!anchor || !await this.startupAllowed(account, address) || !current()) { return null; }
    page['anchor'] = rows[0][1]; return page;
  }
  async status(account: ArchiveAccount, status: string): Promise<void> {
    if (!['loggedOut', 'expired', 'revoked', 'unknownRejected'].includes(status)) { throw new Error('无效登录状态'); }
    await this.db.run('UPDATE accounts SET status=?,epoch=epoch+1 WHERE id=?', [status, account.id]);
    await this.db.run('DELETE FROM launch_pages WHERE account=?', [account.id]);
  }
  async current(previous: ArchiveAccount, valid: boolean = true): Promise<ArchiveAccount> {
    const account = await this.account(previous.id);
    if (!account || account.epoch !== previous.epoch || account.gateway !== previous.gateway || account.identity !== previous.identity || ['revoked', 'unknownRejected'].includes(account.status) || valid && account.status !== 'valid') {
      throw new Error('离线身份已变化');
    }
    return account;
  }
  // Use the same bounded projection for explicit reading and the final
  // startup check. Oversized or malformed preferences cannot hide a page.
  static readonly appearanceColumn: string = "CASE WHEN typeof(v.content)='text' AND " +
    "length(CAST(v.content AS BLOB))<=65536 THEN v.content ELSE NULL END AS appearance";
  static decodeAppearance(raw: ArchiveValue): ArchiveObject {
    if (typeof raw !== 'string' || !raw || raw.length > 65536) { return {}; }
    try {
      const value = JSON.parse(raw) as ArchiveObject;
      if (value && typeof value === 'object' && !Array.isArray(value)) { return value; }
    } catch { /* The saved record remains readable with the default layout. */ }
    return {};
  }
  async appearance(account: ArchiveAccount): Promise<ArchiveObject> {
    if (!['valid', 'loggedOut', 'expired', 'unlinked'].includes(account.status)) { return {}; }
    const rows = await this.db.rows('SELECT ' + OfflineArchive.appearanceColumn +
      ' FROM accounts a JOIN appearance v ON v.account=a.id WHERE a.id=? AND a.gateway=? AND a.identity=? ' +
      'AND a.epoch=? AND a.revision=? AND a.status=?',
      [account.id, account.gateway, account.identity, account.epoch, account.revision, account.status]);
    return rows.length === 1 ? OfflineArchive.decodeAppearance(rows[0][0]) : {};
  }
  // Match the archive list, including saved history from a previous valid
  // login of this account. A draft and its outbox can share one session.
  async usage(account: ArchiveAccount, address: string): Promise<ArchiveObject | null> {
    if (account.status !== 'valid') { return null; }
    const rows = await this.db.rows('SELECT (SELECT COUNT(*) FROM sessions s WHERE s.account=a.id AND ' +
      'EXISTS(SELECT 1 FROM records m WHERE m.account=s.account AND m.session=s.id)) AS history, ' +
      "COALESCE(SUM(c.active),0) AS active, COALESCE(SUM(c.pending),0) AS pending " +
      'FROM accounts a JOIN routes r ON r.account=a.id AND r.address=? ' +
      "LEFT JOIN composer c ON c.account=a.id AND c.session<>'' WHERE a.id=? AND a.gateway=? AND a.identity=? " +
      "AND a.epoch=? AND a.revision=? AND a.status='valid' GROUP BY a.id",
      [address, account.id, account.gateway, account.identity, account.epoch, account.revision]);
    if (rows.length !== 1 || rows[0].some((count: ArchiveValue) =>
      typeof count !== 'number' || !Number.isSafeInteger(count) || count < 0) ||
      (rows[0][2] as number) > (rows[0][1] as number)) { return null; }
    return { 'history': rows[0][0], 'active': rows[0][1], 'pending': rows[0][2] } as ArchiveObject;
  }
  static composerAction(action: string): boolean {
    return ['composerRead', 'composerWrite', 'composerPending'].includes(action);
  }
  async composer(account: ArchiveAccount, action: string, input: ArchiveObject): Promise<ArchiveObject> {
    const current = await this.current(account, action === 'composerWrite');
    if (action === 'composerPending') {
      const pending = await this.db.rows("SELECT session FROM composer WHERE account=? AND pending=1 AND session<>'' AND session NOT LIKE ? ORDER BY session",
        [current.id, OfflineArchive.onlineDraftPrefix + '%']);
      return { 'sessions': pending.map(row => row[0] as string) };
    }
    const session = input['sessionId'];
    const encoder = new util.TextEncoder();
    if (typeof session !== 'string' || session.includes(String.fromCharCode(0)) || encoder.encodeInto(session).length > 4096) { throw new Error('无效离线会话'); }
    if (action === 'composerRead') { return this.readComposer(current, session); }
    const revision = input['revision'], value = input['value'];
    if (action !== 'composerWrite' || typeof revision !== 'number' || !Number.isSafeInteger(revision) ||
      revision < 0 || revision >= Number.MAX_SAFE_INTEGER || !value || typeof value !== 'object' || Array.isArray(value)) {
      throw new Error('无效离线输入');
    }
    const record = value as ArchiveObject, encoded = JSON.stringify(record);
    if (encoder.encodeInto(encoded).length > 1048576) { throw new Error('离线输入过大'); }
    let result: ArchiveObject = {};
    await this.transaction(async () => {
      const saved = await this.readComposer(current, session);
      if (saved['revision'] !== revision) {
        saved['applied'] = false; result = saved; return;
      }
      const pending = this.composerItems(record['outbox']), draft = record['draft'] as ArchiveObject | null;
      const active = !!session && (pending || !!draft && (typeof draft['text'] === 'string' && !!draft['text'] ||
        this.composerItems(draft['quotes']) || this.composerItems(draft['attachments']) || this.composerItems(draft['references']) ||
        this.composerItems(draft['attachmentDrafts']) || this.composerItems(draft['skills']) ||
        draft['workMode'] === 'plan' || draft['workMode'] === 'goal'));
      const title = typeof record['title'] === 'string' ? (record['title'] as string).slice(0, 512) : '';
      await this.db.run('INSERT OR REPLACE INTO composer(account,session,revision,content,pending,active,title,changed) VALUES(?,?,?,?,?,?,?,?)',
        [current.id, session, revision + 1, encoded, pending ? 1 : 0, active ? 1 : 0, title, Date.now()]);
      result = { 'revision': revision + 1, 'value': record, 'applied': true };
    });
    return result;
  }
  private composerItems(value: Object | null): boolean {
    return Array.isArray(value) && value.length > 0;
  }
  private async readComposer(account: ArchiveAccount, session: string): Promise<ArchiveObject> {
    const rows = await this.db.rows('SELECT revision,content FROM composer WHERE account=? AND session=?', [account.id, session]);
    return rows.length ? { 'revision': rows[0][0] as number, 'value': JSON.parse(rows[0][1] as string) as ArchiveObject } : { 'revision': 0, 'value': null };
  }
  async unlinkRoute(address: string): Promise<void> {
    await this.transaction(async () => {
      const account = await this.forAddress(address);
      if (!account) { return; }
      await this.db.run('DELETE FROM routes WHERE address=?', [address]);
      await this.db.run("UPDATE accounts SET status='unlinked',epoch=epoch+1 WHERE id=? AND status NOT IN ('revoked','unknownRejected') AND NOT EXISTS(SELECT 1 FROM routes WHERE account=?)",
        [account.id, account.id]);
    });
  }
  async state(account: ArchiveAccount, session: string = ''): Promise<ArchiveObject> {
    const current = await this.current(account);
    const tombstones: Record<string, string[]> = {};
    for (const row of await this.db.rows('SELECT session,id FROM turns WHERE account=? AND suppressed=1', [current.id])) {
      const id = row[0] as string; if (!tombstones[id]) { tombstones[id] = []; } tombstones[id].push(row[1] as string);
    }
    const cached = session ? await this.db.rows('SELECT 1 FROM records WHERE account=? AND session=? LIMIT 1', [current.id, session]) : [];
    return { 'recordPages': 1, 'clearRevision': current.revision, 'tombstones': tombstones, 'hasCachedSession': cached.length > 0 };
  }
  async copyOwner(account: ArchiveAccount, session: string): Promise<string> {
    const active = await this.current(account, false);
    if (!session || active.status !== account.status || active.revision !== account.revision) { throw new Error('离线记录已变化'); }
    const rows = await this.db.rows('SELECT owner FROM offline_scopes WHERE account=? AND session=?', [active.id, session]);
    if (!rows.length) { return ''; }
    const owner = rows[0][0] as string;
    if (!/^[a-f0-9]{64}$/.test(owner)) { throw new Error('无法核对本机副本'); }
    return owner;
  }
  async merge(previous: ArchiveAccount, event: ArchiveObject, prepare?: () => Promise<void>,
    active: () => boolean = () => true): Promise<void> {
    const account = await this.current(previous), session = event['sessionId'] as string;
    if (event['clearRevision'] !== account.revision || !session || session.length > 4096 || !Array.isArray(event['turns']) || !Number.isSafeInteger(event['syncedAt'])) {
      throw new Error('无效离线同步');
    }
    const synced = event['syncedAt'] as number, manual = event['source'] === 'manual';
    await this.transaction(async () => {
      if (prepare) { await prepare(); }
      if (!active()) { throw new Error('保存已停止'); }
      await this.db.run('INSERT OR IGNORE INTO sessions VALUES(?,?,?,?,?,?)', [account.id, session, event['title'] as string || '', synced, event['complete'] ? 1 : 0, account.epoch]);
      await this.db.run("UPDATE sessions SET title=CASE WHEN synced<=? AND ?<>'' THEN ? ELSE title END,synced=MAX(synced,?),complete=MAX(complete,?),epoch=? WHERE account=? AND id=?",
        [synced, event['title'] as string || '', event['title'] as string || '', synced, event['complete'] ? 1 : 0, account.epoch, account.id, session]);
      for (const turn of event['turns'] as ArchiveObject[]) {
        if (!active()) { throw new Error('保存已停止'); }
        const id = turn['id'] as string, asked = turn['questionTime'] as number;
        if (!id || !Number.isSafeInteger(asked) || asked < 0) { throw new Error('无效离线回合'); }
        const prior = await this.db.rows('SELECT suppressed FROM turns WHERE account=? AND session=? AND id=?', [account.id, session, id]);
        if (prior[0]?.[0] === 1 && !manual) { continue; }
        await this.db.run('INSERT OR IGNORE INTO turns VALUES(?,?,?,?,0)', [account.id, session, id, asked]);
        await this.db.run('UPDATE turns SET asked=CASE WHEN asked=0 THEN ? ELSE asked END,suppressed=0 WHERE account=? AND session=? AND id=?', [asked, account.id, session, id]);
        const clock = await this.db.rows('SELECT asked FROM turns WHERE account=? AND session=? AND id=?', [account.id, session, id]);
        await this.db.run('UPDATE records SET asked=? WHERE account=? AND session=? AND turn=? AND asked=0', [clock[0][0], account.id, session, id]);
        for (const message of turn['messages'] as ArchiveObject[] || []) { await this.storeRecord(account, session, id, clock[0][0] as number, message, synced); }
      }
      for (const key of event['deletedKeys'] as string[] || []) {
        await this.db.run('DELETE FROM records WHERE account=? AND session=? AND key=?', [account.id, session, key]);
        await this.db.run('INSERT INTO deleted VALUES(?,?,?,?) ON CONFLICT(account,session,key) DO UPDATE SET synced=MAX(synced,excluded.synced)', [account.id, session, key, synced]);
      }
      if (!active()) { throw new Error('保存已停止'); }
    });
  }
  private async storeRecord(account: ArchiveAccount, session: string, turn: string, asked: number, message: ArchiveObject, synced: number): Promise<void> {
    const key = message['key'] as string, version = message['version'] as string;
    if (!key || !version) { throw new Error('无效离线记录'); }
    const deleted = await this.db.rows('SELECT synced FROM deleted WHERE account=? AND session=? AND key=?', [account.id, session, key]);
    if (deleted.length && synced <= (deleted[0][0] as number)) { return; }
    const prior = await this.db.rows('SELECT version,synced FROM records WHERE account=? AND session=? AND key=?', [account.id, session, key]);
    const same = !prior.length || synced >= (prior[0][1] as number);
    if (!same && prior[0][0] !== version) { return; }
    const row = JSON.parse(JSON.stringify(message['row'] || {})) as ArchiveObject;
    row['key'] = key; row['version'] = version; row['turnId'] = turn; row['role'] = message['role'] || row['role'] || 'assistant';
    const position = Number(message['order'] || row['order'] || 0);
    let text = (message['text'] || row['text'] || '') as string;
    const parts = message['bodyParts'] as Record<string, ArchiveObject> || {};
    const part = message['bodyPart'] as ArchiveObject; if (part) { parts[String(part['offset'])] = part; }
    if (text.length > 6000) {
      if (!row['truncated'] && !Object.keys(parts).length) {
        for (let offset = 0; offset < text.length;) {
          let end = Math.min(offset + 16000, text.length);
          if (end < text.length && text.charCodeAt(end - 1) >= 0xd800 && text.charCodeAt(end - 1) <= 0xdbff) { end--; }
          parts[String(offset)] = { 'offset': offset, 'text': text.slice(offset, end), 'next': end < text.length ? end : null }; offset = end;
        }
      }
      row['truncated'] = true; let end = 6000;
      if (text.charCodeAt(end - 1) >= 0xd800 && text.charCodeAt(end - 1) <= 0xdbff) { end--; } text = text.slice(0, end);
    }
    row['text'] = text;
    if (same) {
      if (prior.length && prior[0][0] !== version) { await this.db.run('DELETE FROM parts WHERE account=? AND session=? AND key=?', [account.id, session, key]); }
      const process = row['kind'] === 'processPage' || row['interaction'] === 'response' ||
        !['assistant', 'user', 'error', 'fileChanges'].includes(row['role'] as string);
      if (process && row['kind'] !== 'processPage') {
        const header = await this.db.rows('SELECT content FROM records WHERE account=? AND session=? AND turn=? AND visible=1 AND position<? ORDER BY position DESC,key DESC LIMIT 1', [account.id, session, turn, position]);
        const before = header.length ? JSON.parse(header[0][0] as string) as ArchiveObject : null;
        if (!before || before['kind'] !== 'processPage') {
          const anchor = before ? before['key'] as string : 'start', headerKey = 'offline-process:' + turn + ':' + anchor;
          const summary: ArchiveObject = { 'key': headerKey, 'kind': 'processPage', 'role': 'activity', 'text': '',
            'turnId': turn, 'version': version, 'turnStatus': row['turnStatus'], 'turnStartedAt': row['turnStartedAt'],
            'turnCompletedAt': row['turnCompletedAt'], 'turnCompletionKnown': row['turnCompletionKnown'] };
          await this.db.run('INSERT OR IGNORE INTO records(account,session,key,turn,asked,position,visible,version,synced,content,bytes) VALUES(?,?,?,?,?,?,?,?,?,?,?)', [account.id, session, headerKey, turn, asked, position - 0.25, 1, version, synced, JSON.stringify(summary), 512]);
        }
      }
      const encoded = JSON.stringify(row);
      const status = row['status'] as string;
      const notice = ['pendingApproval', 'waitingForApproval'].includes(status) ? 2 :
        ['failed', 'error', 'errored'].includes(status) ? 1 : 0;
      await this.db.run('INSERT INTO records(account,session,key,turn,asked,position,visible,version,synced,content,bytes,needs_parts,process_notice) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(account,session,key) DO UPDATE SET turn=excluded.turn,asked=CASE WHEN excluded.asked=0 THEN records.asked ELSE excluded.asked END,position=excluded.position,visible=excluded.visible,version=excluded.version,synced=excluded.synced,content=excluded.content,bytes=excluded.bytes,needs_parts=excluded.needs_parts,process_notice=excluded.process_notice',
        [account.id, session, key, turn, asked, position, row['kind'] === 'processPage' || !process ? 1 : 0, version, synced, encoded, encoded.length * 3, row['truncated'] ? 1 : 0, notice]);
      await this.db.run('DELETE FROM deleted WHERE account=? AND session=? AND key=?', [account.id, session, key]);
    }
    for (const offset of Object.keys(parts)) {
      const part = parts[offset];
      if (String(part['offset']) !== offset || typeof part['text'] !== 'string' || (part['text'] as string).length > 65536 ||
        part['next'] !== null && (!Number.isSafeInteger(part['next']) || (part['next'] as number) <= Number(offset))) { throw new Error('无效离线正文块'); }
      await this.db.run('INSERT OR REPLACE INTO parts(account,session,key,offset,version,content,characters,next_offset,code_points) VALUES(?,?,?,?,?,?,?,?,?)',
        [account.id, session, key, Number(offset), version, JSON.stringify(part), (part['text'] as string).length, part['next'] as number | null, this.pointCount(part['text'] as string)]);
    }
    if (Object.keys(parts).length) { await this.finishParts(account, session, key, version); }
  }
  async list(account: ArchiveAccount): Promise<ArchiveObject> {
    await this.current(account, false);
    const sessions: ArchiveObject[] = [];
    for (const row of await this.db.rows('SELECT s.id,s.title,s.synced FROM sessions s WHERE account=? AND EXISTS(SELECT 1 FROM records r WHERE r.account=s.account AND r.session=s.id) ' +
      'UNION ALL SELECT c.session,c.title,c.changed FROM composer c WHERE c.account=? AND c.active=1 AND c.session NOT LIKE ? AND c.session NOT LIKE ? ' +
      'AND NOT EXISTS(SELECT 1 FROM records r WHERE r.account=c.account AND r.session=c.session) ' +
      'AND NOT EXISTS(SELECT 1 FROM composer d WHERE d.account=c.account AND d.session=?||c.session AND d.active=1) ' +
      'UNION ALL SELECT s.session,c.title,c.changed FROM offline_scopes s JOIN composer c ON c.account=s.account AND c.session=?||s.session ' +
      'WHERE s.account=? AND c.active=1 AND s.session<>? AND NOT EXISTS(SELECT 1 FROM records r WHERE r.account=s.account AND r.session=s.session) ORDER BY 3 DESC,1',
      [account.id, account.id, OfflineArchive.onlineDraftPrefix + '%', OfflineArchive.copyDraftPrefix + '%',
        OfflineArchive.copyDraftPrefix, OfflineArchive.copyDraftPrefix, account.id, ''])) {
      sessions.push({ 'id': row[0] as string, 'title': row[1] as string, 'syncedAt': row[2] as number });
    }
    return { 'sessions': sessions, 'name': account.name, 'composerWritable': account.status === 'valid' };
  }
  async available(): Promise<ArchiveAccount[]> {
    const rows = await this.db.rows('SELECT a.* FROM accounts a WHERE EXISTS(SELECT 1 FROM records r WHERE r.account=a.id) ' +
      'OR EXISTS(SELECT 1 FROM preview_cache p WHERE p.account=a.id) OR EXISTS(SELECT 1 FROM offline_jobs j WHERE j.account=a.id) ' +
      'OR EXISTS(SELECT 1 FROM offline_files f WHERE f.account=a.id) ' +
      'OR EXISTS(SELECT 1 FROM composer c WHERE c.account=a.id AND c.active=1 AND c.session NOT LIKE ?) ORDER BY a.name,a.id',
      [OfflineArchive.onlineDraftPrefix + '%']);
    return rows.map(row => this.accountRow(row));
  }
  async page(account: ArchiveAccount, session: string, event: ArchiveObject): Promise<ArchiveObject | null> {
    const current = await this.current(account, false), mode = event['mode'] as string || 'recent';
    let saved = await this.db.rows('SELECT title,synced,complete FROM sessions WHERE account=? AND id=?', [current.id, session]);
    if (!saved.length) {
      const id = await this.copyOwner(account, session) ? OfflineArchive.copyDraftPrefix + session : session;
      saved = await this.db.rows('SELECT title,changed,0 AS complete FROM composer WHERE account=? AND session=? AND active=1', [current.id, id]);
    }
    if (!saved.length) { return null; }
    if (mode === 'body') { return this.body(current, session, event); }
    const values: ArchiveValue[] = [current.id, session]; let filter = ' AND visible=1', sort = 'asked DESC,turn DESC,position DESC,key DESC';
    if (mode === 'process') {
      const header = await this.db.rows('SELECT turn,position FROM records WHERE account=? AND session=? AND key=? AND visible=1', [current.id, session, event['key'] as string]);
      if (!header.length) { return null; }
      const end = await this.db.rows('SELECT position FROM records WHERE account=? AND session=? AND turn=? AND visible=1 AND position>? ORDER BY position,key LIMIT 1', [current.id, session, header[0][0], header[0][1]]);
      filter = ' AND visible=0 AND turn=? AND position>? AND position<?'; values.push(header[0][0], header[0][1], end.length ? end[0][0] : Number.MAX_VALUE); sort = 'position,key';
    }
    const cursor = event[mode === 'process' ? 'after' : 'before'] as string;
    if (cursor) {
      const parts = JSON.parse(cursor) as ArchiveValue[];
      if (parts.length !== 7 || parts[0] !== session || parts[1] !== current.revision || parts[2] !== current.epoch) { return null; }
      if (mode === 'process') { filter += ' AND (position,key)>(?,?)'; values.push(parts[5], parts[6]); }
      else { filter += ' AND (asked,turn,position,key)<(?,?,?,?)'; values.push(parts[3], parts[4], parts[5], parts[6]); }
    }
    const candidates = await this.db.rows('SELECT key,turn,asked,position,bytes FROM records WHERE account=? AND session=?' + filter + ' ORDER BY ' + sort + ' LIMIT 41', values);
    const selected: ArchiveValue[][] = []; let bytes = 0;
    for (const entry of candidates.slice(0, 40)) { if (selected.length && bytes + (entry[4] as number) > 192 * 1024) { break; } selected.push(entry); bytes += entry[4] as number; }
    const rows: ArchiveObject[] = [], turns: Record<string, ArchiveObject> = {}; let position = 0;
    // Keep the byte budget on the key query, then fetch only those records in
    // one round trip. IN has no ordering guarantee, so follow the cursor order.
    const contents = new Map<string, string>();
    if (selected.length) {
      const keys = selected.map(entry => entry[0] as string);
      const records = await this.db.rows('SELECT key,content FROM records WHERE account=? AND session=? AND key IN (' +
        keys.map(() => '?').join(',') + ')', [current.id, session, ...keys]);
      for (const record of records) { contents.set(record[0] as string, record[1] as string); }
      if (contents.size !== selected.length) { return null; }
    }
    // Aggregate only the selected synthetic segments. The same bounds as
    // process paging keep adjacent segments separate even after deletions.
    const summaries = new Map<string, ArchiveValue[]>();
    const headers = selected.map(entry => entry[0] as string).filter(key => key.startsWith('offline-process:'));
    if (mode !== 'process' && headers.length) {
      const groups = await this.db.rows('SELECT h.key,COUNT(r.key),MIN(r.process_notice),MAX(r.process_notice) FROM records h ' +
        'JOIN records r ON r.account=h.account AND r.session=h.session AND r.turn=h.turn AND r.visible=0 AND r.position>h.position ' +
        'AND r.position<COALESCE((SELECT n.position FROM records n WHERE n.account=h.account AND n.session=h.session ' +
        'AND n.turn=h.turn AND n.visible=1 AND n.position>h.position ORDER BY n.position,n.key LIMIT 1),?) ' +
        'WHERE h.account=? AND h.session=? AND h.visible=1 AND h.key IN (' + headers.map(() => '?').join(',') + ') GROUP BY h.key',
        [Number.MAX_VALUE, current.id, session, ...headers]);
      for (const group of groups) { summaries.set(group[0] as string, group); }
    }
    for (const entry of mode === 'process' ? selected : [...selected].reverse()) {
      const row = JSON.parse(contents.get(entry[0] as string)!) as ArchiveObject; row['order'] = position++;
      const id = row['turnId'] as string;
      const turn: ArchiveObject = turns[id] || { 'id': id, 'processes': [] } as ArchiveObject;
      for (const pair of [['turnStatus', 'status'], ['turnStartedAt', 'startedAt'], ['turnCompletedAt', 'completedAt'], ['turnCompletionKnown', 'completionKnown'], ['turnError', 'error']]) {
        if (row[pair[0]] !== undefined) { turn[pair[1]] = row[pair[0]]; }
      }
      if (row['kind'] === 'processPage' && mode !== 'process') {
        const summary = summaries.get(entry[0] as string);
        if (summary) {
          row['processCount'] = summary[1] as number;
          row['processAlert'] = summary[3] === 2 ? 'approval' : summary[3] === 1 ? 'failed' : summary[2] === -1 ? 'unknown' : '';
        }
        (turn['processes'] as ArchiveObject[]).push({ 'key': row['key'], 'version': row['version'], 'order': row['order'], 'processCursor': row['key'],
          'processCount': row['processCount'], 'reasoningCount': row['reasoningCount'], 'processAlert': row['processAlert'] });
      } else { rows.push(row); }
      turns[id] = turn;
    }
    const tail = selected[selected.length - 1];
    const next = tail && candidates.length > selected.length ? JSON.stringify([session, current.revision, current.epoch, tail[2], tail[1], tail[3], tail[0]]) : null;
    return { 'recordPage': 1, 'id': session, 'title': saved[0][0] as string, 'syncedAt': saved[0][1] as number, 'gaps': saved[0][2] !== 1 || await this.hasGaps(current, session),
      'rows': rows, 'index': rows, 'turns': Object.values(turns), 'before': mode === 'process' ? null : next, 'next': mode === 'process' ? next : null, 'hasMore': next !== null, 'readRecords': selected.length };
  }
  // Only a chain already proved complete at import may be traversed out
  // of order. Local offsets can count UTF-16 units or Unicode scalars.
  async savedChunk(account: ArchiveAccount, session: string, key: string, version: string, offset: number): Promise<ArchiveObject | null> {
    const rows = await this.db.rows('SELECT p.content,p.characters,p.code_points,p.next_offset,' +
      '(SELECT b.offset FROM parts b WHERE b.account=p.account AND b.session=p.session AND b.key=p.key ' +
      'AND b.version=p.version AND b.offset<p.offset AND b.next_offset=p.offset ORDER BY b.offset DESC LIMIT 1) AS prior ' +
      'FROM parts p JOIN finished_records f ON f.account=p.account AND f.session=p.session AND f.key=p.key AND f.version=p.version ' +
      'JOIN records r ON r.account=p.account AND r.session=p.session AND r.key=p.key AND r.version=p.version ' +
      'WHERE p.account=? AND p.session=? AND p.key=? AND p.version=? AND p.offset=? AND f.length>1048576',
      [account.id, session, key, version, offset]);
    if (!rows.length) { return null; }
    const record = rows[0], part = JSON.parse(record[0] as string) as ArchiveObject, text = part['text'];
    if (typeof text !== 'string' || !text || text.length > 65536 || text.length !== record[1] ||
        this.pointCount(text) !== record[2] || part['offset'] !== offset || part['next'] !== record[3] ||
        (offset && record[4] === null)) { throw new Error('离线正文已变化'); }
    part['key'] = key; part['version'] = version; part['prior'] = record[4] === null ? -1 : Number(record[4]);
    return part;
  }
  async body(account: ArchiveAccount, session: string, event: ArchiveObject): Promise<ArchiveObject | null> {
    const rows = await this.db.rows('SELECT p.content FROM parts p JOIN records r ON r.account=p.account AND r.session=p.session AND r.key=p.key AND r.version=p.version WHERE p.account=? AND p.session=? AND p.key=? AND p.version=? AND p.offset=?',
      [account.id, session, event['key'] as string, event['version'] as string, Number(event['offset'] || 0)]);
    if (!rows.length) { return null; }
    const part = JSON.parse(rows[0][0] as string) as ArchiveObject; part['key'] = event['key']; part['version'] = event['version']; return part;
  }
  async storePart(account: ArchiveAccount, session: string, key: string, version: string, part: ArchiveObject): Promise<void> {
    await this.current(account);
    const row = await this.db.rows('SELECT version FROM records WHERE account=? AND session=? AND key=?', [account.id, session, key]);
    if (!row.length || row[0][0] !== version) { return; }
    await this.db.run('INSERT OR REPLACE INTO parts(account,session,key,offset,version,content,characters,next_offset,code_points) VALUES(?,?,?,?,?,?,?,?,?)',
      [account.id, session, key, Number(part['offset']), version, JSON.stringify(part), (part['text'] as string).length, part['next'] as number | null, this.pointCount(part['text'] as string)]);
    await this.finishParts(account, session, key, version);
  }
  private pointCount(text: string): number {
    let count = text.length;
    for (let i = 0; i < text.length; i++) {
      const code = text.charCodeAt(i);
      if (code < 0xd800 || code > 0xdfff) { continue; }
      const low = text.charCodeAt(++i);
      if (code > 0xdbff || !(low >= 0xdc00 && low <= 0xdfff)) { return -1; }
      count--;
    }
    return count;
  }
  private async finishParts(account: ArchiveAccount, session: string, key: string, version: string): Promise<void> {
    const identity: ArchiveValue[] = [account.id, session, key, version];
    // A same-version replacement can also invalidate old completion evidence.
    await this.db.run('DELETE FROM finished_records WHERE account=? AND session=? AND key=? AND version=?', identity);
    const tail = await this.db.rows('SELECT 1 FROM parts WHERE account=? AND session=? AND key=? AND version=? AND next_offset IS NULL LIMIT 1', identity);
    if (!tail.length) { return; }
    const rows = await this.db.rows('SELECT offset,characters,next_offset,code_points FROM parts WHERE account=? AND session=? AND key=? AND version=? ORDER BY offset', identity);
    let units = 0, points = 0, next = 0, complete = false, byUnits = true, byPoints = true;
    for (const row of rows) {
      if (complete || row[0] !== next || (row[1] as number) < 0) { return; }
      let size = row[3] as number;
      if (size < 0) {
        // An old database has UTF-16 counts only. Read one chunk at a time,
        // only for the version currently being completed, never on startup.
        const part = await this.body(account, session, { 'key': key, 'version': version, 'offset': next });
        if (!part || typeof part['text'] !== 'string' || (part['text'] as string).length !== row[1] ||
            part['offset'] !== next || part['next'] !== row[2]) { return; }
        size = this.pointCount(part['text'] as string);
        if (size < 0) { return; }
        await this.db.run('UPDATE parts SET code_points=? WHERE account=? AND session=? AND key=? AND version=? AND offset=?',
          [size, account.id, session, key, version, next]);
      }
      units += row[1] as number; points += size; complete = row[2] === null;
      if (!complete) {
        next = row[2] as number;
        byUnits = byUnits && next === units;
        byPoints = byPoints && next === points;
        if (!byUnits && !byPoints) { return; }
      }
    }
    // History-transfer manifests always compare JavaScript string length.
    if (complete) { await this.db.run('INSERT OR REPLACE INTO finished_records VALUES(?,?,?,?,?)', [account.id, session, key, version, units]); }
  }
  async hasGaps(account: ArchiveAccount, session: string): Promise<boolean> {
    const rows = await this.db.rows('SELECT 1 FROM records r WHERE r.account=? AND r.session=? AND r.needs_parts=1 AND NOT EXISTS(SELECT 1 FROM finished_records f WHERE f.account=r.account AND f.session=r.session AND f.key=r.key AND f.version=r.version) LIMIT 1', [account.id, session]);
    return rows.length > 0;
  }
  async clear(account: ArchiveAccount, start: number, end: number, eraseComposer: boolean = false,
    allowed?: () => boolean): Promise<void> {
    await this.transaction(async () => {
      const current = await this.account(account.id);
      if (!current || current.epoch !== account.epoch) { throw new Error('离线身份已变化'); }
      if (allowed) {
        const protectedRows = await this.db.rows("SELECT 1 FROM composer WHERE account=? AND (pending<>0 OR active<>0 OR session LIKE ?) " +
          "UNION ALL SELECT 1 FROM offline_jobs WHERE account=? AND job='' UNION ALL SELECT 1 FROM transfer_tasks WHERE account=? LIMIT 1",
          [account.id, OfflineArchive.onlineDraftPrefix + '%', account.id, account.id]);
        if (current.status !== account.status || current.gateway !== account.gateway || current.identity !== account.identity ||
            current.revision !== account.revision || this.captures.has(account.id) || !allowed() || protectedRows.length) {
          throw new Error('草稿、待核对内容或使用状态已变化');
        }
      }
      await this.db.run('DELETE FROM launch_pages WHERE account=?', [current.id]);
      await this.db.run('DELETE FROM startup_candidates WHERE account=?', [current.id]);
      await this.db.run('UPDATE accounts SET revision=revision+1 WHERE id=?', [current.id]);
      await this.db.run('INSERT INTO clears SELECT id,revision,?,? FROM accounts WHERE id=?', [start, end, current.id]);
      await this.db.run('DELETE FROM records WHERE account=? AND asked>=? AND asked<?', [current.id, start, end]);
      if (eraseComposer) {
        await this.db.run('DELETE FROM composer WHERE account=?', [current.id]);
        await this.db.run('DELETE FROM offline_scopes WHERE account=?', [current.id]);
        await this.db.run('DELETE FROM offline_jobs WHERE account=?', [current.id]);
      }
      await this.db.run('UPDATE turns SET suppressed=1 WHERE account=? AND asked>=? AND asked<?', [current.id, start, end]);
      await this.db.run('DELETE FROM items WHERE account=? AND asked>=? AND asked<?', [current.id, start, end]);
      await this.db.run('DELETE FROM chunks WHERE account=? AND version NOT IN(SELECT version FROM items WHERE account=?)', [current.id, current.id]);
      if (allowed && (!allowed() || this.captures.has(account.id))) { throw new Error('离线身份已变化'); }
    });
    await this.db.run('VACUUM');
  }
}
