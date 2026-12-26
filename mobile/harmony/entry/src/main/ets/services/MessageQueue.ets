import { util } from '@kit.ArkTS';
import { ArchiveObject } from './OfflineArchive';
import { childId } from './ProjectTools';
import { OnlineReader, ReaderSnapshot } from './OnlineReader';

// Match the gateway's code point limit without allocating a full array for a long message.
function queuePrefix(text: string, limit: number): string {
  if (text.length <= limit) { return text; }
  let end = 0;
  for (let count = 0; count < limit && end < text.length; count++) {
    end += (text.codePointAt(end) ?? 0) > 65535 ? 2 : 1;
  }
  return text.slice(0, end);
}

export function queueTextFits(text: string): boolean {
  return text.length <= 100000 || (text.length <= 200000 && queuePrefix(text, 100000).length === text.length);
}

export class QueuedMessage {
  id: string;
  text: string;
  preview: string;
  files: string;
  attachments: string[];
  owner: string;
  constructor(row: ArchiveObject, owner: string) {
    this.id = row['id'] as string; this.text = row['text'] as string; this.owner = owner;
    const files = row['attachments'] as string[];
    if (typeof this.id !== 'string' || !this.id || this.id.length > 512 ||
        (owner !== 'desktop' && (!childId.test(this.id) || row['status'] !== owner)) ||
        typeof this.text !== 'string' || !Array.isArray(files) ||
        files.some((name: string) => typeof name !== 'string')) { throw new Error('无效的队列项'); }
    this.preview = queuePrefix(this.text, 600);
    this.attachments = files;
    this.files = files.join(' · ');
  }
}

export class LocalReceipt {
  preview: string;
  source: string;
  id: string;
  text: string;
  token: string;
  result: string = '';
  constructor(item: ArchiveObject) {
    this.source = typeof item['source'] === 'string' ? item['source'] as string : '';
    this.id = typeof item['id'] === 'string' ? item['id'] as string : '';
    this.text = typeof item['text'] === 'string' && item['text'] ? item['text'] as string : '附件消息';
    this.preview = queuePrefix(this.text, 600);
    this.token = typeof item['token'] === 'string' ? item['token'] as string : '';
  }
  supported(): boolean {
    return childId.test(this.id) && childId.test(this.token) && ['v1', 'v2', 'session', 'memory'].includes(this.source);
  }
  label(): string {
    if (this.result === 'accepted') { return '网关已接收'; }
    if (this.result === 'queued') { return '网关已排队'; }
    if (this.result === 'cancelled') { return '网关已撤回'; }
    if (this.result === 'ignored') { return '网关已忽略'; }
    if (this.result === 'notFound') { return '未找到回执，消息仍可能已送达'; }
    if (this.result === 'unknown') { return '发送结果仍待确认'; }
    if (this.result === 'rejected') { return '网关已拒绝'; }
    if (this.result === 'failed') { return '网关报告发送失败'; }
    return '';
  }
}

export class QueuePage {
  version: string = '';
  queued: QueuedMessage[] = [];
  unknown: QueuedMessage[] = [];
  desktop: QueuedMessage[] = [];
  tracksDesktop: boolean = false;
  desktopUnavailable: boolean = false;
  reorder: boolean = false;
  withdraw: boolean = false;
  edit: boolean = false;
  constructor(data: ArchiveObject) {
    this.version = data['version'] as string;
    const flags = data['capabilities'] as ArchiveObject;
    if (!/^[a-f0-9]{64}$/.test(this.version) || !flags || !Array.isArray(data['queue']) ||
        !Array.isArray(data['unknown'])) { throw new Error('无法读取队列'); }
    this.reorder = flags['reorder'] === true;
    this.withdraw = flags['withdraw'] === true;
    this.edit = flags['edit'] === true;
    this.queued = (data['queue'] as ArchiveObject[]).map((row: ArchiveObject) => new QueuedMessage(row, 'queued'));
    this.unknown = (data['unknown'] as ArchiveObject[]).map((row: ArchiveObject) => new QueuedMessage(row, 'unknown'));
    this.desktopUnavailable = data['nativeQueue'] === null;
    this.tracksDesktop = this.desktopUnavailable || Array.isArray(data['nativeQueue']);
    if (Array.isArray(data['nativeQueue'])) {
      this.desktop = (data['nativeQueue'] as ArchiveObject[]).map((row: ArchiveObject) => new QueuedMessage(row, 'desktop'));
    }
    const ids = this.queued.concat(this.unknown).map((row: QueuedMessage) => row.id);
    if (new Set<string>(ids).size !== ids.length) { throw new Error('队列编号冲突'); }
  }
  sameQueue(other: QueuePage): boolean {
    return this.version === other.version && this.tracksDesktop === other.tracksDesktop &&
      this.desktopUnavailable === other.desktopUnavailable && this.edit === other.edit &&
      this.withdraw === other.withdraw && this.reorder === other.reorder &&
      this.desktop.length === other.desktop.length && this.desktop.every((row: QueuedMessage, i: number) => {
        const item = other.desktop[i];
        return row.id === item.id && row.text === item.text && row.attachments.length === item.attachments.length &&
          row.attachments.every((name: string, j: number) => name === item.attachments[j]);
      });
  }
  order(row: QueuedMessage, delta: number): string[] {
    const at = this.queued.indexOf(row), next = at + delta;
    if (!this.reorder || Math.abs(delta) !== 1 || at < 0 || next < 0 || next >= this.queued.length) {
      throw new Error('无法调整位置');
    }
    const ids = this.queued.map((item: QueuedMessage) => item.id);
    ids[at] = ids[next]; ids[next] = row.id; return ids;
  }
}

export class MessageQueue {
  editor: ArchiveObject | null = null;
  pending: LocalReceipt[] = [];
  private journal: ((proof: ReaderSnapshot, operation: string, attempt: string,
    previous: ArchiveObject | null, next: ArchiveObject | null) => Promise<string>) | null = null;
  private reader: OnlineReader;
  private proof: ReaderSnapshot;
  private current: () => boolean;
  private owner: string = util.generateRandomUUID();
  private unconfirmed: ArchiveObject | null = null;
  private locked: boolean = false;
  private closed: boolean = false;
  page: QueuePage | null = null;
  constructor(reader: OnlineReader, proof: ReaderSnapshot, current: () => boolean) {
    this.reader = reader.projectReader(); this.proof = proof; this.current = current;
  }
  useJournal(call: (proof: ReaderSnapshot, operation: string, attempt: string,
    previous: ArchiveObject | null, next: ArchiveObject | null) => Promise<string>): void {
    this.journal = call;
  }
  private async restore(): Promise<void> {
    if (!this.journal) { return; }
    const data = JSON.parse(await this.journal(this.proof, 'read', this.owner, null, null)) as ArchiveObject;
    const editor = data['editor'] as ArchiveObject | null, pending = data['pending'] as ArchiveObject[];
    if (!this.valid() || !Array.isArray(pending) || (editor !== null && (editor['operation'] !== 'edit' ||
        !childId.test(editor['sourceId'] as string) || editor['sourceId'] !== editor['id'] ||
        typeof editor['originalText'] !== 'string' || typeof (editor['body'] as ArchiveObject)?.['text'] !== 'string' ||
        !['editing', 'unknown'].includes(editor['status'] as string) ||
        (editor['status'] === 'unknown' && !childId.test(editor['attempt'] as string))))) {
      throw new Error('请在工作台核对编辑记录');
    }
    this.pending = pending.map((item: ArchiveObject) => new LocalReceipt(item));
    this.editor = editor; this.unconfirmed = null;
  }
  // A local write may finish after the panel is hidden or its acknowledgement
  // is lost. Adopt only the exact attempted draft. A third version is a conflict.
  private async checkLocal(): Promise<void> {
    const candidate = this.unconfirmed;
    if (!candidate) { return; }
    if (!this.journal || !this.valid()) { throw new Error('请核对本机记录'); }
    const data = JSON.parse(await this.journal(this.proof, 'read', this.owner, null, null)) as ArchiveObject;
    if (!this.valid()) { throw new Error('请核对本机记录'); }
    const stored = JSON.stringify(data['editor']);
    if (stored === JSON.stringify(candidate)) { this.editor = candidate; }
    else if (stored !== JSON.stringify(this.editor)) { throw new Error('本机记录已变化'); }
    this.unconfirmed = null;
  }
  private async persist(next: ArchiveObject | null): Promise<void> {
    if (!this.journal || !this.valid()) { throw new Error('无法保存编辑记录'); }
    const attempt = util.generateRandomUUID();
    if (next?.['status'] === 'editing' && this.editor) { this.unconfirmed = next; }
    await this.writeLocal('save', attempt, this.editor, next);
    this.editor = next; this.unconfirmed = null;
  }
  private async writeLocal(operation: string, attempt: string, previous: ArchiveObject | null, next: ArchiveObject | null): Promise<void> {
    if (!this.journal || !this.valid()) { throw new Error('无法核对本机记录'); }
    let result = await this.journal(this.proof, operation, attempt, previous, next);
    for (let i = 0; result === 'saving' && i < 40 && this.valid(); i++) {
      result = await this.journal(this.proof, 'status', attempt, null, null);
      if (result === 'saving') { await new Promise<void>((resolve) => { setTimeout(resolve, 80); }); }
    }
    if (result !== 'saved' || !this.valid()) { throw new Error('未能确认本机编辑记录'); }
  }
  async review(row: LocalReceipt, ignore: boolean): Promise<void> {
    if (this.locked || !this.valid() || !this.page || this.editor || !row.supported() ||
        !this.pending.includes(row)) { throw new Error('请刷新核对本机记录'); }
    this.locked = true;
    try {
      const data = await this.reader.messageQueue(this.proof, () => this.valid(), row.id);
      const items = data['receipts'] as ArchiveObject[];
      if (!this.valid() || !Array.isArray(items) || items.length !== 1 || items[0]['id'] !== row.id ||
          data['draftAccountIdentity'] !== this.proof.draftAccount || typeof items[0]['status'] !== 'string') {
        throw new Error('回执不匹配');
      }
      const status = items[0]['status'] as string;
      if (!ignore) { row.result = status; return; }
      if (!row.label() || status !== row.result) { throw new Error('回执已变化'); }
      const selection: ArchiveObject = { 'token': row.token, 'source': row.source, 'id': row.id };
      await this.writeLocal('ignore-local', util.generateRandomUUID(), selection, null);
      this.pending = this.pending.filter((item: LocalReceipt) => item !== row);
    } finally { this.locked = false; }
  }
  private applied(data: ArchiveObject, editor: ArchiveObject): boolean {
    const id = editor['sourceId'], attempt = editor['attempt'], text = (editor['body'] as ArchiveObject)['text'];
    if (!attempt || editor['status'] !== 'unknown') { return false; }
    if (Array.isArray(data['queue']) && (data['queue'] as ArchiveObject[]).some((row: ArchiveObject) =>
      row['id'] === id && row['editId'] === attempt && row['text'] === text)) { return true; }
    return Array.isArray(data['receipts']) && (data['receipts'] as ArchiveObject[]).some((row: ArchiveObject) => {
      const edit = row['edit'] as ArchiveObject;
      return row['id'] === id && edit?.['status'] === 'applied' && edit['id'] === attempt && edit['text'] === text;
    });
  }
  private valid(): boolean { return !this.closed && this.current(); }
  async read(): Promise<QueuePage> {
    if (this.locked || !this.valid()) { throw new Error('请先核对会话'); }
    this.locked = true; this.page = null;
    try {
      await this.restore();
      const data = await this.reader.messageQueue(this.proof, () => this.valid(),
        this.editor ? this.editor['sourceId'] as string : '');
      if (!this.valid() || data['draftAccountIdentity'] !== this.proof.draftAccount) { throw new Error('账号已变化'); }
      const page = new QueuePage(data);
      if (this.editor && this.applied(data, this.editor)) { await this.persist(null); }
      this.page = page; return page;
    } finally { this.locked = false; }
  }
  // A passive hint must never restore, consume or overwrite an editor.
  async observe(page: QueuePage, current: () => boolean): Promise<QueuePage> {
    const valid = (): boolean => this.valid() && this.page === page && !this.locked && !this.editor && current();
    if (!page.tracksDesktop || !valid()) { return page; }
    const reader = this.reader.projectReader();
    this.observer?.cancel(); this.observer = reader;
    try {
      const data = await reader.messageQueue(this.proof, valid);
      if (!valid() || this.observer !== reader) { return page; }
      const next = new QueuePage(data);
      return page.sameQueue(next) ? page : next;
    } finally { if (this.observer === reader) { this.observer = null; } }
  }
  private observer: OnlineReader | null = null;
  cancelObservation(): void { this.observer?.cancel(); this.observer = null; }
  canEdit(): boolean {
    const editor = this.editor;
    if (!this.journal || !this.page?.edit || !editor || editor['status'] !== 'editing') { return false; }
    const files = (editor['body'] as ArchiveObject)?.['attachments'] as string[];
    return this.page.queued.some((row: QueuedMessage) => row.id === editor['sourceId'] && row.text === editor['originalText'] &&
      (files === undefined ? !row.attachments.length : Array.isArray(files) && row.attachments.length === files.length &&
        row.attachments.every((name: string, index: number) => files[index] === name)));
  }
  async begin(row: QueuedMessage): Promise<void> {
    if (!this.page?.edit || this.editor || this.locked || !this.page.queued.includes(row)) { throw new Error('请核对队列'); }
    this.locked = true;
    try {
      const body: ArchiveObject = { 'id': row.id, 'text': row.text, 'attachments': row.attachments };
      await this.persist({ 'id': row.id, 'sourceId': row.id, 'baseVersion': this.page.version, 'operation': 'edit',
        'status': 'editing', 'originalText': row.text, 'body': body });
    } finally { this.locked = false; }
  }
  async discard(): Promise<void> {
    if (!this.editor || this.locked) { throw new Error('请核对编辑记录'); }
    this.locked = true;
    try { await this.checkLocal(); await this.persist(null); } finally { this.locked = false; }
  }
  async save(text: string, submit: boolean): Promise<void> {
    const page = this.page;
    if (this.locked || !page || !this.canEdit() || !queueTextFits(text)) {
      throw new Error('原消息已变化');
    }
    this.locked = true;
    try {
      await this.checkLocal();
      const editor = this.editor;
      if (!editor || !this.valid() || !this.canEdit()) { throw new Error('请核对编辑记录'); }
      const prior = editor['body'] as ArchiveObject;
      if (!submit && prior['text'] === text) { return; }
      if (submit && !text.trim() && !(prior['attachments'] as string[])?.length) { throw new Error('请输入正文'); }
      const next = JSON.parse(JSON.stringify(editor)) as ArchiveObject;
      const body = next['body'] as ArchiveObject;
      body['text'] = text; next['baseVersion'] = page.version;
      if (!submit) { await this.persist(next); return; }
      const attempt = util.generateRandomUUID();
      next['status'] = 'unknown'; next['attempt'] = attempt;
      this.page = null;
      await this.persist(next);
      const data = await this.reader.messageQueue(this.proof, () => this.valid(), '', {
        'action': 'edit', 'version': page.version, 'expectedAccount': this.proof.draftAccount,
        'id': next['sourceId'], 'text': text, 'editId': attempt });
      if (!this.valid() || data['draftAccountIdentity'] !== this.proof.draftAccount || !this.applied(data, next)) {
        throw new Error('编辑结果待确认');
      }
      await this.persist(null);
    } finally { this.locked = false; }
  }
  async change(page: QueuePage, row: QueuedMessage, action: string, delta: number = 0): Promise<void> {
    if (this.editor || this.locked || !this.valid() || this.page !== page) { throw new Error('请先刷新队列'); }
    const body: ArchiveObject = { 'action': action, 'version': page.version, 'expectedAccount': this.proof.draftAccount };
    if (action === 'reorder') { body['ids'] = page.order(row, delta); }
    else if (action === 'withdraw' && page.withdraw && page.queued.includes(row)) { body['id'] = row.id; }
    else if (action === 'ignore' && page.unknown.includes(row)) { body['id'] = row.id; }
    else { throw new Error('当前项目不可操作'); }
    this.locked = true; this.page = null;
    try {
      const data = await this.reader.messageQueue(this.proof, () => this.valid(), '', body);
      const after = new QueuePage(data);
      if (!this.valid() || data['draftAccountIdentity'] !== this.proof.draftAccount || after.version === page.version ||
          (action === 'reorder' ? JSON.stringify(body['ids']) !== JSON.stringify(after.queued.map((item: QueuedMessage) => item.id)) :
          after.queued.concat(after.unknown).some((item: QueuedMessage) => item.id === row.id))) {
        throw new Error('操作结果待核对');
      }
    } finally { this.locked = false; }
  }
  close(): void {
    if (this.closed) { return; }
    this.closed = true; this.page = null; this.pending = []; this.cancelObservation(); this.reader.cancel();
    this.journal?.(this.proof, 'release', this.owner, null, null).catch(() => {});
  }
}
