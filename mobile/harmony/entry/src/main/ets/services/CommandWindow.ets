import { ReadingPage, ReadingRow, readingPoints } from './ArchiveReader';

// A cell may leave the moving process projection while its own command
// detail is still open. This short-lived reader cannot issue an editor action
// or open another item. Only the verified command window supplies cursors.
export class CommandRead {
  current: () => boolean;
  read: (cursor: string, register: (cancel: () => void) => void) => Promise<ReadingPage | null> = async () => null;
  reason: string = '';
  constructor(current: () => boolean) { this.current = current; }
}

// Only the displayed body page is retained. Numeric anchors allow moving back
// without concatenating a long stdout or guessing an offset across emoji.
class CommandAnchor {
  cursor: string = '';
  points: number = 0;
  units: number = 0;
  byPoints: boolean = true;
  byUnits: boolean = false;
}

function boundary(text: string, points: number): number {
  let offset = 0;
  while (points-- > 0 && offset < text.length) {
    offset += (text.codePointAt(offset) ?? 0) > 0xffff ? 2 : 1;
  }
  return offset;
}

export class CommandWindow {
  private anchors: CommandAnchor[] = [];
  private original: ReadingRow;
  private key: string;
  private version: string;
  private turn: string;
  private preview: string;
  private kind: string;
  private status: string;
  private initialInputLength: number;
  private initialOutputOffset: number;
  private projectedText: string = '';
  private projectedMore: boolean = false;
  private session: string;
  private online: boolean;
  private inputLength: number;
  private outputOffset: number;
  private total: number;
  private last: number = -1;
  constructor(row: ReadingRow, session: string, online: boolean) {
    this.original = row; this.session = session; this.online = online;
    this.key = row.key; this.version = row.version; this.turn = row.turn; this.preview = row.text;
    this.kind = row.kind; this.status = row.status;
    this.initialInputLength = row.inputLength; this.initialOutputOffset = row.outputOffset;
    this.inputLength = row.inputLength; this.outputOffset = row.outputOffset;
    this.total = row.bodyLength;
    const start = new CommandAnchor();
    start.byUnits = !online; this.anchors.push(start);
  }
  matches(row: ReadingRow, session: string, online: boolean): boolean {
    return this.original === row && !!session && !!this.key && !!this.version && !!this.turn &&
      this.session === session && this.online === online && row.command && row.role === 'activity' &&
      row.key === this.key && row.version === this.version && row.turn === this.turn && row.text === this.preview &&
      row.kind === this.kind && row.status === this.status &&
      this.initialInputLength === row.inputLength && this.initialOutputOffset === row.outputOffset;
  }
  // A lazy gateway command exposes only its input until the first body
  // read. Materialization can replace that preview with up to 180 UTF-8
  // bytes of the very same command and output, without changing its version.
  private rememberProjection(body: ReadingRow): void {
    if (!this.online || body.bodyOffset || !this.preview || this.preview !== body.input || body.inputLength < 0) { return; }
    let end = 0, bytes = 0;
    while (end < body.text.length) {
      const point = body.text.codePointAt(end) ?? 0;
      bytes += point < 128 ? 1 : point < 2048 ? 2 : point <= 65535 ? 3 : 4;
      if (bytes > 180) { break; }
      end += point <= 65535 ? 1 : 2;
    }
    // Only keep the bounded projection, never a second page of output.
    this.projectedText = body.text.slice(0, end);
    this.projectedMore = !!body.bodyNext || end < body.text.length;
  }
  projected(row: ReadingRow, body: ReadingRow | null): boolean {
    return !!this.projectedText && !!body && body.role === 'body' && body.command &&
      body.key === this.key && body.version === this.version && body.turn === this.turn &&
      row.key === this.key && row.version === this.version && row.turn === this.turn &&
      row.command && row.role === 'activity' && row.inputLength === this.inputLength &&
      row.outputOffset === this.outputOffset && row.text === this.projectedText && row.truncated === this.projectedMore;
  }
  cursor(index: number): string | null {
    if (!Number.isSafeInteger(index) || index < 0 || index >= this.anchors.length) { return null; }
    return this.anchors[index].cursor;
  }
  accept(index: number, page: ReadingPage): ReadingRow | null {
    const cursor = this.cursor(index);
    if (cursor === null || !this.matches(this.original, this.session, this.online) ||
        page.cursor !== cursor || page.session !== this.session || page.rows.length !== 1) { return null; }
    const row = page.rows[0], at = this.anchors[index], count = readingPoints(row.text);
    const checked = this.anchors.length > 1 || this.last >= 0;
    if (!row.command || row.role !== 'body' || row.bodyRole !== 'activity' || row.turn !== this.turn ||
        row.key !== this.key || row.version !== this.version || row.bodyOffset !== Number(cursor) ||
        (this.online && !index && row.inputLength > 0 && !row.text.startsWith(this.preview)) ||
        row.truncated || row.bodyNext !== page.next || count < 1 || row.text.length > (this.online ? 32000 : 65536) ||
        this.online && count > 16000 || (checked || this.total >= 0) && row.bodyLength !== this.total ||
        (checked || this.inputLength >= 0) && (this.inputLength !== row.inputLength || this.outputOffset !== row.outputOffset)) {
      return null;
    }
    const end = new CommandAnchor();
    end.cursor = page.next; end.points = at.points + count; end.units = at.units + row.text.length;
    end.byPoints = at.byPoints && (!page.next || page.next === String(end.points));
    end.byUnits = at.byUnits && (!page.next || page.next === String(end.units));
    if (row.bodyLength >= 0) {
      end.byPoints = end.byPoints && (page.next ? end.points < row.bodyLength : end.points === row.bodyLength);
      end.byUnits = end.byUnits && (page.next ? end.units < row.bodyLength : end.units === row.bodyLength);
    }
    if (!end.byPoints && !end.byUnits || page.next && !/^[1-9][0-9]{0,8}$/.test(page.next) ||
        this.last === index && !!page.next || !page.next && this.anchors.length > index + 1) { return null; }
    const known = this.anchors[index + 1];
    if (known && (known.cursor !== end.cursor || known.points !== end.points || known.units !== end.units ||
        known.byPoints !== end.byPoints || known.byUnits !== end.byUnits)) { return null; }
    // Input and output boundaries always count Unicode scalars, including in
    // archives whose transport cursor counts UTF-16. Never split on blank
    // lines unless the recorded separator really spans exactly those bytes.
    if (row.inputLength >= 0) {
      if (row.outputOffset !== row.inputLength && row.outputOffset !== row.inputLength + 2 ||
          (!page.next && row.outputOffset > end.points)) { return null; }
      const inputEnd = boundary(row.text, row.inputLength - at.points);
      const outputStart = boundary(row.text, row.outputOffset - at.points);
      if (row.text.slice(inputEnd, outputStart) !== '\n'.repeat(outputStart - inputEnd) ||
          outputStart - inputEnd > 2) { return null; }
      row.input = row.text.slice(0, inputEnd);
      row.output = row.text.slice(outputStart);
      row.split = !!(row.input || row.output);
      // The whole-command menu item is only valid with the complete input.
      // Selection of the visible portion is still available on every page.
      row.truncated = !!row.input && (at.points > 0 || row.inputLength > end.points);
    }
    this.inputLength = row.inputLength; this.outputOffset = row.outputOffset; this.total = row.bodyLength;
    if (index === 0) { this.rememberProjection(row); }
    if (page.next && !known) { this.anchors.push(end); }
    if (!page.next) { this.last = index; }
    return row;
  }
}
