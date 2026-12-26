import { ArchiveAccount, OfflineArchive, ArchiveObject } from './OfflineArchive';
import { OfflineAccess } from './OnlineReader';
import { HistoryTransfer } from './HistoryTransfer';

// A separate cleanup generation keeps an in-flight native capture from
// restoring a deleted copy. It never invalidates a live reader or its outbox.
export async function offlineStamp(archive: OfflineArchive, account: ArchiveAccount): Promise<number> {
  const rows = await archive.db.rows("SELECT stamp FROM offline_scopes WHERE account=? AND session=''", [account.id]);
  return rows.length ? Number(rows[0][0]) : 0;
}
export async function bumpOfflineStamp(archive: OfflineArchive, account: ArchiveAccount): Promise<void> {
  await archive.db.run("INSERT INTO offline_scopes VALUES(?,'','',1) ON CONFLICT(account,session) DO UPDATE SET stamp=stamp+1", [account.id]);
}
export async function collectOfflineChunks(archive: OfflineArchive, account: ArchiveAccount, version: string): Promise<void> {
  await archive.db.run('DELETE FROM chunks WHERE account=? AND version=? AND NOT EXISTS(' +
    'SELECT 1 FROM items i WHERE i.account=chunks.account AND i.version=chunks.version)', [account.id, version]);
}

export class OfflineStore {
  private access: OfflineAccess;
  private session: string;
  private stamp: number = -1;
  private original: string = '';
  private existed: boolean = false;
  private owner: string = '';
  private complete: boolean = false;
  private synced: number = 0;
  constructor(access: OfflineAccess, session: string) {
    this.access = access; this.session = session;
  }
  private async snapshot(): Promise<string> {
    const archive = this.access.archive, account = this.access.account;
    const current = await archive.current(account);
    if (!this.access.current() || current.revision !== account.revision || !this.session ||
        !/^[a-f0-9]{64}$/.test(this.access.owner)) { throw new Error('账户或保存位置已变化'); }
    const metadata = await archive.db.rows('SELECT s.synced,s.complete,(SELECT COUNT(*) FROM records r WHERE r.account=s.account AND r.session=s.id) AS copies ' +
      'FROM sessions s WHERE s.account=? AND s.id=?', [account.id, this.session]);
    this.existed = !!metadata.length && Number(metadata[0][2]) > 0;
    this.synced = metadata.length ? Number(metadata[0][0]) : 0;
    this.complete = this.existed && metadata[0][1] === 1;
    this.owner = await archive.copyOwner(account, this.session);
    return JSON.stringify([this.owner, metadata]);
  }
  async begin(batch: boolean): Promise<boolean> {
    return await this.access.archive.serial(async () => {
      this.original = await this.snapshot();
      if (batch && this.existed) { return false; }
      if (this.owner ? this.owner !== this.access.owner : this.existed) {
        throw new Error('已有副本属于旧版本或其他来源，已保留原记录');
      }
      this.stamp = await offlineStamp(this.access.archive, this.access.account);
      return true;
    }) as boolean;
  }
  private async verify(): Promise<void> {
    if (this.stamp < 0 || this.original !== await this.snapshot() ||
        this.stamp !== await offlineStamp(this.access.archive, this.access.account) || !this.access.current()) {
      throw new Error('本机副本已变化，请重新核对');
    }
  }
  // Persist intent before POST. A missing job id is an unknown receipt,
  // never an instruction to prepare a second manifest automatically.
  async job(source: string, reset: boolean): Promise<string | null> {
    const archive = this.access.archive, account = this.access.account;
    return await archive.serial(async () => {
      await this.verify();
      const rows = await archive.db.rows('SELECT owner,source,job FROM offline_jobs WHERE account=? AND session=?',
        [account.id, this.session]);
      if (rows.length && (rows[0][0] !== this.access.owner || rows[0][1] !== source)) {
        throw new Error('附件进度属于其他账号或来源，请核对原会话');
      }
      if (rows.length && !reset) {
        if (rows[0][1] !== source || !/^[0-9a-f]{32}$/.test(String(rows[0][2]))) {
          throw new Error('上次附件清单待核对，未自动重试');
        }
        return String(rows[0][2]);
      }
      await archive.db.run('INSERT OR REPLACE INTO offline_jobs VALUES(?,?,?,?,?)',
        [account.id, this.session, this.access.owner, source, '']);
      return null;
    }) as string | null;
  }
  async receipt(source: string, id: string): Promise<void> {
    const archive = this.access.archive, account = this.access.account;
    await archive.serial(async () => {
      await this.verify();
      const values = [account.id, this.session, this.access.owner, source];
      const rows = await archive.db.rows('SELECT job FROM offline_jobs WHERE account=? AND session=? AND owner=? AND source=?', values);
      if (!rows.length || rows[0][0] !== '' || !/^[0-9a-f]{32}$/.test(id)) { throw new Error('附件清单回执待核对'); }
      await archive.db.run('UPDATE offline_jobs SET job=? WHERE account=? AND session=? AND owner=? AND source=?',
        [id, account.id, this.session, this.access.owner, source]);
      return null;
    });
  }
  async commit(title: string, turns: ArchiveObject[], complete: boolean, attachments: ArchiveObject[],
    transfer: HistoryTransfer): Promise<void> {
    const archive = this.access.archive, account = this.access.account, session = this.session;
    const synced = Math.max(Date.now(), this.synced + 1);
    if (!turns.length || this.complete && !complete) { throw new Error('未用部分内容覆盖已有完整副本'); }
    const event: ArchiveObject = { 'sessionId': session, 'title': title, 'turns': turns, 'syncedAt': synced,
      'clearRevision': account.revision, 'source': 'manual', 'complete': complete };
    await archive.serial(async () => {
      await archive.merge(account, event, async () => {
        await this.verify();
        if (this.existed) {
          const existing = await archive.db.rows('SELECT key FROM records WHERE account=? AND session=? AND key NOT LIKE ?',
            [account.id, session, 'offline-process:%']);
          const keys = new Set<string>();
          for (const turn of turns) {
            for (const message of turn['messages'] as ArchiveObject[]) { keys.add(String(message['key'])); }
          }
          if (existing.some(row => !keys.has(String(row[0])))) { throw new Error('已保留范围更广的原副本'); }
        }
        const files = await archive.db.rows('SELECT turn,key,version FROM attachment_keys WHERE account=? AND session=?',
          [account.id, session]);
        if (files.some(row => !attachments.some((item: ArchiveObject) => item['turnId'] === row[0] &&
            item['attachmentKey'] === row[1] && item['version'] === row[2]))) {
          throw new Error('已保留包含原附件的副本，请同时保存附件');
        }
        if (!this.access.current()) { throw new Error('已停止读取'); }
        await archive.db.run('DELETE FROM sessions WHERE account=? AND id=?', [account.id, session]);
        await archive.db.run('INSERT OR REPLACE INTO offline_scopes VALUES(?,?,?,?)', [account.id, session, this.access.owner, synced]);
        for (const file of attachments) {
          if (file['sessionId'] !== session || file['copyOwner'] !== this.access.owner || !this.access.current()) {
            throw new Error('附件归属已变化');
          }
          await transfer.linkVerified(account, file);
        }
        if (attachments.length) {
          await archive.db.run('DELETE FROM offline_jobs WHERE account=? AND session=? AND owner=?', [account.id, session, this.access.owner]);
        }
        await bumpOfflineStamp(archive, account);
      }, this.access.current);
      return null;
    });
  }
}
