import { ArchiveAccount, ArchiveObject, OfflineArchive } from './OfflineArchive';

export class SavedFile {
  name: string;
  version: string;
  bytes: number;
  turn: string;
  id: string;
  constructor(item: ArchiveObject, turn: string, key: string, index: number) {
    this.name = String(item['name'] || '附件'); this.turn = turn;
    this.version = /^[0-9a-f]{64}$/.test(String(item['offlineVersion'])) ? String(item['offlineVersion']) : '';
    this.bytes = Number(item['offlineBytes']);
    this.id = JSON.stringify([key, index, this.version]);
  }
  event(session: string): ArchiveObject {
    return { 'name': this.name, 'version': this.version, 'turnId': this.turn, 'sessionId': session };
  }
}

// This local list deliberately has no online locator. A new manifest is
// prepared only from an explicitly requested, newly verified online session.
export class OfflineAttachmentList {
  private archive: OfflineArchive;
  private account: ArchiveAccount;
  private session: string;
  private stamp: number;
  private current: () => boolean;
  private cursor: number = 0;
  more: boolean = true;
  constructor(archive: OfflineArchive, account: ArchiveAccount, session: string, stamp: number, current: () => boolean) {
    this.archive = archive; this.account = account; this.session = session; this.stamp = stamp; this.current = current;
  }
  private async check(): Promise<string> {
    const owner = await this.archive.copyOwner(this.account, this.session);
    const version = await this.archive.db.rows('SELECT s.synced FROM sessions s JOIN offline_scopes o ON ' +
      'o.account=s.account AND o.session=s.id AND o.stamp=s.synced WHERE s.account=? AND s.id=? AND o.owner=?',
      [this.account.id, this.session, owner]);
    if (!owner || !this.current() || version.length !== 1 || version[0][0] !== this.stamp) { throw new Error('本机副本已变化'); }
    return owner;
  }
  async owner(): Promise<string> {
    return await this.archive.serial(() => this.check()) as string;
  }
  async page(): Promise<SavedFile[]> {
    if (!this.more) { return []; }
    return await this.archive.serial(async () => {
      await this.check();
      const rows = await this.archive.db.rows('SELECT rowid,turn,key,content FROM records WHERE account=? AND session=? ' +
        'AND rowid>? AND instr(content,?)>0 ORDER BY rowid LIMIT 21', [this.account.id, this.session, this.cursor, '"attachments":']);
      const files: SavedFile[] = [];
      for (const row of rows.slice(0, 20)) {
        const item = JSON.parse(String(row[3])) as ArchiveObject;
        const parts = item['attachments'] as ArchiveObject[];
        if (!this.current() || !Array.isArray(parts) || parts.length > 100 || item['turnId'] !== row[1] || item['key'] !== row[2]) {
          throw new Error('附件记录无效');
        }
        for (let index = 0; index < parts.length; index++) {
          files.push(new SavedFile(parts[index], String(row[1]), String(row[2]), index));
        }
      }
      this.more = rows.length > 20;
      if (this.more) { this.cursor = Number(rows[19][0]); }
      return files;
    }) as SavedFile[];
  }
  async metadata(file: SavedFile): Promise<ArchiveObject> {
    return await this.archive.serial(async () => {
      const owner = await this.check();
      const data = await this.archive.db.rows('SELECT i.content FROM items i JOIN offline_files f USING(account,version,session,turn) ' +
        'WHERE i.account=? AND i.session=? AND i.turn=? AND i.version=? AND f.owner=?',
        [this.account.id, this.session, file.turn, file.version, owner]);
      if (!this.current() || data.length !== 1 || !file.version) { throw new Error('附件未通过校验'); }
      const item = JSON.parse(String(data[0][0])) as ArchiveObject;
      if (item['copyOwner'] !== owner || item['kind'] !== 'attachment' || item['committed'] !== true ||
          item['version'] !== file.version || item['sessionId'] !== this.session || item['turnId'] !== file.turn ||
          item['bytes'] !== file.bytes || !Number.isSafeInteger(file.bytes) || file.bytes < 1) {
        throw new Error('附件未通过校验');
      }
      return item;
    }) as ArchiveObject;
  }
}
