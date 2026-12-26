import { ArchiveObject } from './OfflineArchive';
import { HistoryTransfer } from './HistoryTransfer';
import { OfflineAccess, SessionTarget } from './OnlineReader';
import { OfflineStore } from './OfflineStore';

const hash = /^[0-9a-f]{64}$/;
const ticket = /^[0-9a-f]{32}$/;
const maxFile = 20 * 1024 * 1024;
const maxTotal = 100 * 1024 * 1024;

// The transfer directory, exact native row and original attachment must
// all agree. A thumbnail, display path or web address is never a file id.
export class OfflineFiles {
  private access: OfflineAccess;
  private store: OfflineStore;
  private session: string;
  private target: SessionTarget;
  private transfers: HistoryTransfer;
  private source: string = '';
  private job: string = '';
  private total: number = 0;
  private free: number = 0;
  private items: ArchiveObject[] = [];
  private events: ArchiveObject[] = [];
  private progress: (count: number) => void;
  constructor(access: OfflineAccess, store: OfflineStore, session: string, transfers: HistoryTransfer,
    progress: (count: number) => void) {
    this.access = access; this.store = store; this.session = session; this.target = new SessionTarget(session);
    this.transfers = transfers; this.progress = progress;
  }
  private require(ok: boolean): void {
    if (!ok || !this.access.current()) { throw new Error('附件未通过校验，请重新准备附件'); }
  }
  private matches(row: ArchiveObject): boolean {
    return !!row && row['cacheSessionId'] === this.session && row['sessionId'] === this.target.id &&
      row['archived'] === false && row['client'] === this.target.provider.split(':')[0] &&
      row['host'] === this.target.host && hash.test(String(row['id'])) &&
      row['entry'] === (this.target.provider === 'codex' ? this.target.host : this.target.provider);
  }
  private async catalog(): Promise<void> {
    let cursor = 0;
    for (let page = 0; page < 2000; page++) {
      const data = await this.access.request('catalog?cursor=' + String(cursor));
      const rows = data['sessions'] as ArchiveObject[];
      this.require(Array.isArray(rows) && rows.length <= 100);
      for (const item of rows) {
        if (!this.matches(item)) { continue; }
        this.require(!this.source); this.source = String(item['id']);
      }
      if (data['nextCursor'] === null) {
        if (!this.source) { throw new Error('原会话不支持附件保存，可仅保存正文'); }
        return;
      }
      cursor += rows.length;
      this.require(!!rows.length && data['nextCursor'] === String(cursor));
    }
    throw new Error('附件目录过长，请仅保存正文');
  }
  private async prepare(reset: boolean): Promise<void> {
    await this.catalog();
    const existing = await this.store.job(this.source, reset);
    if (existing) { this.job = existing; return; }
    try {
      const result = await this.access.request('manifest', this.source);
      this.require(ticket.test(String(result['id'])) && result['status'] === 'preparing' &&
        result['sessionCount'] === 1 && result['estimate'] === false);
      this.job = String(result['id']);
      await this.store.receipt(this.source, this.job);
    } catch {
      throw new Error('附件清单回执待核对，未自动重试');
    }
  }
  private async manifest(): Promise<void> {
    let cursor = 'a0', polls = 0;
    const seen = new Set<string>();
    while (this.access.current() && seen.size < 2000) {
      const page = await this.access.request('manifest?id=' + this.job + '&cursor=' + cursor);
      this.require(page['id'] === this.job && page['sessionCount'] === 1 && page['estimate'] === false);
      if (page['status'] === 'preparing') {
        if (++polls > 80) { throw new Error('附件仍在准备，可稍后继续'); }
        await new Promise<void>((resolve) => { setTimeout(resolve, 750); });
        continue;
      }
      this.require(page['status'] === 'ready' && page['failedSessions'] === 0 && Array.isArray(page['items']));
      for (const item of page['items'] as ArchiveObject[]) {
        const source = item['session'] as ArchiveObject;
        this.require(this.matches(source) && source['id'] === this.source && item['cacheSessionId'] === this.session &&
          item['kind'] === 'attachment' && hash.test(String(item['id'])) && hash.test(String(item['version'])) &&
          item['chunkBytes'] === HistoryTransfer.CHUNK);
        if (item['variant'] !== 'original') { continue; }
        this.require(this.items.length < 2048);
        this.items.push(item);
      }
      if (page['nextCursor'] === null) { return; }
      seen.add(cursor); cursor = String(page['nextCursor']);
      this.require(/^a[0-9]{1,15}$/.test(cursor) && !seen.has(cursor));
    }
    throw new Error('附件清单过长，请仅保存正文');
  }
  private async receive(item: ArchiveObject): Promise<void> {
    const size = Number(item['bytes']), media = item['mime'] as string;
    this.require(Number.isSafeInteger(item['bytes']) && size > 0 &&
      /^[a-zA-Z0-9.+-]+\/[a-zA-Z0-9.+-]+$/.test(media));
    if (size > maxFile || this.total + size > maxTotal || this.total + size + 1048576 > this.free) {
      throw new Error('附件过大或存储空间不足，可仅保存正文');
    }
    this.total += size;
    const event: ArchiveObject = { 'kind': 'attachment', 'version': item['version'], 'bytes': size, 'mediaType': media,
      'copyOwner': this.access.owner,
      'sessionId': this.session, 'turnId': item['turnId'], 'questionTime': item['questionTime'],
      'clearRevision': this.access.account.revision, 'attachmentKey': item['attachmentKey'] };
    const chunks = item['chunks'] as ArchiveObject[];
    for (let offset = 0; offset < size; offset += HistoryTransfer.CHUNK) {
      const index = offset / HistoryTransfer.CHUNK, length = Math.min(HistoryTransfer.CHUNK, size - offset);
      const query = '?id=' + this.job + '&item=' + item['id'];
      const part = Array.isArray(chunks) ? chunks[index] :
        await this.access.request('chunk' + query + '&index=' + String(index));
      this.require(!!part && part['index'] === index && part['offset'] === offset && part['bytes'] === length &&
        hash.test(String(part['sha256'])));
      const chunk = JSON.parse(JSON.stringify(event)) as ArchiveObject;
      chunk['index'] = index; chunk['offset'] = offset; chunk['sha256'] = part['sha256'];
      chunk['url'] = '/api/history-transfer/content' + query + '&offset=' + String(offset) + '&length=' + String(length);
      const reply = await this.access.fetch(this.transfers, chunk) as ArchiveObject;
      if (reply?.['reason'] === 'network') { throw new Error('请在非计费网络下继续准备附件'); }
      this.require(reply?.['saved'] === true);
    }
    const checked = await this.transfers.commit(this.access.account, event, true, this.access.current, true);
    this.require(checked['saved'] === true);
    this.events.push(event); this.progress(this.events.length);
  }
  async run(messages: ArchiveObject[], reset: boolean): Promise<ArchiveObject[]> {
    const work = messages.filter((message: ArchiveObject) => {
      const row = message['row'] as ArchiveObject;
      return row['interaction'] !== 'response' && !!(row['attachments'] as ArchiveObject[])?.some(
        (file: ArchiveObject) => !!file['uploadId'] || !!file['desktopId']);
    });
    if (!work.length) { return []; }
    const info = await this.access.archive.serial(() => this.transfers.stats(this.access.account)) as ArchiveObject;
    if (!info['allowTransfer']) { throw new Error('请在非计费网络下继续准备附件'); }
    this.free = Number(info['freeBytes']);
    this.require(Number.isSafeInteger(this.free) && this.free > 0);
    await this.prepare(reset); await this.manifest();
    const aliases = new Set<string>();
    for (const message of work) {
      const row = message['row'] as ArchiveObject;
      for (const file of row['attachments'] as ArchiveObject[]) {
        const field = file['uploadId'] ? 'uploadId' : 'desktopId', alias = file[field];
        if (!alias) { continue; }
        const key = JSON.stringify([row['turnId'], alias]);
        const matches = this.items.filter((item: ArchiveObject) => item['recordKey'] === message['key'] &&
          item['recordVersion'] === message['version'] && item['turnId'] === row['turnId'] &&
          item[field] === alias && item['attachmentKey'] === alias && item['name'] === file['name']);
        this.require(matches.length === 1);
        const selected = matches[0];
        if (!aliases.has(key)) { await this.receive(selected); aliases.add(key); }
        else { this.require(this.events.some((item: ArchiveObject) => item['turnId'] === row['turnId'] &&
          item['attachmentKey'] === alias && item['version'] === selected['version'])); }
        file['offlineVersion'] = selected['version']; file['offlineBytes'] = selected['bytes'];
      }
    }
    return this.events;
  }
}
