import { ArchiveObject } from './OfflineArchive';
import { OfflineAccess, OnlineReader, ReaderSnapshot } from './OnlineReader';
import { ReadingChange, ReadingPage, ReadingRoute, ReadingRow, readingPoints } from './ArchiveReader';
import { HistoryTransfer } from './HistoryTransfer';
import { OfflineStore } from './OfflineStore';
import { OfflineFiles } from './OfflineFiles';

export class OfflineSelection {
  proof: ReaderSnapshot;
  rows: ReadingRow[];
  before: string;
  current: () => boolean;
  constructor(proof: ReaderSnapshot, rows: ReadingRow[], before: string, current: () => boolean) {
    this.proof = proof; this.rows = rows.slice(); this.before = before; this.current = current;
  }
}

export class SaveOptions {
  history: boolean = false;
  processes: boolean = false;
  attachments: boolean = false;
  resetFiles: boolean = false;
}

function sameRecord(a: ReaderSnapshot, b: ReaderSnapshot): boolean {
  return !!a.binding && a.binding === b.binding && !a.denied && !b.denied &&
    a.page?.session === a.verifiedSession && b.page?.session === a.verifiedSession &&
    b.verifiedSession === a.verifiedSession && !!a.writerScope && a.writerScope === b.writerScope &&
    !a.sideParent && !b.sideParent && !a.temporary && !b.temporary &&
    a.draftAccount === b.draftAccount && a.draftGateway === b.draftGateway && a.attachEpoch === b.attachEpoch &&
    a.directory === b.directory && !!a.sourceVersion && a.sourceVersion === b.sourceVersion;
}

function rowTurn(row: ReadingRow): string { return row.response ? row.responseTurn : row.turn; }

// Whitelist public text and presentation metadata. Never persist action
// descriptors, upload grants, URLs, executable requests or active subscriptions.
function copyRow(row: ReadingRow, source: ReadingRow, text: string, order: number, partial: boolean,
  session: string): ArchiveObject {
  const turn = rowTurn(row), role = row.role === 'event' && row.kind === 'fileChanges' ? 'fileChanges' : row.role;
  const fields: ArchiveObject = { 'turnId': turn, 'role': role, 'kind': row.kind, 'status': row.status, 'phase': row.phase,
    'originalQuestion': row.originalQuestion, 'turnStatus': row.turnStatus, 'turnCompletionKnown': row.completionKnown,
    'turnStartedAt': row.turnStartedAt, 'turnCompletedAt': row.turnCompletedAt, 'turnError': row.turnError,
    'toolName': row.toolName, 'activityType': row.activityType, 'truncated': partial };
  if (row.response) { fields['interaction'] = 'response'; }
  else if (row.promptQuestion) { fields['interaction'] = 'question'; }
  if (row.commandActions.length) {
    fields['commandActions'] = row.commandActions.map((type: string): ArchiveObject => ({ 'type': type } as ArchiveObject));
  }
  if (source.inputLength >= 0) {
    fields['activityInputLength'] = source.inputLength; fields['activityOutputOffset'] = source.outputOffset;
  }
  if (row.changes.length) {
    fields['fileSummary'] = { 'basis': row.netChanges ? 'net' : 'cumulative',
      'files': row.changes.map((change: ReadingChange): ArchiveObject => ({ 'path': change.path, 'added': change.added,
        'removed': change.removed } as ArchiveObject)) } as ArchiveObject;
  }
  const evidence = source.attachments.length ? source : row;
  if (evidence.attachments.length) {
    fields['attachments'] = evidence.attachments.map((name: string, index: number): ArchiveObject => {
      const ref = evidence.attachmentRefs[index], file: ArchiveObject = { 'name': name };
      if (ref?.['onlineLabel'] === true && ref['session'] === session && !row.response) {
        if (ref['uploadId']) { file['uploadId'] = ref['uploadId']; }
        if (ref['desktopId']) { file['desktopId'] = ref['desktopId']; }
      }
      return file;
    });
  }
  return { 'key': row.key, 'version': row.version, 'text': text, 'role': role, 'order': order, 'row': fields };
}

export class OfflineCapture {
  private reader: OnlineReader;
  private transfer: HistoryTransfer;
  private visible: () => boolean;
  private reject: () => void;
  private update: (label: string, count: number) => void;
  private cancelled: boolean = false;
  private active: () => boolean = () => false;
  private bytes: number = 0;
  private count: number = 0;
  private seen: Set<string> = new Set();
  private pageCount: number = 0;
  private buffered: number = 0;
  private complete: boolean = false;
  missingFiles: number = 0;
  savedFiles: number = 0;
  constructor(reader: OnlineReader, transfer: HistoryTransfer, visible: () => boolean, reject: () => void,
    update: (label: string, count: number) => void) {
    this.reader = reader.offlineReader(); this.transfer = transfer; this.visible = visible;
    this.reject = reject; this.update = update;
  }
  cancel(): void { this.cancelled = true; this.reader.cancel(); this.transfer.cancel(); }
  private guard(ok: boolean = true): void {
    if (!this.active()) { throw new Error('读取已停止，原副本已保留'); }
    if (!ok) { throw new Error('内容或分页已变化，请重新打开会话'); }
    if (this.bytes > 32 * 1024 * 1024 || this.buffered > 32 * 1024 * 1024 || this.count > 10000 || this.pageCount > 2000) {
      throw new Error('内容过大，未覆盖原副本。请选择仅保存已加载内容');
    }
  }
  private budget(rows: ReadingRow[]): void {
    for (const row of rows) {
      this.buffered += 256 + row.text.length * 3;
      for (const chunk of row.bodyChunks) { this.buffered += chunk.text.length * 3; }
    }
    this.guard();
  }
  private check(result: ReaderSnapshot | null, session: string): ReadingPage {
    this.guard();
    if (result?.identityRejected) { this.reject(); throw new Error('设备身份需要重新验证'); }
    if (!result?.page || result.denied || result.page.session !== session || result.cursorChanged) {
      throw new Error('无法核对原会话，请稍后重新读取');
    }
    return result.page;
  }
  private async read(route: ReadingRoute, proof: ReaderSnapshot): Promise<ReaderSnapshot> {
    this.pageCount++; this.guard();
    const result = await this.reader.read(route, proof);
    const page = this.check(result, route.session);
    this.guard(!!result && result.sourceVersion === proof.sourceVersion && page.cursor === route.cursor && !!page.rows.length);
    return result!;
  }
  private async steps(item: ReadingRow, proof: ReaderSnapshot): Promise<ReadingRow[]> {
    const route = new ReadingRoute('recent', proof.verifiedSession).detail(item);
    route.inlineProcess = true;
    const cursors = new Set<string>(), rows: ReadingRow[] = [];
    let cursor = '', reverse = false;
    do {
      this.guard(!cursors.has(cursor));
      cursors.add(cursor);
      const result = await this.read(route.advance(cursor), proof);
      const page = result.page!;
      this.budget(page.rows);
      this.guard(page.rows.every((step: ReadingRow) => rowTurn(step) === item.turn && step.role !== 'process'));
      if (!cursor) { reverse = !!result.previous; }
      if (reverse) { rows.unshift(...page.rows); } else { rows.push(...page.rows); }
      this.guard(rows.length <= 10000 && (!item.count || rows.length <= item.count));
      cursor = reverse ? result.previous : page.next;
    } while (cursor);
    this.guard(!item.count || rows.length === item.count);
    return rows;
  }
  private async message(row: ReadingRow, proof: ReaderSnapshot, expand: boolean): Promise<ArchiveObject> {
    this.guard(!!row.key && !!row.version && !!rowTurn(row) && !this.seen.has(row.key) &&
      !row.original && row.role !== 'body' && row.role !== 'process');
    this.seen.add(row.key); this.count++;
    let text = row.text, first = row, partial = row.truncated || !!row.bodyChunks.length;
    if (partial && expand) {
      const route = new ReadingRoute('recent', proof.verifiedSession).detail(row);
      let offset = 0, length = -1;
      const pieces: string[] = [];
      do {
        const result = await this.read(route.advance(offset ? String(offset) : ''), proof);
        const page = result.page!, part = page.rows[0], points = readingPoints(part.text);
        this.guard(page.rows.length === 1 && points > 0 && part.role === 'body' && part.key === row.key &&
          part.version === row.version && part.bodyOffset === offset && !part.truncated &&
          part.bodyRole === row.role && part.bodyNext === page.next);
        if (!offset) { first = part; length = part.bodyLength; }
        this.guard(length >= 0 && part.bodyLength === length && first.inputLength === part.inputLength &&
          first.outputOffset === part.outputOffset);
        offset += points; this.bytes += part.text.length * 3;
        this.guard(page.next ? page.next === String(offset) && offset < length : offset === length);
        pieces.push(part.text);
        if (!page.next) { break; }
      } while (true);
      text = pieces.join(''); partial = false;
    } else { this.bytes += text.length * 3; }
    if (partial) { this.complete = false; }
    this.guard();
    if (this.count === 1 || this.count % 10 === 0) { this.update('已读取', this.count); }
    return copyRow(row, first, text, this.count, partial, proof.verifiedSession);
  }
  async save(session: string, selection: OfflineSelection | null, options: SaveOptions): Promise<boolean> {
    this.active = () => !this.cancelled && this.visible() && (!selection || selection.current());
    this.guard(!!session && (!selection || selection.proof.verifiedSession === session));
    this.update('正在核对会话', 0);
    const proof = await this.reader.recent(session, selection?.proof.listOffset || 0);
    const page = this.check(proof, session);
    this.guard(!!proof && (!selection || sameRecord(selection.proof, proof)));
    const access = await this.reader.offlineAccess(proof!, this.active, this.reject);
    if (access.archive.captures.has(access.account.id)) { throw new Error('当前范围已有保存任务'); }
    access.archive.captures.add(access.account.id);
    try {
      return await this.capture(session, selection, options, proof!, page, access);
    } finally {
      access.archive.captures.delete(access.account.id);
    }
  }
  private async capture(session: string, selection: OfflineSelection | null, options: SaveOptions, proof: ReaderSnapshot,
    page: ReadingPage, access: OfflineAccess): Promise<boolean> {
    const store = new OfflineStore(access, session);
    if (!await store.begin(!selection)) { return false; }
    const pages = [selection ? selection.rows : page.rows];
    let before = selection ? selection.before : page.next;
    const visited = new Set<string>();
    this.guard(!!pages[0].length);
    this.budget(pages[0]);
    let size = 0;
    while (options.history && before) {
      this.guard(!visited.has(before)); visited.add(before);
      const older = await this.read(new ReadingRoute('recent', session).advance(before), proof!);
      const rows = older.page!.rows;
      this.budget(rows);
      size += rows.length; this.guard(size <= 10000);
      pages.push(rows); before = older.page!.next;
      this.update('已读取', size + pages[0].length);
    }
    this.complete = !before;
    const turns = new Map<string, ArchiveObject>(), records: ArchiveObject[] = [];
    for (const block of pages.reverse()) {
      for (const row of block) {
        this.guard();
        if (row.role === 'process' && !options.processes) { this.complete = false; continue; }
        const steps = row.role === 'process' ? await this.steps(row, proof!) : [row];
        for (const step of steps) {
          const turn = rowTurn(step), message = await this.message(step, proof!, row.role === 'process' || options.history);
          const group = turns.get(turn) || { 'id': turn, 'questionTime': Math.max(0, Math.trunc(step.turnStartedAt)),
            'messages': [] as ArchiveObject[] } as ArchiveObject;
          (group['messages'] as ArchiveObject[]).push(message); turns.set(turn, group);
          records.push(message);
        }
      }
    }
    if (!records.length) { throw new Error('当前范围没有可保存的消息'); }
    const space = await access.archive.serial(() => this.transfer.stats(access.account)) as ArchiveObject;
    if (Number(space['freeBytes']) < this.bytes * 2 + 1048576) { throw new Error('存储空间不足，已保留原副本'); }
    let files: ArchiveObject[] = [];
    if (options.attachments) {
      this.update('正在核对附件', 0);
      files = await new OfflineFiles(access, store, session, this.transfer,
        count => this.update('已保存附件', count)).run(records, options.resetFiles);
    }
    this.savedFiles = files.length;
    for (const message of records) {
      const fields = message['row'] as ArchiveObject;
      const refs = fields['attachments'] as ArchiveObject[];
      if (!refs) { continue; }
      fields['attachments'] = refs.map((file: ArchiveObject): ArchiveObject => {
        if (!file['offlineVersion']) { this.missingFiles++; }
        return { 'name': file['name'], 'offlineVersion': file['offlineVersion'] || '',
          'offlineBytes': file['offlineBytes'] || 0 } as ArchiveObject;
      });
    }
    this.guard(access.current());
    this.update('正在核对副本', records.length);
    const last = await this.reader.recent(session, proof!.listOffset);
    this.check(last, session);
    this.guard(!!last && sameRecord(proof!, last) && access.current());
    await store.commit(page.title, Array.from(turns.values()), this.complete, files, this.transfer);
    return true;
  }
}
