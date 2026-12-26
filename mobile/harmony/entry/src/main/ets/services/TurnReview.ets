import { ArchiveObject } from './OfflineArchive';
import { readingPoints, ReadingChange, ReadingRoute, ReadingRow } from './ArchiveReader';
import { OnlineReader, ReaderSnapshot } from './OnlineReader';

export class TurnStep {
  text: string;
  status: string;
  constructor(text: string, status: string) {
    this.text = text; this.status = status;
  }
  label(): string {
    return this.status === 'completed' ? '已完成' : this.status === 'in_progress' ? '进行中' : '待处理';
  }
}

function fieldText(record: ArchiveObject, key: string): string {
  return typeof record?.[key] === 'string' ? record[key] as string : '';
}

// Only a native plan, a plan tool's input or an explicit todo event can
// contribute tasks. A command's output and ordinary Markdown are never plans.
export function planSteps(row: ReadingRow, body: ReadingRow = row): TurnStep[] {
  if (!row.turn || row.turn === 'history' || row.turnError || row.key !== body.key ||
      row.version !== body.version || row.turn !== body.turn || body.truncated || body.bodyOffset ||
      ['failed', 'error', 'errored', 'declined', 'interrupted', 'cancelled'].includes(row.status)) { return []; }
  const steps: TurnStep[] = [];
  if (row.role === 'assistant' && row.kind === 'plan') {
    let fence = '';
    for (const line of body.text.split('\n')) {
      const marker = /^\s*(```+|~~~+)/.exec(line);
      if (marker) {
        if (!fence) { fence = marker[1]; } else if (marker[1].startsWith(fence)) { fence = ''; }
        continue;
      }
      if (fence) { continue; }
      const match = /^\s*(?:[-+*]|\d+[.)])\s+\[([ xX])\]\s+(.+)$/.exec(line);
      if (match && match[2].trim()) {
        if (steps.length >= 128 || match[2].length > 2048) { return []; }
        steps.push(new TurnStep(match[2].trim(), match[1] === ' ' ? 'pending' : 'completed'));
      }
    }
    return steps;
  }
  if (!isPlanTool(row)) { return []; }
  const raw = body.split ? body.input : body.text;
  if (!raw || raw.length > 32000) { return []; }
  try {
    const value = JSON.parse(raw) as ArchiveObject;
    const todo = row.kind === 'todo/write' || row.toolName === 'TodoWrite';
    const items = value[todo ? 'todos' : 'plan'] as ArchiveObject[];
    if (!Array.isArray(items) || items.length > 128) { return []; }
    for (const item of items) {
      const title = fieldText(item, todo ? 'content' : 'step').trim();
      const status = fieldText(item, 'status');
      if (!title || title.length > 2048 || !['completed', 'inProgress', 'in_progress', 'pending'].includes(status)) { return []; }
      steps.push(new TurnStep(title, status === 'inProgress' ? 'in_progress' : status));
    }
  } catch { return []; }
  return steps;
}

function isPlanTool(row: ReadingRow): boolean {
  return row.role === 'activity' && (row.kind === 'todo/write' ||
    ['update_plan', 'TodoWrite'].includes(row.toolName));
}

export class TurnRecord {
  key: string;
  title: string;
  text: string;
  constructor(key: string, title: string, text: string) {
    this.key = key; this.title = title; this.text = text;
  }
}

export class TurnReview {
  scope: string = '';
  turn: string = '';
  change: ReadingRow | null = null;
  files: ReadingChange[] = [];
  added: number = 0;
  removed: number = 0;
  sources: ReadingRow[] = [];
  records: TurnRecord[] = [];
  planKey: string = '';
  patchKey: string = '';
  constructor(proof: ReaderSnapshot | null) {
    if (!proof || proof.denied || !proof.verifiedSession || proof.page?.session !== proof.verifiedSession ||
        proof.page.cursor || proof.page.gaps) { return; }
    const rows = proof.page.rows, last = rows[rows.length - 1];
    const turn = last?.turn || last?.responseTurn;
    if (!turn || turn === 'history' || (proof.activeTurn && proof.activeTurn !== turn) ||
        (proof.sideTurn && proof.sideTurn !== turn)) { return; }
    this.turn = turn;
    this.scope = JSON.stringify([proof.verifiedSession, proof.sideParent, proof.parentAccount,
      proof.temporary, proof.draftAccount, proof.draftGateway, proof.directory, turn]);
    let events = 0;
    for (let i = rows.length - 1; i >= 0; i--) {
      const row = rows[i];
      if ((row.turn || row.responseTurn) !== turn) { break; }
      // The transport marker is authoritative. Prose mentioning an approval
      // or an ordinary command ending successfully is not a decision.
      if (row.key && !row.truncated && !row.chunkFailure) {
        const stamp = row.messageTime ? ' · ' + row.messageTime : '';
        if (row.role === 'user' && row.response && row.responseTurn === turn && row.text.trim()) {
          this.records.push(new TurnRecord(row.key + ':' + row.version, '已提交回答' + stamp, row.responseAnswer || row.text));
        } else if (row.alert === 'approval' || row.kind === 'approval' ||
            ['pendingApproval', 'waitingForApproval'].includes(row.status)) {
          this.records.push(new TurnRecord(row.key + ':' + row.version, '审批记录' + stamp,
            row.text || '请在原步骤中查看'));
        }
      }
      if (row.role === 'event' && row.kind === 'fileChanges') {
        events++;
        if (events !== 1 || !row.completed || !row.changes.length || row.turnError || last.turnError ||
            !/^[0-9a-f]{24}-[0-9]+$/.test(row.key) || !/^[0-9a-f]{24}$/.test(row.version)) { this.change = null; continue; }
        this.change = row;
      }
      if ((row.role === 'process' && row.reasoningCount !== row.count && row.planRevision !== '') ||
          (row.role === 'assistant' && row.kind === 'plan') || isPlanTool(row)) {
        this.sources.push(row);
      }
      if (row.originalQuestion) { break; }
    }
    this.records.reverse();
    for (const row of proof.confirmedReviews || []) {
      const id = fieldText(row, 'version'), title = fieldText(row, 'title');
      if (row['turn'] === turn && title && /^[0-9a-f]{24}$/.test(id) &&
          !this.records.some((item: TurnRecord) => item.key === 'reply:' + id)) {
        this.records.push(new TurnRecord('reply:' + id, title, fieldText(row, 'text')));
      }
    }
    if (this.change) {
      this.files = this.change.changes;
      this.patchKey = JSON.stringify([this.scope, this.change.key, this.change.version]);
      for (const file of this.files) { this.added += file.added; this.removed += file.removed; }
    }
    this.planKey = JSON.stringify([this.scope, this.sources.map((row: ReadingRow) => row.key + ':' + (row.planRevision || row.version))]);
  }
  basis(): string { return this.change?.netChanges ? '净变更' : '累计修改'; }
  async tasks(proof: ReaderSnapshot, reader: OnlineReader, current: () => boolean): Promise<TurnStep[]> {
    const route = new ReadingRoute('recent', proof.verifiedSession);
    let budget = 3;
    for (const source of this.sources) {
      if (!current()) { return []; }
      if (source.role !== 'process') {
        if (!source.truncated) { return planSteps(source); }
        return this.completePlan(route, source, proof, reader, current);
      }
      const process = route.detail(source);
      let cursor = '', previous = false;
      let candidate: ReadingRow | null = null;
      const seen = new Set<string>();
      do {
        if (budget <= 0 || !current()) { return []; }
        budget--;
        const result = await reader.read(cursor ? process.advance(cursor) : process, proof);
        if (!current() || !result?.page || result.denied || result.page.session !== proof.verifiedSession ||
            !result.page.rows.length) { return []; }
        // Running groups begin at the tail. A finished group starts at the
        // head, so never report a candidate before reaching its last page.
        if (!cursor) { previous = !!result.previous; }
        const steps = result.page.rows;
        for (const step of steps) {
          if ((step.turn || step.responseTurn) !== this.turn || !step.key || seen.has(step.key)) { return []; }
          seen.add(step.key);
          if (isPlanTool(step)) { candidate = step; }
        }
        cursor = previous ? result.previous : result.page.next;
        if (candidate && (previous || !cursor)) {
          if (!candidate.truncated) { return planSteps(candidate); }
          return this.completePlan(route, candidate, proof, reader, current);
        }
      } while (cursor);
    }
    return [];
  }
  private async completePlan(route: ReadingRoute, row: ReadingRow, proof: ReaderSnapshot, reader: OnlineReader,
    current: () => boolean): Promise<TurnStep[]> {
    const result = await reader.read(route.detail(row), proof);
    if (!current() || !result?.page || result.denied || result.page.next ||
        result.page.session !== proof.verifiedSession || result.page.rows.length !== 1) { return []; }
    return planSteps(row, result.page.rows[0]);
  }
}

export class PatchLine {
  kind: string;
  text: string;
  before: number;
  after: number;
  constructor(kind: string, text: string, before: number, after: number) {
    this.kind = kind; this.text = text; this.before = before; this.after = after;
  }
}

// The patch endpoint counts Unicode code points. A page boundary can occur in
// the middle of a hunk header, a changed line or CRLF. Retain only its suffix.
export class TurnPatch {
  lines: PatchLine[] = [];
  limited: boolean = false;
  next: number = 0;
  private tail: string = '';
  private before: number = 0;
  private after: number = 0;
  private hunk: boolean = false;
  private append(raw: string): void {
    const line = raw.endsWith('\r') ? raw.slice(0, -1) : raw;
    const match = /^@@ -(\d{1,9})(?:,\d+)? \+(\d{1,9})(?:,\d+)? @@/.exec(line);
    let kind = 'context', before = 0, after = 0;
    if (match) {
      this.before = Number(match[1]); this.after = Number(match[2]); this.hunk = true; kind = 'header';
    } else if (line.startsWith('diff --git ') || line.startsWith('@@')) {
      this.hunk = false; kind = 'header';
    } else if (!this.hunk && (line.startsWith('+++ ') || line.startsWith('--- ') || line.startsWith('index '))) {
      kind = 'header';
    } else if (line.startsWith('+')) {
      kind = 'add'; if (this.hunk) { after = this.after++; }
    } else if (line.startsWith('-')) {
      kind = 'remove'; if (this.hunk) { before = this.before++; }
    } else if (this.hunk && line.startsWith(' ')) {
      before = this.before++; after = this.after++;
    }
    this.lines.push(new PatchLine(kind, line || ' ', before, after));
  }
  accept(wire: ArchiveObject | null, row: ReadingRow, index: number): boolean {
    if (!wire || this.next < 0 || wire['key'] !== row.key || wire['version'] !== row.version ||
        wire['offset'] !== this.next || wire['fileIndex'] !== index || typeof wire['text'] !== 'string' ||
        !Number.isSafeInteger(index) || index < 0 || index >= row.changes.length) { return false; }
    const text = wire['text'] as string;
    if (text.length > 32000 || wire['available'] !== !!text || (!text && (this.next || wire['next'] !== null))) { return false; }
    const size = readingPoints(text);
    if (size < 0) { throw new Error('变更内容编码无效'); }
    if (size > 16000 || wire['next'] !== null && wire['next'] !== this.next + size) { return false; }
    // Match the mobile patch reader's whole-file budget in Unicode code points.
    // A malformed page is never allowed to masquerade as the end of a file.
    if (this.next + size > 2000000) {
      this.limited = true; this.next = -1; this.tail = ''; return false;
    }
    const lines = (this.tail + text).split('\n');
    this.tail = lines.pop() || '';
    this.next = wire['next'] === null ? -1 : wire['next'] as number;
    if (this.next === 2000000) { this.limited = true; this.next = -1; this.tail = ''; }
    if (this.next < 0 && this.tail) { lines.push(this.tail); this.tail = ''; }
    for (const line of lines) { this.append(line); }
    return true;
  }
}
