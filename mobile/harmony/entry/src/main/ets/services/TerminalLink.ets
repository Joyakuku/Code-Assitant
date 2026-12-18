import { util } from '@kit.ArkTS';
import { GatewayHttp } from './GatewayHttp';
import { OnlineReader, ProjectAccess, ReaderSnapshot, SessionTarget } from './OnlineReader';
import { ArchiveObject } from './OfflineArchive';
import { childId, ProjectBookmark } from './ProjectTools';

export class TerminalChoice {
  label: string;
  insert: string;
  start: number;
  end: number;
  constructor(label: string, insert: string, start: number, end: number) {
    this.label = label; this.insert = insert; this.start = start; this.end = end;
  }
}

export class TerminalMatches {
  items: TerminalChoice[] = [];
  truncated: boolean = false;
  constructor(data: ArchiveObject, text: string, cursor: number) {
    const start = data['replaceStart'] as number, end = data['replaceEnd'] as number;
    const rows = data['candidates'] as ArchiveObject[];
    if (!Number.isInteger(start) || !Number.isInteger(end) || start < 0 || start > cursor || end < cursor ||
        end > text.length || !Array.isArray(rows) || rows.length > 80 || typeof data['truncated'] !== 'boolean' ||
        /[\udc00-\udfff]/.test(text.charAt(start) + text.charAt(end))) { throw new Error('补全位置已变化'); }
    this.truncated = data['truncated'] === true;
    for (const row of rows) {
      const label = row['label'] as string, insert = row['insertText'] as string;
      if (typeof label !== 'string' || !label || label.length > 1024 || typeof insert !== 'string' ||
          !insert || insert.length > 8192 || /[\u0000-\u001f\u007f-\u009f]/.test(label + insert)) { continue; }
      this.items.push(new TerminalChoice(label, insert, start, end));
    }
    if (this.items.length !== rows.length) { this.truncated = true; }
    const common = data['commonPrefixInsertText'] as string;
    if (!this.truncated && this.items.length > 1 && typeof common === 'string' && common.length > 0 &&
        common.length <= 8192 && !/[\u0000-\u001f\u007f-\u009f]/.test(common)) {
      this.items = [new TerminalChoice(common, common, start, end)];
    }
  }
}

// A screen can only drive the terminal claimed for this verified root.
// Attachment, visibility and PTY lifetime are independent.
export class TerminalLink {
  private reader: OnlineReader;
  private proof: ReaderSnapshot;
  private target: SessionTarget;
  private handle: string = util.generateRandomUUID().toLowerCase();
  private http: GatewayHttp = new GatewayHttp();
  private poll: GatewayHttp = new GatewayHttp();
  private access: ProjectAccess | null = null;
  private bookmark: ProjectBookmark;
  private slot: (route: ArchiveObject) => Promise<string>;
  private visible: () => boolean;
  private publish: (state: string, message: string) => void;
  private write: (seq: number, reset: boolean, output: string) => Promise<boolean>;
  private epoch: number = 0;
  private pending: number = 0;
  private nextCursor: number = 0;
  private seq: number = 0;
  private cursor: number = 0;
  private timer: number = -1;
  private resizeTimer: number = -1;
  private flushTimer: number = -1;
  private sending: boolean = false;
  private inputFlight: boolean = false;
  private queue: string[] = [];
  private queued: number = 0;
  private size: string = '';
  private cols: number = 0;
  private rows: number = 0;
  private first: boolean = true;
  private stopped: boolean = false;
  private id: string = '';
  private phase: string = 'ready';
  private mounting: boolean = false;
  private resumePending: boolean = false;
  private drained: ((accepted: boolean) => void) | null = null;
  constructor(reader: OnlineReader, proof: ReaderSnapshot, bookmark: ProjectBookmark,
    slot: (route: ArchiveObject) => Promise<string>, visible: () => boolean,
    publish: (state: string, message: string) => void,
    write: (seq: number, reset: boolean, output: string) => Promise<boolean>) {
    this.reader = reader.projectReader(); this.proof = proof;
    this.target = new SessionTarget(proof.verifiedSession);
    this.target.terminalPath();
    this.bookmark = bookmark; this.slot = slot; this.visible = visible;
    this.publish = publish; this.write = write;
  }
  private set(state: string, message: string): void {
    this.phase = state;
    if (!this.stopped) { this.publish(state, message); }
  }
  private current(epoch: number): boolean {
    return !this.stopped && this.visible() && this.epoch === epoch;
  }
  private owns(action: string, id: string = this.id): Promise<string> {
    const route: ArchiveObject = { 'action': action, 'provider': this.target.provider, 'host': this.target.host, 'id': this.target.id,
      'handle': this.handle, 'terminal': id, 'account': this.proof.draftAccount,
      'gateway': this.proof.draftGateway, 'cwd': this.proof.directory };
    return this.slot(route);
  }
  private async verify(ticket: number): Promise<ProjectAccess> {
    const proof = this.proof;
    if (!this.current(ticket) || !proof.terminal || proof.sideParent || proof.denied ||
        !proof.directory || proof.page?.session !== proof.verifiedSession) { throw new Error('终端目标已变化'); }
    const fresh = await this.reader.recent(proof.verifiedSession, proof.listOffset);
    if (!this.current(ticket) || !fresh?.terminal || fresh.denied || fresh.sideParent ||
        fresh.verifiedSession !== proof.verifiedSession || fresh.page?.session !== proof.verifiedSession ||
        fresh.directory !== proof.directory || fresh.draftAccount !== proof.draftAccount ||
        fresh.draftGateway !== proof.draftGateway || fresh.binding !== proof.binding) {
      throw new Error('请重新核对会话');
    }
    const access = await this.reader.projectAccess(fresh, false);
    if (!this.current(ticket) || !access.current()) { throw new Error('会话已切换'); }
    return access;
  }
  private async request(ticket: number, action: string, payload: ArchiveObject = {}): Promise<ArchiveObject> {
    const access = this.access, id = this.id, phase = this.phase;
    const interactive = ['input', 'resize', 'complete'].includes(action);
    if (interactive && (phase !== 'live' || this.bookmark.terminalUncertain)) { throw new Error('终端不可写'); }
    if (!access || !childId.test(id) || !this.current(ticket) || !access.current() ||
        await this.owns(action === 'input' ? 'input' : 'check') !== 'owned' ||
        !this.current(ticket) || !access.current() || this.id !== id || this.access !== access ||
        this.phase !== phase || (interactive && this.bookmark.terminalUncertain)) {
      throw new Error('终端已切换');
    }
    const read = action === 'poll', info = action === 'info';
    const path = this.target.terminalPath() + (read ? '&id=' + id + '&after=' + this.cursor +
      '&waitMs=' + (this.phase === 'live' ? '1000' : '0') : '');
    payload['action'] = action; payload['id'] = id;
    const body = read || info ? undefined : JSON.stringify(payload);
    if (action === 'input') { this.inputFlight = true; }
    const response = await (read ? this.poll : this.http).request(access.base, path, access.cookie, 2097152,
      undefined, body, body ? { 'X-CSRF-Token': access.csrf } : {});
    if (!this.current(ticket) || !access.current() || this.id !== id || access !== this.access) {
      throw new Error('终端已切换');
    }
    const result = JSON.parse(util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(response.data)) as ArchiveObject;
    if (read && response.status === 404 && result['code'] === 'terminal_missing') {
      this.halt('missing', '原终端已失效，未重新启动。'); throw new Error('终端已结束');
    }
    if (response.status !== 200) { throw new Error('无法核对终端状态'); }
    if (read || info || action === 'open') {
      if (result['host'] !== this.target.host || result['mode'] !== 'pty' || result['cwd'] !== this.proof.directory) {
        throw new Error('终端目录或来源已变化');
      }
    }
    return result;
  }
  async connect(create: boolean): Promise<void> {
    if (!create && this.mounting && this.phase === 'paused') { this.resumePending = true; return; }
    if (this.stopped || !this.visible() || !this.cols || !this.rows || this.mounting ||
        ['live', 'opening', 'closing'].includes(this.phase) || (create && this.bookmark.terminalUncertain)) { return; }
    const ticket = ++this.epoch;
    this.mounting = true;
    this.set('opening', '正在核对终端');
    try {
      const verified = await this.verify(ticket);
      if (!this.current(ticket)) { return; }
      this.access = verified;
      const candidate = this.id || this.bookmark.terminalId || util.generateRandomUUID().toLowerCase();
      if (!create && !this.id && !this.bookmark.terminalId) { this.set('ready', '项目终端'); return; }
      const result = await this.owns('take', candidate);
      const parts = result.split(':'), id = parts[1];
      if (!this.current(ticket)) {
        if (childId.test(id || '')) { await this.owns('release', id); }
        return;
      }
      if (result === 'web') { this.set('web', '原工作台已持有终端，请在那里继续操作。'); return; }
      if (parts.length !== 2 || !childId.test(id) || !['existing', 'reserved', 'uncertain'].includes(parts[0]) ||
          (parts[0] === 'reserved' && id !== candidate) || this.id && this.id !== id) {
        throw new Error('终端未交接');
      }
      if (parts[0] === 'uncertain') { this.bookmark.terminalUncertain = true; }
      this.id = id;
      const opening = parts[0] === 'reserved' && create && !this.bookmark.terminalId;
      this.bookmark.terminalId = id;
      this.size = '';
      let state: ArchiveObject;
      if (opening) {
        await this.request(ticket, 'info');
        this.size = this.cols + 'x' + this.rows;
        state = await this.request(ticket, 'open', { 'cols': this.cols, 'rows': this.rows });
      } else {
        state = await this.request(ticket, 'poll');
      }
      if (this.current(ticket)) { await this.receive(ticket, state); }
    } catch {
      if (this.current(ticket)) { this.halt('paused', '连接未确认，请核对原终端'); }
    } finally {
      this.mounting = false;
      if (this.resumePending) { this.resumePending = false; this.connect(false); }
    }
  }
  private async receive(ticket: number, data: ArchiveObject): Promise<void> {
    const cursor = data['cursor'] as number, output = data['output'] as string;
    const reset = data['reset'] === true || this.first;
    if (typeof data['running'] !== 'boolean' || typeof output !== 'string' || output.length > 524288 ||
        !Number.isSafeInteger(cursor) || cursor < 0 || cursor > 1000000000000 ||
        !reset && (cursor < this.cursor || cursor - this.cursor !== Array.from(output).length)) {
      throw new Error('终端输出顺序已变化');
    }
    if (!data['running'] && (this.inputFlight || this.queued)) {
      this.halt('ended', '终端已退出，最后的输入未确认'); return;
    }
    if (this.phase !== 'live' || !data['running']) {
      this.set(data['running'] ? 'live' : 'ended', data['running'] ?
        (this.bookmark.terminalUncertain ? '输入结果待确认，已停止继续发送' : '已连接') : '终端已退出');
    }
    if (!this.current(ticket)) { return; }
    if (this.phase === 'live') { this.scheduleResize(); }
    if (output || reset) {
      this.pending = ++this.seq; this.nextCursor = cursor;
      const seq = this.pending;
      this.timer = setTimeout(() => {
        if (this.current(ticket) && this.pending === seq) { this.halt('paused', '终端显示超时，请核对原终端'); }
      }, 10000);
      if (!await this.write(seq, reset, output) && this.current(ticket) && this.pending === seq) {
        this.halt('paused', '终端显示失败，请核对原终端');
      }
    } else { this.next(ticket); }
  }
  rendered(seq: number): void {
    if (!this.pending || this.pending !== seq || this.stopped || !this.visible()) { return; }
    clearTimeout(this.timer); this.pending = 0; this.cursor = this.nextCursor; this.first = false;
    this.next(this.epoch);
  }
  private next(ticket: number): void {
    if (!this.current(ticket) || this.phase !== 'live' || this.pending) { return; }
    this.timer = setTimeout(() => { this.listen(ticket); }, 16);
  }
  private async listen(ticket: number): Promise<void> {
    if (!this.current(ticket) || this.phase !== 'live') { return; }
    try {
      const data = await this.request(ticket, 'poll');
      if (this.current(ticket)) { await this.receive(ticket, data); }
    } catch { if (this.current(ticket)) { this.halt('paused', '连接中断，请核对原终端'); } }
  }
  dimensions(cols: number, rows: number): boolean {
    if (!Number.isInteger(cols) || cols < 2 || cols > 500 || !Number.isInteger(rows) || rows < 2 || rows > 300) { return false; }
    this.cols = cols; this.rows = rows; this.scheduleResize(); return true;
  }
  private scheduleResize(): void {
    if (this.phase !== 'live' || this.size === this.cols + 'x' + this.rows || this.sending || this.resizeTimer >= 0) { return; }
    clearTimeout(this.resizeTimer);
    this.resizeTimer = setTimeout(() => { this.resizeTimer = -1; this.flush(); }, 120);
  }
  async complete(text: string, cursor: number): Promise<TerminalMatches> {
    const ticket = this.epoch;
    if (!text || /[\r\n\u0000]/.test(text) || Array.from(text).length > 4096 ||
        !Number.isInteger(cursor) || cursor < 0 || cursor > text.length ||
        /[\udc00-\udfff]/.test(text.charAt(cursor))) { throw new Error('请在单行路径中补全'); }
    const data = await this.request(ticket, 'complete', { 'text': text, 'selectionStart': cursor });
    if (!this.current(ticket) || this.phase !== 'live') { throw new Error('终端已切换'); }
    return new TerminalMatches(data, text, cursor);
  }
  // A draft is cleared only after the gateway acknowledges every chunk.
  sendDraft(data: string): Promise<boolean> {
    if (this.drained || this.queued || !this.enqueue(data)) { return Promise.resolve(false); }
    return new Promise<boolean>((resolve) => { this.drained = resolve; });
  }
  private finishDraft(accepted: boolean): void {
    const resolve = this.drained; this.drained = null;
    if (resolve) { resolve(accepted); }
  }
  enqueue(data: string): boolean {
    if (this.stopped || this.phase !== 'live' || !this.visible() || !this.access?.current() ||
        this.bookmark.terminalUncertain || this.drained || !data || data.length > 65536 || this.queued + data.length > 65536) { return false; }
    let block = '';
    for (const char of Array.from(data)) {
      if (block.length + char.length > 3000) { this.queue.push(block); block = ''; }
      block += char;
    }
    if (block) {
      const last = this.queue.length - 1;
      if (last >= (this.sending ? 1 : 0) && this.queue[last].length + block.length <= 3000) { this.queue[last] += block; }
      else { this.queue.push(block); }
    }
    this.queued += data.length;
    if (this.flushTimer < 0) { this.flushTimer = setTimeout(() => { this.flushTimer = -1; this.flush(); }, 12); }
    return true;
  }
  private async flush(): Promise<void> {
    const ticket = this.epoch;
    if (!this.current(ticket) || this.phase !== 'live' || this.sending || this.bookmark.terminalUncertain) { return; }
    this.sending = true;
    try {
      while (this.current(ticket) && this.phase === 'live') {
        const size = this.cols + 'x' + this.rows;
        if (size !== this.size) {
          const result = await this.request(ticket, 'resize', { 'cols': this.cols, 'rows': this.rows });
          if (result['resized'] !== true) { throw new Error('尺寸未确认'); }
          this.size = size; continue;
        }
        if (!this.queue.length) { break; }
        const data = this.queue[0];
        const result = await this.request(ticket, 'input', { 'data': data, 'inputId': util.generateRandomUUID() });
        if (result['accepted'] !== true || !this.current(ticket) || await this.owns('settle') !== 'settled' ||
            !this.current(ticket) || this.phase !== 'live') { throw new Error('输入未确认'); }
        this.inputFlight = false;
        this.queued -= data.length; this.queue.shift();
        if (!this.queued) { this.finishDraft(true); }
      }
    } catch { if (this.current(ticket)) { this.halt('paused', '输入或尺寸未确认，请核对原终端'); } }
    finally {
      this.sending = false;
      if (!this.stopped && ticket !== this.epoch && this.phase === 'live') { this.flush(); }
    }
  }
  async acknowledge(): Promise<void> {
    const ticket = this.epoch;
    if (!this.current(ticket) || this.phase !== 'live' || !this.bookmark.terminalUncertain || this.sending) { return; }
    try {
      if (await this.owns('settle') !== 'settled' || !this.current(ticket) || this.phase !== 'live') { return; }
      this.bookmark.terminalUncertain = false; this.set('live', '已连接'); this.scheduleResize();
    } catch { /* A failed handoff leaves input locked. */ }
  }
  resetScreen(): void {
    this.pause(); this.first = true; this.cursor = 0; this.pending = 0;
  }
  private halt(state: string, message: string): void {
    this.epoch++; this.reader.cancel(); this.http.cancel(); this.poll.cancel(); this.access = null;
    clearTimeout(this.resizeTimer); this.resizeTimer = -1; clearTimeout(this.timer); clearTimeout(this.flushTimer); this.flushTimer = -1;
    if (this.inputFlight || this.queued) { this.bookmark.terminalUncertain = true; }
    this.inputFlight = false; this.queued = 0; this.queue = []; this.finishDraft(false);
    if (this.pending) { this.first = true; this.cursor = 0; this.pending = 0; }
    this.set(state, message);
  }
  pause(): void {
    if (!this.stopped && ['live', 'opening', 'closing'].includes(this.phase)) { this.halt('paused', '已暂停显示'); }
  }
  async end(): Promise<void> {
    if (this.stopped || !this.visible() || !this.id || this.mounting || this.phase === 'closing') { return; }
    const ended = this.phase === 'missing' || this.phase === 'ended';
    this.halt('closing', '正在核对原终端');
    const ticket = this.epoch;
    try {
      const verified = await this.verify(ticket);
      if (!this.current(ticket)) { return; }
      this.access = verified;
      if (!ended) {
        const state = await this.request(ticket, 'poll');
        if (state['running'] !== false) {
          if (state['running'] !== true || (await this.request(ticket, 'close'))['closed'] !== true) {
            throw new Error('关闭未确认');
          }
        }
      }
      if (!this.current(ticket) || await this.owns('forget') !== 'forgotten' || !this.current(ticket)) {
        throw new Error('未确认');
      }
      this.bookmark.terminalId = ''; this.id = ''; this.bookmark.terminalUncertain = false;
      this.first = true; this.cursor = 0;
      this.set('ready', '已结束，可新建终端');
    } catch { if (this.current(ticket)) { this.halt('paused', '关闭结果待确认，请核对原终端'); } }
  }
  dispose(): void {
    if (this.stopped) { return; }
    this.stopped = true; this.halt('paused', '');
    if (this.id) { this.owns('release').catch(() => {}); }
  }
}
