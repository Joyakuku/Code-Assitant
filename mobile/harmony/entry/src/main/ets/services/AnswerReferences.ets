import { ReadingBlock, ReadingFile, ReadingRow, ReadingSpan, readingLine } from './ArchiveReader';

// A path found in rendered Markdown can be displayed and copied. Only a
// matching descriptor from that row may open a file through OnlineReader.
export class AnswerReference {
  readonly row: ReadingRow;
  readonly span: ReadingSpan;
  readonly file: ReadingFile | undefined;
  readonly title: string;
  private readonly version: string;
  private readonly fileVersion: string;
  private readonly body: string;
  constructor(row: ReadingRow, span: ReadingSpan) {
    this.row = row; this.span = span; this.file = row.file(span.reference);
    this.version = row.version; this.body = row.text; this.fileVersion = this.file?.version || '';
    const line = readingLine(span.reference);
    this.title = (this.file?.name || span.text || span.reference) + (line ? ' · 第 ' + line + ' 行' : '');
  }
  current(): boolean {
    if (this.row.version !== this.version || this.row.text !== this.body) { return false; }
    const actual = this.row.file(this.span.reference);
    return this.file ? !!actual && actual.version === this.fileVersion && this.file.sameTarget(actual) : !actual;
  }
  label(): string {
    return !this.file ? '仅路径，未核验文件' : this.file.project ? '当前项目' : '答复文件';
  }
}

// Trace from the final action back through its contiguous fragments. A split
// long paragraph can have many display rows but contributes its body once.
export function answerReferences(visible: ReadingRow[], end: ReadingRow): AnswerReference[] {
  if (!end.answer || end.truncated || end.chunkFailure) { return []; }
  const rows: ReadingRow[] = [];
  let remaining = end.answer.length;
  for (let i = visible.lastIndexOf(end); i >= 0 && remaining > 0; i--) {
    const row = visible[i], source = row.original || row;
    if (source.turn !== end.turn || source.truncated || source.chunkFailure || !source.completed ||
        source.role !== 'assistant' || source.phase !== 'final_answer') { return []; }
    const start = remaining - source.text.length;
    if (start < 0 || !end.answer.startsWith(source.text, start) ||
        (start > 0 && (start < 2 || !end.answer.startsWith('\n\n', start - 2)))) { return []; }
    remaining = start > 0 ? start - 2 : 0;
    rows.push(row);
    while (i > 0 && visible[i - 1].original === source) { i--; }
  }
  if (remaining !== 0) { return []; }
  // Keep display order, but let a later, authorized fragment own the entire
  // action. Contradictory descriptors for one path stay blocked for this menu.
  const seen = new Map<string, AnswerReference | null>();
  for (const row of rows.reverse()) {
    if (!row.text.includes('](') && !row.text.includes(':codex-file-citation{')) { continue; }
    const collect = (block: ReadingBlock): void => {
      for (const span of block.spans) {
        if (!span.reference || span.website) { continue; }
        const prior = seen.get(span.reference);
        if (prior === null || prior?.row === row) { continue; }
        if (prior) {
          const file = row.file(span.reference);
          if (!file) { continue; }
          if (prior.file) {
            if (prior.file.version !== file.version || !prior.file.sameTarget(file)) { seen.set(span.reference, null); }
            continue;
          }
        }
        seen.set(span.reference, new AnswerReference(row, span));
      }
    };
    for (const block of (row.original || row).presentation()) {
      collect(block);
      for (const cells of block.cellBlocks) { cells.forEach(collect); }
    }
  }
  const refs: AnswerReference[] = [];
  seen.forEach((entry: AnswerReference | null) => { if (entry) { refs.push(entry); } });
  return refs;
}
