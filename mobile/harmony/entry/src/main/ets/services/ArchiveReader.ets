import { codeParts, CodePart } from './ReadingCode';
import { ArchiveAccount, ArchiveObject, OfflineArchive } from './OfflineArchive';
import { url } from '@kit.ArkTS';

// The gateway counts Unicode scalar values. Some ArkTS runtimes turn
// Array.from(string) into UTF-16 units even for well-formed pairs.
export function readingPoints(text: string): number {
  let count = 0;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code >= 0xd800 && code <= 0xdfff) {
      if (code > 0xdbff || ++i >= text.length) { return -1; }
      const low = text.charCodeAt(i);
      if (low < 0xdc00 || low > 0xdfff) { return -1; }
    }
    count++;
  }
  return count;
}

function readingBoundary(text: string, points: number): number {
  let end = 0;
  while (end < text.length && points-- > 0) {
    end += (text.codePointAt(end) ?? 0) > 0xffff ? 2 : 1;
  }
  return end;
}

function field(record: ArchiveObject, name: string): string {
  return typeof record[name] === 'string' ? record[name] as string : '';
}

// Project only the recorded message clock. A sync/receipt timestamp is
// not evidence of when the author sent it.
export function readingClock(value: Object | null | undefined, now: Date = new Date()): string {
  let millis: number = 0;
  if (typeof value === 'number') { millis = value; }
  else if (typeof value === 'string' && /^\d{4}-\d\d-\d\dT.*(?:Z|[+-]\d\d:\d\d)$/.test(value)) {
    millis = Date.parse(value);
  }
  if (!Number.isFinite(millis) || millis <= 0) { return ''; }
  const date = new Date(millis);
  if (!Number.isFinite(date.getTime())) { return ''; }
  const sameYear = date.getFullYear() === now.getFullYear();
  const today = sameYear && date.getMonth() === now.getMonth() && date.getDate() === now.getDate();
  const prefix = today ? '' : (sameYear ? '' : date.getFullYear() + '年') +
    (date.getMonth() + 1) + '月' + date.getDate() + '日 ';
  return prefix + String(date.getHours()).padStart(2, '0') + ':' + String(date.getMinutes()).padStart(2, '0');
}

export class ReadingSpan {
  kind: string;
  text: string;
  reference: string;
  emphasis: string = '';
  // A website never participates in the authenticated file index.
  website: string = '';
  constructor(kind: string, text: string, reference: string = '') {
    this.kind = kind; this.text = text; this.reference = reference;
  }
}

export function readingWebsite(value: string): string {
  if (!/^(?:https?:\/\/|www\.)/i.test(value) || value.length > 8192 ||
      /[\s\\<>"\x60\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069]/.test(value) ||
      /%(?:0[0-9a-f]|1[0-9a-f]|7f|5c)|%(?![0-9a-f]{2})/i.test(value)) { return ''; }
  const short = /^www\./i.test(value);
  const address = short ? 'https://' + value : value;
  const authority = address.slice(address.indexOf('//') + 2).split(/[/?#]/)[0];
  if (address.length > 8192 || !authority || /[@%]|:$/.test(authority)) { return ''; }
  try {
    const parsed = url.URL.parseURL(address);
    const host = parsed.hostname;
    if ((parsed.protocol !== 'https:' && parsed.protocol !== 'http:') || parsed.username || parsed.password ||
        !host || host.length > 253 || (parsed.port && (Number(parsed.port) < 1 || Number(parsed.port) > 65535)) ||
        (!host.includes(':') && !host.split('.').every((label: string) =>
          /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i.test(label))) ||
        (short && host.split('.').length < 3)) { return ''; }
    return address;
  } catch { return ''; }
}

// Keep matched parentheses in e.g. a wiki path, leaving the sentence's
// closing delimiter and punctuation outside the selectable link.
function bareWebsite(raw: string): string {
  let round = 0, square = 0, end = 0;
  for (; end < raw.length; end++) {
    const ch = raw[end];
    if (ch === '(') { round++; }
    if (ch === '[') { square++; }
    if ((ch === ')' && --round < 0) || (ch === ']' && --square < 0)) { break; }
  }
  while (end && '.,;:!?*_~'.includes(raw[end - 1])) { end--; }
  return raw.slice(0, end);
}

// A display target is never a read grant. Only OnlineReader can associate
// it with an authenticated page's file index.
export class ReadingFile {
  reference: string;
  name: string;
  id: string;
  image: boolean;
  session: string;
  version: string;
  project: string;
  sameTarget(other: ReadingFile): boolean {
    return this.session === other.session && this.reference === other.reference && this.id === other.id &&
      this.image === other.image && this.name === other.name && this.project === other.project;
  }
  constructor(reference: string, name: string, id: string, image: boolean, session: string, version: string, project: string = '') {
    this.reference = reference; this.name = name; this.id = id; this.image = image;
    this.session = session; this.version = version; this.project = project;
  }
}

export function readingLine(path: string): number {
  const line = /(?:#L|:)([1-9][0-9]{0,6})(?:-L?[1-9][0-9]{0,6})?$/.exec(path);
  return line ? Number(line[1]) : 0;
}

// A display label is not a grant. Keep the original destination intact for
// row-level verification, selection of a line and copying the exact path.
export function fileReferenceLabel(title: string, target: string): string {
  const line = readingLine(target);
  const name = (target.split(/[\\/]/).pop() || target).replace(/(?:#L|:)[1-9][0-9]{0,6}(?:-L?[1-9][0-9]{0,6})?$/, '');
  const label = !title || title === target || title === target.split(/[\\/]/).pop() ? name || title || target : title;
  if (!line) { return label; }
  // The confirmed destination owns the line number. A previous display
  // caption must not point the reader to a different line or duplicate it.
  const hint = /(?:[（(]\s*(?:line\s*|L|第\s*)?\d+(?:-L?\d+)?(?:\s*行)?\s*[）)]|(?:#L|:)\d+(?:-L?\d+)?|(?:^|\s)(?:line\s+|L)\d+(?:-L?\d+)?|第\s*\d+\s*行)$/i;
  const stem = label.replace(hint, '').trimEnd().replace(hint, '').trimEnd();
  return (!stem || /^\d+$/.test(stem) ? name || label : stem) + ' (line ' + line + ')';
}

// Markdown permits padding inside parentheses. Only remove horizontal
// delimiters, never internal spaces, control characters or URL encodings.
export function readingDestination(value: string): string {
  return value.replace(/^[ \t]+|[ \t]+$/g, '');
}

export function readingPath(path: string): boolean {
  if (!path || path.length > 4096 || path.trim() !== path || /[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/.test(path) ||
      /^(?:[\\/]{2}|#|\?)/.test(path)) { return false; }
  if (/^file:\/\/(?:localhost)?\/[^/]/i.test(path)) { return true; }
  return /^[A-Za-z]:[\\/]/.test(path) || !/^[A-Za-z][A-Za-z0-9+.\-]*:/.test(path.replace(/:\d+$/, ''));
}

function citationPath(source: string): string {
  let rest = source.slice(21, -1).trim(), path = '';
  const keys = new Set<string>();
  while (rest) {
    const field = /^(path|artifact_kind|purpose)="((?:[^"\\]|\\.)*)"(?=\s|$)/.exec(rest);
    if (!field || keys.has(field[1])) { return ''; }
    keys.add(field[1]);
    if (field[1] === 'path') { path = field[2].replace(/\\(["\\])/g, '$1'); }
    rest = rest.slice(field[0].length).trimStart();
  }
  return path;
}

// A search result identifies a message. Keep the original characters and
// formatting when marking the first occurrence in each visible text run.
export function readingMatch(text: string, term: string): string[] {
  if (!term) { return [text]; }
  const at = text.toLowerCase().indexOf(term.toLowerCase());
  if (at < 0 || text.slice(at, at + term.length).toLowerCase() !== term.toLowerCase()) { return [text]; }
  return [text.slice(0, at), text.slice(at, at + term.length), text.slice(at + term.length)];
}

export class ReadingBlock {
  kind: string;
  text: string;
  label: string;
  indent: number = 0;
  preview: string = '';
  markerWidth: number = 0;
  continued: boolean = false;
  cells: string[][] = [];
  cellBlocks: ReadingBlock[][] = [];
  alignment: string[] = [];
  widths: number[] = [];
  spans: ReadingSpan[] = [];
  visible: string;
  // One inline image occupies one UTF-16 selection position in ArkUI.
  selectable: string = '';
  // Only synthetic ImageSpan slots are excluded from a quote. A user's
  // literal U+FFFC can occur beside one in the same selectable paragraph.
  fileIcons?: number[];
  // Published code blocks are immutable. Keep tokens only as long as the block.
  private highlighted: CodePart[] | null = null;
  tokens(): CodePart[] {
    if (!this.highlighted) { this.highlighted = codeParts(this.text, this.label); }
    return this.highlighted;
  }
  constructor(kind: string, text: string, label: string = '') {
    this.kind = kind; this.text = text; this.label = label; this.visible = text;
    if (kind === 'code' || kind === 'table' || kind === 'literal' || text.length > 16000 ||
        text.includes('|') && text.includes('\n') || /\x60\x60/.test(text)) { return; }
    if (text.includes('](') || text.includes(':codex-file-citation{') || /https?:\/\/|www\./i.test(text)) {
      if (this.links(text)) { return; }
    }
    if (kind === 'user' || text.length > 6000 || /[\\\[\]<>]|\*\*\*/.test(text)) { return; }
    this.format(text);
  }
  private links(text: string): boolean {
    // Consume code before links. Keep unsupported/partial syntax literal.
    const tokens = /\x60[^\x60\n]*\x60|!?\[([^\[\]\n]*)\]\([ \t]*(?:<([^>\n]+)>[ \t]*|((?:[^()\n<>]|\([^()\n]*\))+))\)|:codex-file-citation\{[^{}\n]*\}|((?:https?:\/\/|www\.)[^\s<>"'\x60{}|，。；：？！、（）【】《》「」『』“”‘’…]+)/gi;
    const source = this.kind === 'user' && /https?:\/\/|www\./i.test(text);
    const spans: ReadingSpan[] = [];
    let at = 0, found = false, part = tokens.exec(text);
    const append = (raw: string): void => {
      if (!raw) { return; }
      const fragment = new ReadingBlock('literal', raw);
      if (this.kind !== 'user' && !/[\\<>]|\*\*\*/.test(raw)) { fragment.format(raw); }
      if (fragment.spans.length) { spans.push(...fragment.spans); }
      else { spans.push(new ReadingSpan('text', raw)); }
    };
    while (part) {
      const prefix = text.slice(at, part.index);
      if (prefix.includes('\x60') || spans.length > 48) { return false; }
      const raw = part[0], image = raw.startsWith('!');
      const bare = part[4] ? bareWebsite(raw) : '';
      const path = bare || (raw.startsWith(':') ? citationPath(raw) : part[2] || readingDestination(part[3] || ''));
      const escaped = prefix.endsWith('\\') || !!bare &&
        (/[a-z0-9_@./:+%=\[-]$/i.test(prefix) || /\]\([ \t]*<?$/.test(prefix));
      const website = !escaped && !image && !raw.startsWith(':') ? readingWebsite(path) : '';
      // Interpret wrappers only after classifying a real Markdown file
      // token. Formatting never changes the path or creates an extra link.
      const local = !website && !bare && !raw.startsWith('\x60') && !escaped && readingPath(path);
      const decorate = local && !image && this.kind !== 'user';
      let wrapper = '';
      if (decorate) {
        for (const marker of ['**', '~~', '*']) {
          const before = prefix.length - marker.length;
          if (prefix.endsWith(marker) && text.startsWith(marker, tokens.lastIndex) &&
              prefix.charAt(before - 1) !== marker[0] && prefix.charAt(before - 1) !== '\\' &&
              text.charAt(tokens.lastIndex + marker.length) !== marker[0]) {
            wrapper = marker; tokens.lastIndex += marker.length; break;
          }
        }
      }
      append(wrapper ? prefix.slice(0, -wrapper.length) : prefix);
      if (website) {
        const link = new ReadingSpan('website', bare || (source ? raw : (part[1] || '').trim() || path));
        link.website = website; spans.push(link); found = true;
        if (bare) { tokens.lastIndex = part.index + bare.length; }
      } else if (!local) { append(raw); }
      else {
        const name = path.split(/[\\/]/).pop() || path;
        let label = (part[1] || '').trim();
        if (decorate && !wrapper) {
          const inner = /^(\*\*|~~|\*)([^*~\n]+)\1$/.exec(label);
          if (inner && inner[2] === inner[2].trim()) { wrapper = inner[1]; label = inner[2]; }
        }
        label = label.replace(/^\x60([^\x60]+)\x60$/, '$1');
        if (!label || label === path) { label = name; }
        const link = new ReadingSpan(image ? 'image' : 'link',
          source ? raw : image ? label : fileReferenceLabel(label, path), path);
        link.emphasis = wrapper === '**' ? 'bold' : wrapper === '*' ? 'italic' : wrapper ? 'strike' : '';
        spans.push(link); found = true;
      }
      at = tokens.lastIndex; part = tokens.exec(text);
    }
    append(text.slice(at));
    if (!found || spans.length > 50) { return false; }
    this.spans = spans; this.visible = spans.map((span: ReadingSpan) => span.text).join('');
    if (spans.some((span: ReadingSpan) => span.kind === 'link' && !!span.reference)) {
      const icons: number[] = [];
      let offset = 0;
      this.selectable = spans.map((span: ReadingSpan): string => {
        const icon = span.kind === 'link' && !!span.reference;
        if (icon) { icons.push(offset); offset++; }
        offset += span.text.length;
        return (icon ? '\uFFFC' : '') + span.text;
      }).join('');
      this.fileIcons = icons;
    }
    return true;
  }
  private format(text: string): void {
    // Only complete, non-nested runs. Selection offsets are measured in the
    // displayed string, while whole-answer copy still reads the original row.
    const pattern = /\x60([^\x60\n]+)\x60|\*\*([^*\x60\n]+)\*\*|~~([^~\x60*\n]+)~~|\*([^*\x60\n]+)\*/g;
    let position = 0, part = pattern.exec(text);
    const spans: ReadingSpan[] = [];
    while (part) {
      if (spans.length >= 48) { return; }
      const prefix = text.slice(position, part.index);
      if (prefix.includes('`') || prefix.includes('**')) { return; }
      if (prefix) { spans.push(new ReadingSpan('text', prefix)); }
      const kind = part[1] ? 'code' : part[2] ? 'bold' : part[3] ? 'strike' : 'italic';
      const content = part[1] || part[2] || part[3] || part[4];
      if (kind !== 'code' && (content.trim() !== content || content.includes('~~') ||
          prefix.includes('~~') || prefix.includes('*'))) { return; }
      if (kind === 'italic' && /[A-Za-z0-9_]/.test(text.charAt(part.index - 1)) &&
          /[A-Za-z0-9_]/.test(text.charAt(pattern.lastIndex))) { return; }
      spans.push(new ReadingSpan(kind, content));
      position = pattern.lastIndex; part = pattern.exec(text);
    }
    if (spans.length) {
      const tail = text.slice(position);
      if (tail.includes('`') || tail.includes('**') || tail.includes('~~') ||
          (tail.includes('*') && spans.some((span: ReadingSpan) => span.kind === 'italic'))) { return; }
      if (tail) { spans.push(new ReadingSpan('text', tail)); }
      this.spans = spans;
      this.visible = spans.map((span: ReadingSpan) => span.text).join('');
    }
  }
}

function tableCells(line: string): string[] {
  const value = line.trim();
  if (!value.includes('|') || value.length > 2048 || value.includes('\\\\')) { return []; }
  const cells: string[] = [];
  let cell = '';
  for (let i = value.startsWith('|') ? 1 : 0; i < value.length; i++) {
    if (value[i] === '\\' && value[i + 1] === '|') { cell += '|'; i++; }
    else if (value[i] === '|') {
      cells.push(cell.trim()); cell = '';
      if (cells.length > 8) { return []; }
    } else { cell += value[i]; }
  }
  if (cell || !value.endsWith('|')) { cells.push(cell.trim()); }
  return cells.length >= 2 && cells.length <= 8 ? cells : [];
}

function readingTable(lines: string[]): ReadingBlock | null {
  if (lines.length < 2 || lines.length > 33) { return null; }
  const markers = tableCells(lines[1]);
  if (!markers.length || markers.some((cell: string) => !/^:?-{3,}:?$/.test(cell))) { return null; }
  const cells: string[][] = [];
  const cellBlocks: ReadingBlock[][] = [];
  let spanCount = 0;
  const widths = markers.map(() => 6);
  for (let index = 0; index < lines.length; index++) {
    if (index === 1) { continue; }
    const row = tableCells(lines[index]);
    if (row.length !== markers.length || (cells.length + 1) * markers.length > 96) { return null; }
    const parsed: ReadingBlock[] = [];
    for (let column = 0; column < row.length; column++) {
      // Split on unescaped separators first. An unmatched backtick on
      // either side of a separator keeps the entire paragraph literal.
      const cell = new ReadingBlock('cell', row[column]);
      if (row[column].includes('`') && !cell.spans.some((span: ReadingSpan) => span.kind === 'code')) { return null; }
      spanCount += cell.spans.length;
      if (spanCount > 160) { return null; }
      parsed.push(cell);
      const units = cell.visible.replace(/[^\x00-\x7f]/g, 'xx').length;
      widths[column] = Math.min(24, Math.max(widths[column], units));
    }
    cells.push(row); cellBlocks.push(parsed);
  }
  const block = new ReadingBlock('table', lines.join('\n'));
  block.cells = cells; block.cellBlocks = cellBlocks; block.widths = widths;
  block.alignment = markers.map((marker: string) => marker.endsWith(':') ?
    (marker.startsWith(':') ? 'center' : 'end') : 'start');
  return block;
}

// Only blank lines outside code fences are safe restart points. A delimiter
// arriving later can turn the last paragraph into a table. A completed row,
// correction, or ambiguous line ending is always parsed from the beginning.
export class ReadingMarkup {
  blocks: ReadingBlock[] = [];
  private stable: number = 0;
  private offset: number = 0;
  private original: string = '';
  update(text: string, completed: boolean): ReadingBlock[] {
    const reuse = !completed && this.offset > 0 && text.startsWith(this.original);
    const start = reuse ? this.offset : 0;
    const result = reuse ? this.blocks.slice(0, this.stable) : [];
    this.offset = start; this.stable = result.length; this.original = text;
    let lines: string[] = [], fence = '', language = '', equation = '', at = start;
    let style = '', marker = '', depth = 0, hanging = 0, group = result.length;
    const siblings: ReadingBlock[][] = [];
    const flush = (closed: boolean = false): void => {
      if (!lines.length) { return; }
      const value = lines.join('\n');
      const table = !style && !fence && lines.length > 1 ? readingTable(lines) : null;
      if (table) { result.push(table); }
      else if (value) {
        const block = new ReadingBlock(fence ? 'code' : style || (value.length > 32768 ? 'literal' : 'text'),
          value, fence ? language : marker);
        if (closed && fence && value.trim()) {
          const format = language.toLowerCase();
          if (['math', 'tex', 'latex'].includes(format) && value.length <= 4096) { block.preview = 'math'; }
          if (format === 'mermaid' && value.length <= 16384) { block.preview = 'mermaid'; }
        } else if (!fence && !style && value.length <= 4100) {
          const trimmed = value.trim();
          const dollars = trimmed.startsWith('$$') && trimmed.endsWith('$$');
          const bracket = trimmed.startsWith('\\[') && trimmed.endsWith('\\]');
          if (dollars || bracket) {
            const inner = trimmed.slice(2, -2);
            if (inner.trim() && !inner.includes(dollars ? '$$' : '\\]')) {
              block.kind = 'code'; block.label = '公式'; block.text = inner; block.visible = inner;
              block.spans = []; block.preview = 'math';
            }
          }
        }
        block.indent = depth;
        if (style === 'list') {
          block.continued = group < result.length && result[result.length - 1].kind === 'list';
          if (!block.continued) { siblings.length = 0; }
          if (siblings.length > depth + 1) { siblings.splice(depth + 1); }
          while (siblings.length <= depth) { siblings.push([]); }
          const peers = siblings[depth];
          const width = peers.length ? peers[0].markerWidth : 0;
          block.markerWidth = Math.max(width, marker.length);
          // Revisit peers only on a digit-width increase, at most nine times.
          if (marker.length > width) {
            for (const peer of peers) { peer.markerWidth = marker.length; }
          }
          peers.push(block);
        }
        result.push(block);
      }
      lines = []; style = ''; marker = ''; depth = 0; hanging = 0;
    };
    for (const raw of text.slice(start).split('\n')) {
      at += raw.length + 1;
      const line = raw.endsWith('\r') ? raw.slice(0, -1) : raw;
      if (equation) {
        lines.push(line);
        if (line.trim() === equation) {
          flush(); equation = '';
          if (at <= text.length) { this.offset = at; this.stable = result.length; }
        }
      } else if (fence) {
        const end = /^ {0,3}([\x60]+|~+)[ \t]*$/.exec(line);
        if (end && end[1][0] === fence[0] && end[1].length >= fence.length) {
          flush(true); fence = ''; language = '';
          if (at <= text.length) { this.offset = at; this.stable = result.length; }
        } else { lines.push(line); }
      } else {
        const opening = /^ {0,3}([`]{3,}|~{3,})(.*)$/.exec(line);
        const heading = /^ {0,3}(#{1,6})\s+(.+)$/.exec(line);
        const list = /^( *)([-*+]|[0-9]{1,9}[.)])\s+(.+)$/.exec(line);
        if (opening) { flush(); fence = opening[1]; language = opening[2].trim(); }
        else if (line.trim() === '$$' || line.trim() === '\\[') {
          flush(); equation = line.trim() === '$$' ? '$$' : '\\]'; lines.push(line);
        }
        else if (!style && lines.length === 1 && !lines[0].includes('|') && /^ {0,3}(?:=+|-+)[ \t]*$/.test(line)) {
          style = 'heading'; marker = line.trim().startsWith('=') ? '#' : '##'; flush();
        }
        else if (/^ {0,3}(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$/.test(line)) {
          flush(); result.push(new ReadingBlock('rule', line)); group = result.length;
        }
        else if (!style && /^ {0,3}!(?:\[[^\]\n]*\])\(.+\) *$/.test(line) && !line.includes('\x60')) {
          // Consecutive image lines each have their own bounded viewport.
          const picture = new ReadingBlock('text', line.trim());
          if (picture.spans.length === 1 && picture.spans[0].kind === 'image') {
            flush(); result.push(picture);
          } else { lines.push(line); }
        }
        else if (heading) {
          flush();
          const title = heading[2].trimEnd().replace(/(^|[ \t])#+$/, '').trimEnd();
          if (title) { result.push(new ReadingBlock('heading', title, heading[1])); }
        }
        else if (list) {
          flush();
          style = 'list'; depth = Math.min(4, Math.floor(list[1].length / 2));
          marker = list[2].length === 1 ? '•' : list[2];
          hanging = line.length - list[3].length;
          const task = list[2].length === 1 ? /^\[([ xX])\][ \t]+(.+)$/.exec(list[3]) : null;
          if (task) { marker = task[1] === ' ' ? '☐' : '☑'; lines.push(task[2]); }
          else { lines.push(list[3]); }
        } else if (/^ {0,3}>/.test(line)) {
          const quote = /^ {0,3}((?:>[ \t]?)+)(.*)$/.exec(line)!;
          const level = Math.min(4, quote[1].replace(/[ \t]/g, '').length - 1);
          if (style !== 'quote' || level !== depth) { flush(); }
          style = 'quote'; depth = level; lines.push(quote[2]);
        } else if (!line.trim()) {
          flush(); group = result.length;
          if (at <= text.length) { this.offset = at; this.stable = result.length; }
        } else if (style === 'list' && line.startsWith(' '.repeat(hanging))) {
          lines.push(line.slice(hanging));
        } else {
          if (style) { flush(); }
          lines.push(line);
        }
      }
      // Bound native view creation for pathological input, not message
      // length. Keep even the unformatted tail in the same reading flow.
      if (result.length >= 1024 && !fence && at < text.length) {
        flush();
        result.push(new ReadingBlock('literal', text.slice(at)));
        this.offset = 0; this.stable = 0; this.blocks = result; return result;
      }
    }
    flush();
    this.blocks = result; return result;
  }
}

export function readingBlocks(text: string): ReadingBlock[] { return new ReadingMarkup().update(text, true); }

// These are events in the recorded turn, never current task or workspace state.
export function eventSummary(row: ArchiveObject): string {
  const kind = field(row, 'kind'), role = field(row, 'role');
  if (role === 'fileChanges' && kind === 'fileChanges') {
    const summary = row['fileSummary'] as ArchiveObject;
    const files = summary?.['files'] as ArchiveObject[];
    if (!Array.isArray(files) || !files.length || summary['count'] !== files.length) { return ''; }
    let added = 0, removed = 0;
    for (const item of files) {
      const plus = item?.['added'] as number, minus = item?.['removed'] as number;
      if (!Number.isSafeInteger(plus) || plus < 0 || !Number.isSafeInteger(minus) || minus < 0) { return ''; }
      added += plus; removed += minus;
    }
    if (!Number.isSafeInteger(added) || !Number.isSafeInteger(removed) ||
        added !== summary['added'] || removed !== summary['removed']) { return ''; }
    return (summary['basis'] === 'net' ? '本轮净变更' : '本轮修改记录') + ' · ' +
      String(files.length) + ' 个文件  +' + String(added) + '  −' + String(removed);
  }
  if (role !== 'activity') { return ''; }
  if (kind === 'contextCompaction') { return field(row, 'text').trim() || field(row, 'title') || '已整理上下文'; }
  const event = row['agentEvent'] as ArchiveObject;
  const agents = event?.['agents'] as ArchiveObject[];
  if (!Array.isArray(agents) || !agents.length || agents.length > 128) { return ''; }
  const action = field(event, 'event');
  if (!['started', 'completed', 'interrupted', 'observed', 'interacted'].includes(action)) { return ''; }
  const names: string[] = [];
  // A collaboration call may observe a completed recipient. Keep its operation
  // and detail route. Completion itself belongs to the transient capsule.
  const tool = action === 'observed' && kind === 'collabAgentToolCall' ? field(row, 'toolName') : '';
  const operation = tool === 'wait' || tool === 'wait_agent' ? '等待子智能体' :
    tool === 'spawnAgent' || tool === 'spawn_agent' ? '启动子智能体' :
    tool === 'sendInput' || tool === 'send_input' ? '发送输入' : '协作记录';
  for (const agent of agents) {
    if (!agent || !field(agent, 'name')) { return ''; }
    const name = field(agent, 'name').split('/').filter((part: string) => !!part).pop() || '子智能体';
    const status = action === 'observed' ? field(agent, 'status') : action;
    if (action === 'observed' && kind === 'collabAgentToolCall' && status !== 'errored') {
      names.push(operation + ' · ' + name.slice(0, 256));
      continue;
    }
    const label = status === 'completed' ? '已完成' : status === 'started' ? '已启动' :
      status === 'interrupted' || status === 'shutdown' ? '已停止' : status === 'running' ? '当时运行中' :
      status === 'pendingInit' ? '等待启动' : status === 'errored' ? '失败' : status === 'interacted' ? '协作记录' : '状态未知';
    names.push(name.slice(0, 256) + ' · ' + label);
  }
  return names.join('\n');
}

// Immutable evidence from the wire. No message body or gateway credentials
// are retained by the foreground notice tracker.
export class AgentSignal {
  id: string;
  name: string;
  state: string;
  constructor(id: string, name: string, state: string) {
    this.id = id; this.name = name; this.state = state;
  }
}

function noticeTitle(action: string): string {
  if (action === 'started') { return '已启动子智能体'; }
  if (action === 'completed') { return '子智能体已完成'; }
  if (action === 'interrupted') { return '子智能体已停止'; }
  return action === 'interacted' ? '与子智能体协作' : '';
}

function consistentNotice(action: string, item: ArchiveObject): boolean {
  const status = field(item, 'status');
  return !item['status'] || ['completed', 'success', 'succeeded'].includes(status) ||
    (action === 'started' && ['running', 'pendingInit', 'started', 'inProgress'].includes(status)) ||
    (action === 'interrupted' && ['interrupted', 'shutdown', 'stopped'].includes(status));
}

function agentSignals(row: ArchiveObject): AgentSignal[] | null {
  const event = row['agentEvent'] as ArchiveObject, agents = event?.['agents'] as ArchiveObject[];
  if (row['role'] !== 'activity' || !Array.isArray(agents) || !agents.length || agents.length > 128) { return null; }
  const action = field(event, 'event');
  const observed = row['kind'] === 'collabAgentToolCall' && action === 'observed';
  if (!observed && (row['kind'] !== 'subAgentActivity' || agents.length !== 1 ||
    !noticeTitle(action) || !consistentNotice(action, row) || !consistentNotice(action, event))) { return null; }
  const result: AgentSignal[] = [], seen = new Set<string>();
  for (const agent of agents) {
    if (!agent || typeof agent !== 'object' || (!observed && !consistentNotice(action, agent))) { return null; }
    const id = field(agent, 'id'), name = field(agent, 'name').trim();
    if (!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(id) || seen.has(id.toLowerCase()) ||
      !name || name.length > 512 || /[\u0000-\u001f\u007f]/.test(name)) { return null; }
    seen.add(id.toLowerCase());
    const label = name.split('/').filter((part: string) => !!part.trim()).pop()?.trim() || '子智能体';
    result.push(new AgentSignal(id, label, observed ? field(agent, 'status') : action));
  }
  return result;
}

function pureAgentNotice(row: ArchiveObject, signals: AgentSignal[] | null): boolean {
  if (row['kind'] !== 'subAgentActivity' || signals?.length !== 1 || row['truncated'] === true ||
      row['text'] || row['turnError'] || (row['title'] && row['title'] !== noticeTitle(signals[0].state)) ||
      (row['activityType'] && row['activityType'] !== 'agent') ||
      !field(row, 'key') || !field(row, 'version') || !field(row, 'turnId')) { return false; }
  // sync.cursors supplies this alias on every non-process row, even when
  // no detail exists. A foreign cursor or real payload still needs a row.
  const cursor = row['detailCursor'];
  if ((cursor !== undefined && cursor !== null && cursor !== '' && cursor !== row['key']) ||
      row['hasDetail'] === true || (row['id'] && row['id'] !== row['key'])) { return false; }
  for (const name of ['error', 'alert', 'processAlert', 'interaction', 'requestId', 'requests', 'toolName',
    'commandActions', 'input', 'output', 'processCursor', 'attachments', 'fileSummary', 'activityFiles', 'changes',
    'steps', 'textRef', 'activityInputLength', 'activityOutputOffset']) {
    const value = row[name];
    if (value && !(Array.isArray(value) && value.length === 0)) { return false; }
  }
  return true;
}

export class ReadingChange {
  path: string;
  added: number;
  removed: number;
  constructor(path: string, added: number, removed: number) {
    this.path = path; this.added = added; this.removed = removed;
  }
}

// These names and counts describe recorded events. They never grant file access.
function recordedChanges(record: ArchiveObject, summary: string): ReadingChange[] {
  const event = record['fileSummary'] as ArchiveObject;
  const input = (event ? (summary ? event['files'] : null) : record['activityFiles']) as ArchiveObject[];
  if (!Array.isArray(input) || input.length > 512) { return []; }
  const result: ReadingChange[] = [];
  for (const file of input) {
    const path = file && field(file, 'path'), plus = file?.['added'] as number, minus = file?.['removed'] as number;
    if (!path || !path.trim() || path.length > 4096 || /[\u0000-\u001f\u007f]/.test(path) ||
        !Number.isSafeInteger(plus) || !Number.isSafeInteger(minus) || plus < 0 || minus < 0) { return []; }
    result.push(new ReadingChange(path, plus, minus));
  }
  return result;
}

// Keep the clock separate from the normalized milliseconds. Missing evidence
// can be supplied by another row, but a bad endpoint or mixed clocks cannot.
const relativeClock = 1, epochClock = 2, invalidClock = relativeClock | epochClock;
const turnIso = /^(\d{4})-(\d\d)-(\d\d)T(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$/;

function turnInstant(value: Object | null | undefined): number {
  if (typeof value === 'number') {
    if (!Number.isFinite(value) || value < 1 || value > 253402300799999) { return 0; }
    return value >= 1000000000 && value < 10000000000 ? Math.round(value * 1000) : Math.trunc(value);
  }
  if (typeof value !== 'string' || value.length > 64) { return 0; }
  const parts = turnIso.exec(value);
  if (!parts || parts[0].length !== value.length) { return 0; }
  const month = Number(parts[2]), day = Number(parts[3]);
  if (month < 1 || month > 12 || day < 1 || day > new Date(Date.UTC(Number(parts[1]), month, 0)).getUTCDate()) { return 0; }
  const time = Date.parse(value);
  return time > 0 ? time : 0;
}

function clockOf(value: Object | null | undefined, millis: number): number {
  if (value === null || value === undefined) { return 0; }
  if (!millis) { return invalidClock; }
  return typeof value === 'number' && value < 1000000000 ? relativeClock : epochClock;
}

export class ReadingRow {
  agentSignals: AgentSignal[] | null = null;
  noticeOnly: boolean = false;
  key: string;
  version: string;
  role: string;
  text: string;
  order: number;
  truncated: boolean;
  attachments: string[] = [];
  attachmentRefs: ArchiveObject[] = [];
  files: ReadingFile[] = [];
  sameFiles(row: ReadingRow): boolean {
    return this.files.length === row.files.length &&
      this.files.every((file: ReadingFile, i: number) => file.sameTarget(row.files[i]));
  }
  file(path: string): ReadingFile | undefined {
    return this.files.find((file: ReadingFile) => file.reference === path);
  }
  response: boolean;
  bodyRole: string = '';
  reasoningCount: number;
  turn: string;
  turnStatus: string;
  turnError: boolean;
  completionKnown: boolean;
  originalQuestion: boolean;
  phase: string;
  completed: boolean;
  answer: string = '';
  messageTime: string = '';
  // Local presentation identity only. Never persisted or used for a request.
  renderId: number = 0;
  // The full body changes immediately. Only parsing and painting may wait.
  private pendingMarkup: boolean = false;
  // A live display row has no authority, attachments or command metadata.
  // Never edit a row held by an online snapshot to keep an ArkUI key alive.
  private liveDisplay: boolean = false;
  private onAppend: ((animate: boolean) => void) | null = null;
  private admitted: number = -1;
  admit(count: number): void {
    if (this.liveDisplay) { this.admitted = count; }
  }
  canAnimateAnswer(): boolean {
    return this.plainReply() && this.completed && this.phase === 'final_answer' &&
      !this.text.startsWith('<proposed_plan>') && (!this.kind || this.kind === 'agentMessage');
  }
  finalStart(next: ReadingRow): number {
    return this.liveDisplay && this.admitted >= 0 && next.canAnimateAnswer() && this.key === next.key &&
      this.turn === next.turn && (!this.phase || this.phase === next.phase) && this.kind === next.kind &&
      next.text.startsWith(this.text) ? this.admitted : -1;
  }
  watchAppend(callback: (animate: boolean) => void): void {
    if (this.liveDisplay) { this.onAppend = callback; }
  }
  unwatchAppend(callback: (animate: boolean) => void): void {
    if (!this.liveDisplay || this.onAppend === callback) { this.onAppend = null; }
  }
  finishTail(): void {
    if (!this.liveDisplay) { return; }
    // A tool or another message can close this reply without completing
    // the whole turn. The final line has no obligation to end in a blank.
    this.enteringReply = false;
    this.onAppend?.(false);
    this.onAppend = null; this.liveDisplay = false;
  }
  private plainReply(): boolean {
    return this.role === 'assistant' && !!this.key && !!this.turn && this.turn !== 'history' &&
      !this.original && !this.truncated && !this.response && !this.promptQuestion && !this.turnError && !this.bodyRole &&
      !this.files.length && !this.attachments.length && !this.attachmentRefs.length &&
      !this.changes.length && !this.alert && !this.command && !this.toolName && !this.activityType &&
      !this.commandActions.length && !this.split && !this.pagedActivity && !this.previewActions;
  }
  sameLayout(old: ReadingRow): boolean {
    return this.plainReply() && old.plainReply() && this.turn === old.turn && this.key === old.key &&
      this.phase === old.phase && this.kind === old.kind && this.order === old.order &&
      this.turnStatus === old.turnStatus && this.status === old.status && this.turnOpen === old.turnOpen &&
      this.completionKnown === old.completionKnown && this.completed === old.completed &&
      this.turnClock === old.turnClock && this.turnStartedAt === old.turnStartedAt && this.turnCompletedAt === old.turnCompletedAt &&
      this.messageTime === old.messageTime && this.answer === old.answer;
  }
  private streaming(): boolean {
    return this.turnStatus === 'inProgress' && !this.answer && !this.completed && this.plainReply() &&
      !['completed', 'failed', 'interrupted', 'cancelled', 'canceled', 'stopped'].includes(this.status) &&
      !this.text.startsWith('<proposed_plan>') && (!this.kind || this.kind === 'agentMessage');
  }
  private lineStart: number = 0;
  private scanned: number = 0;
  private fence: string = '';
  private mathEnd: string = '';
  private boundary: number = 0;
  // Inspect each complete line once. A blank line inside a fenced example
  // belongs to the example, not to the containing answer.
  sealedLength(after: number = -1): number {
    // A paced reader requests just the next boundary. Other callers can
    // query the full sealed prefix without ever re-scanning partial lines.
    if (after >= 0 && this.boundary > after) { return this.boundary; }
    let end = this.text.indexOf('\n', this.scanned);
    while (end >= 0) {
      const repeatedBlank = this.boundary === this.lineStart;
      const line = this.text.slice(this.lineStart, end).replace(/\r$/, '');
      this.lineStart = end + 1;
      if (this.mathEnd) {
        if (line.trim() === this.mathEnd) { this.mathEnd = ''; this.boundary = this.lineStart; }
      } else if (this.fence) {
        const closing = /^ {0,3}([~]+|[\x60]+)[ \t]*$/.exec(line);
        if (closing && closing[1][0] === this.fence[0] && closing[1].length >= this.fence.length) {
          this.fence = ''; this.boundary = this.lineStart;
        }
      } else {
        const opening = /^ {0,3}([~]{3,}|[\x60]{3,})/.exec(line);
        if (opening) { this.fence = opening[1]; }
        else if (line.trim() === '$$' || line.trim() === '\\[') {
          this.mathEnd = line.trim() === '$$' ? '$$' : '\\]';
        } else if (!line.trim()) { this.boundary = this.lineStart; }
      }
      if (after >= 0 && this.boundary > after && !repeatedBlank) { this.scanned = this.lineStart; return this.boundary; }
      end = this.text.indexOf('\n', this.lineStart);
    }
    this.scanned = this.text.length;
    return this.boundary;
  }
  sealedBlocks(end: number): ReadingBlock[] {
    this.markup = this.markup || new ReadingMarkup();
    this.pendingMarkup = end !== this.text.length;
    return this.markup.update(this.text.slice(0, end), false);
  }
  private enteringReply: boolean = false;
  enteringTail(): boolean { return this.enteringReply; }
  takeReply(): boolean {
    const enter = this.enteringReply;
    this.enteringReply = false;
    return enter;
  }
  displayTail(entering: boolean = false): ReadingRow {
    if (this.liveDisplay || !this.streaming()) { return this; }
    const view = new ReadingRow({ 'key': this.key, 'turnId': this.turn, 'version': this.version, 'role': this.role,
      'text': this.text, 'order': this.order, 'phase': this.phase, 'kind': this.kind, 'turnStatus': this.turnStatus,
      'turnCompletionKnown': this.completionKnown, 'status': this.status } as ArchiveObject);
    view.liveDisplay = true; view.enteringReply = entering;
    view.messageTime = this.messageTime; view.turnOpen = this.turnOpen;
    view.turnClock = this.turnClock; view.turnStartedAt = this.turnStartedAt; view.turnCompletedAt = this.turnCompletedAt;
    return view;
  }
  appendTail(next: ReadingRow, animate: boolean = true): boolean {
    if (!this.liveDisplay || !next.streaming() || !next.sameLayout(this) ||
        next.text.length <= this.text.length || !next.text.startsWith(this.text)) { return false; }
    this.text = next.text; this.version = next.version;
    this.pendingMarkup = true;
    this.onAppend?.(animate);
    return true;
  }
  // A gateway process cursor may cover both public progress messages and
  // tools. Keep its paging identity separate from the visual subdivisions.
  turnOpen: boolean = false;
  timingOnly: boolean = false;
  // Display geometry only. These never populate answer, turn or completion.
  previewActions: boolean = false;
  previewElapsed: string = '';
  previewDisclosure: boolean = false;
  turnStartedAt: number = 0;
  turnCompletedAt: number = 0;
  turnClock: number = 0;
  changes: ReadingChange[] = [];
  toolName: string = '';
  netChanges: boolean = false;
  activityType: string = '';
  commandActions: string[] = [];
  responseTurn: string = '';
  responseQuestion: string = '';
  responseAnswer: string = '';
  stepsOnly: boolean = false;
  planRevision: string | undefined = undefined;
  questionMirror: boolean = false;
  promptQuestion: boolean = false;
  // Preserve the ordered display, never the previous tool payload or grants.
  pendingSections: ReadingRow[] = [];
  activityLabel: string = '';
  retainProcess(old: ReadingRow): void {
    if (this === old || this.role !== 'process' || old.role !== 'process' || !this.key ||
        this.key !== old.key || !this.turn || this.turn !== old.turn || this.sections.length ||
        this.turnError || this.count < old.count || this.count === this.reasoningCount) { return; }
    if (this.version && this.version === old.version && this.count === old.count && this.ended === old.ended &&
        this.alert === old.alert && this.turnStatus === old.turnStatus && old.sections.length) {
      this.sections = old.sections;
      return;
    }
    if (!old.sections.length) {
      this.pendingSections = old.pendingSections;
      if (!this.activityLabel && !this.stepsOnly) { this.activityLabel = old.activityLabel; }
      return;
    }
    for (const part of old.sections) {
      if (!part.key || (part.response ? part.responseTurn : part.turn) !== this.turn) { continue; }
      if (part.role === 'process') {
        const display = new ReadingRow({ 'key': part.key, 'turnId': this.turn } as ArchiveObject, 'process');
        display.alert = part.alert; display.ended = part.ended;
        display.count = part.count; display.reasoningCount = part.reasoningCount;
        display.activityLabel = part.alert === 'approval' ? '审批记录' :
          part.activityLabel || processSummary(groupProcessSteps(part.inlineSteps), part.ended);
        this.pendingSections.push(display);
      } else if (part.kind === 'contextCompaction' && part.role === 'event') {
        this.pendingSections.push(new ReadingRow({ 'key': part.key, 'turnId': this.turn, 'role': 'activity',
          'kind': part.kind, 'version': part.version } as ArchiveObject));
      } else if ((part.role === 'assistant' || (part.role === 'user' && part.response)) && part.text.trim()) {
        // A process preview may contain only the first 1200 bytes of a
        // paragraph. Losing the next detail request must not erase that
        // verified prefix. The pending record carries no cursor or action.
        const record = { 'role': part.role, 'turnId': this.turn, 'key': part.key, 'version': part.version,
          'text': part.text, 'truncated': part.truncated, 'phase': 'commentary' } as ArchiveObject;
        if (part.response) { record['interaction'] = 'response'; }
        this.pendingSections.push(new ReadingRow(record));
      }
    }
  }
  sections: ReadingRow[] = [];
  inlineSteps: ReadingRow[] = [];
  splitProcess(rows: ReadingRow[]): boolean {
    if (this.role !== 'process' || !rows.length || this.sections.length) { return false; }
    const sections: ReadingRow[] = [];
    let steps: ReadingRow[] = [], boundary = this.key;
    const flush = (ended: boolean): void => {
      if (!steps.length) { return; }
      const part = new ReadingRow({ 'key': boundary, 'turnId': this.turn, 'version': this.version,
        'turnStatus': this.turnStatus, 'processCount': steps.length } as ArchiveObject, 'process');
      part.ended = ended || this.ended; part.laterQuestion = this.laterQuestion;
      part.alert = steps.some((row: ReadingRow) => ['pendingApproval', 'waitingForApproval'].includes(row.status)) ?
        'approval' : steps.some((row: ReadingRow) => ['failed', 'error', 'errored'].includes(row.status)) ? 'failed' : '';
      part.inlineSteps = steps;
      part.reasoningCount = steps.filter((step: ReadingRow) => step.kind === 'reasoning' || step.role === 'reasoning').length;
      const groups = groupProcessSteps(visibleProcessSteps(steps));
      if (groups.length) { part.activityLabel = processSummary(groups, part.ended); }
      sections.push(part); steps = [];
    };
    for (const row of rows) {
      if (row.kind === 'contextCompaction' && row.role === 'event' && row.key && row.turn === this.turn) {
        flush(true);
        sections.push(row); boundary = this.key + ':' + row.key;
      } else if (row.response && row.role === 'user' && row.key && row.responseTurn === this.turn &&
          (row.text.trim() || row.attachments.length || row.truncated)) {
        flush(true);
        sections.push(row); boundary = this.key + ':' + row.key;
      } else if (row.role === 'assistant' && !row.response && row.turn === this.turn && row.key && row.text.trim() &&
          !['reasoning', 'loading', 'placeholder', 'contextCompaction', 'commandExecution'].includes(row.kind)) {
        flush(true);
        sections.push(row); boundary = this.key + ':' + row.key;
      } else {
        steps.push(row);
      }
    }
    if (!sections.length) { return false; }
    flush(false);
    // Missing steps remain reachable via the real cursor. Never hide an
    // off-page failure or approval behind a clean-looking partial preview.
    const missing = Math.max(0, this.count - rows.length);
    const alert = this.alert && !sections.some((part: ReadingRow) => part.alert === this.alert) ? this.alert : '';
    if (missing || alert) {
      const remainder = new ReadingRow({ 'key': this.key + ':more', 'turnId': this.turn, 'version': this.version,
        'processCount': missing, 'processAlert': alert } as ArchiveObject, 'process');
      remainder.ended = true;
      if (this.ended) { sections.push(remainder); } else { sections.unshift(remainder); }
    }
    this.pendingSections = []; this.sections = sections;
    return true;
  }
  command: boolean;
  kind: string;
  status: string;
  alert: string;
  count: number;
  ended: boolean = false;
  laterQuestion: boolean = false;
  input: string = '';
  output: string = '';
  split: boolean = false;
  inputLength: number = -1;
  outputOffset: number = -1;
  pagedActivity: boolean = false;
  bodyOffset: number = 0;
  bodyLength: number = -1;
  resumeOffset: number = 0;
  bodyNext: string = '';
  synced: number;
  // A list item may present a range of already parsed blocks. The source
  // message stays intact for search, cache, copy and the live protocol.
  original: ReadingRow | null = null;
  private range: ReadingBlock[] | null = null;
  prefixContinues: boolean = false;
  prefixStart: number = 0;
  // A very long result has a bounded, bidirectional body window. These
  // fragments contain display text only. Protocol operations always use
  // the original row, never a generated layout key or a partial answer.
  bodyChunks: ReadingRow[] = [];
  chunkWidth: number = 0;
  savedWindow: boolean = false;
  chunkBefore: number = -1;
  chunkFirst: boolean = false;
  chunkLast: boolean = false;
  chunkFailure: number = 0;
  chunkCursor(item: ReadingRow, forward: boolean): number {
    if (!this.bodyChunks.length || item.original !== this || (!this.chunkWidth && !this.savedWindow)) { return -1; }
    const edge = this.bodyChunks[forward ? this.bodyChunks.length - 1 : 0];
    if (item.bodyOffset !== edge.bodyOffset) { return -1; }
    if (forward) { return item.chunkLast && edge.bodyNext ? Number(edge.bodyNext) : -1; }
    if (this.savedWindow) { return item.chunkFirst ? edge.chunkBefore : -1; }
    return item.chunkFirst && edge.bodyOffset >= this.chunkWidth ? edge.bodyOffset - this.chunkWidth : -1;
  }
  acceptChunk(part: ReadingRow, offset: number, forward: boolean): boolean {
    const end = offset + part.points();
    if (offset < 0 || part.bodyOffset !== offset || part.version !== this.version || part.key !== this.key ||
        !part.text || part.points() < 1 || (!offset && !part.text.startsWith(this.text))) { return false; }
    if (this.savedWindow) {
      if ((offset && (part.chunkBefore < 0 || part.chunkBefore >= offset)) ||
          (part.bodyNext && Number(part.bodyNext) !== end && Number(part.bodyNext) !== offset + part.text.length)) { return false; }
    } else if (!this.chunkWidth || offset % this.chunkWidth || part.bodyLength !== this.bodyLength ||
        end !== Math.min(this.bodyLength, offset + this.chunkWidth) ||
        part.bodyNext !== (end === this.bodyLength ? '' : String(end))) { return false; }
    if (this.bodyChunks.length) {
      const edge = this.bodyChunks[forward ? this.bodyChunks.length - 1 : 0];
      if (forward ? String(offset) !== edge.bodyNext : part.bodyNext !== String(edge.bodyOffset)) { return false; }
    }
    if (forward) {
      this.bodyChunks.push(part);
      if (this.bodyChunks.length > 3) { this.bodyChunks.shift(); }
    } else {
      this.bodyChunks.unshift(part);
      if (this.bodyChunks.length > 3) { this.bodyChunks.pop(); }
    }
    return true;
  }
  private chunkRows(): ReadingRow[] {
    const result: ReadingRow[] = [];
    for (const part of this.bodyChunks) {
      const text = part.text;
      for (let start = 0; start < text.length;) {
        let end = Math.min(start + 4096, text.length);
        if (end < text.length) {
          const paragraph = text.lastIndexOf('\n\n', end - 2);
          if (paragraph > start + 2048) { end = paragraph + 2; }
          if (text.charCodeAt(end - 1) >= 0xd800 && text.charCodeAt(end - 1) <= 0xdbff) { end--; }
        }
        const key = part.bodyOffset || start ? JSON.stringify(['reading-body', this.key, part.bodyOffset, start]) : this.key;
        const view = new ReadingRow({ 'key': key, 'role': this.role, 'turnId': this.turn, 'version': this.version,
          'text': text.slice(start, end), 'phase': this.phase, 'turnStatus': this.turnStatus,
          'order': this.order, 'truncated': true } as ArchiveObject);
        view.original = this; view.prefixContinues = true; view.bodyOffset = part.bodyOffset;
        view.chunkFirst = start === 0; view.chunkLast = end === text.length;
        // Attachments belong to the original result, after its last text.
        if (view.chunkLast && !part.bodyNext) {
          view.attachments = this.attachments; view.attachmentRefs = this.attachmentRefs;
        }
        result.push(view); start = end;
      }
    }
    return result;
  }
  // Only split a verified contiguous prefix at complete blank lines.
  // A fragment is never parsed as Markdown or used as a protocol key.
  private prefixParts(): ReadingRow[] {
    const rows: ReadingRow[] = [];
    let start = 0;
    while (start < this.text.length) {
      let end = this.text.length;
      if (start + 4096 < end) {
        const at = this.text.slice(start + 2048, start + 8192).search(/\n\r?\n/);
        if (at >= 0) {
          const line = start + 2048 + at;
          end = line + (this.text[line + 1] === '\r' ? 3 : 2);
        }
      }
      if (!start && end === this.text.length) { return [this]; }
      const key = start ? JSON.stringify(['reading-prefix', this.key, start]) : this.key;
      const part = new ReadingRow({ 'key': key, 'role': 'assistant', 'version': this.version,
        'text': this.text, 'turnId': this.turn, 'phase': this.phase, 'turnStatus': this.turnStatus,
        'order': this.order, 'truncated': true } as ArchiveObject);
      part.original = this; part.prefixStart = start; part.prefixContinues = end < this.text.length;
      part.range = [new ReadingBlock('literal', this.text.slice(start, end))];
      rows.push(part);
      start = end;
    }
    return rows;
  }
  readingParts(preview: boolean): ReadingRow[] {
    if (!preview && this.bodyChunks.length) { return this.chunkRows(); }
    if (!preview && this.truncated && this.resumeOffset > 0 && this.text.length >= 8192 &&
        this.role === 'assistant' && this.phase === 'final_answer' && !this.original && !this.response &&
        !this.turnError && !this.files.length && !this.attachments.length && !this.attachmentRefs.length) {
      return this.prefixParts();
    }
    if (this.role !== 'assistant' || this.truncated || this.response || this.turnError || this.original ||
        this.files.length || this.attachments.length || this.attachmentRefs.length ||
        (!preview && (!this.completed || this.phase !== 'final_answer')) ||
        this.text.length < 512) { return [this]; }
    let at = -1;
    for (let line = 0; line < 32; line++) {
      at = this.text.indexOf('\n', at + 1);
      if (at < 0) { return [this]; }
    }
    const blocks = this.presentation();
    if (blocks.length <= 32) { return [this]; }
    const parts: ReadingRow[] = [];
    for (let start = 0; start < blocks.length; start += 16) {
      const key = start ? JSON.stringify(['reading-block', this.key, start]) : this.key;
      const part = new ReadingRow({ 'key': key, 'role': 'assistant', 'version': this.version,
        'text': this.text, 'turnId': this.turn, 'phase': this.phase, 'turnStatus': this.turnStatus,
        'order': this.order } as ArchiveObject);
      part.original = this;
      part.range = blocks.slice(start, start + 16);
      if (start + 16 >= blocks.length) {
        part.answer = this.answer; part.previewActions = this.previewActions;
      }
      parts.push(part);
    }
    return parts;
  }
  private markup: ReadingMarkup | null = null;
  // Only a complete, contiguous body may enable Markdown, copy and quote.
  private countedText: string = '';
  private countedPoints: number = 0;
  points(): number {
    if (this.countedText !== this.text) {
      this.countedText = this.text;
      this.countedPoints = readingPoints(this.text);
    }
    return this.countedPoints;
  }
  // Share a completed parse, never an attachment or an authorization.
  // The current index must account for the entire original body identity.
  reuseBody(old: ReadingRow): void {
    if (old.truncated || old.key !== this.key || old.version !== this.version || old.turn !== this.turn ||
        old.kind !== this.kind || old.role !== this.role || old.phase !== this.phase || old.response !== this.response) { return; }
    if (this.truncated) { this.finishBody(old.text); }
    if (this.role === 'assistant' && !this.truncated && !this.response && this.completed && old.completed &&
        old.text === this.text && !old.pendingMarkup && old.markup) { this.markup = old.markup; }
  }
  finishBody(text: string): void {
    if (!this.truncated || !text || !text.startsWith(this.text)) { return; }
    this.text = text; this.truncated = false; this.markup = null; this.resumeOffset = 0;
    if (this.response) {
      const lines = text.split('\n');
      if (lines.length === 2 && lines[0].trim() && lines[1].trim()) {
        this.responseQuestion = lines[0]; this.responseAnswer = lines[1];
      }
    }
  }
  // Older desktop histories store the transport envelope as ordinary text.
  // Keep the original text and version for search, copy and action checks.
  private proseText(): string {
    if (!this.text.startsWith('<proposed_plan>')) { return this.text; }
    const wrapped = /^<proposed_plan>\r?\n([\s\S]+?)\r?\n<\/proposed_plan>\s*$/.exec(this.text);
    return wrapped && wrapped[1].trim() && !wrapped[1].includes('</proposed_plan>') ? wrapped[1] : this.text;
  }
  editedPlan(): string {
    if (this.role !== 'user' || this.truncated || this.response) { return ''; }
    const match = /^(?:PLEASE IMPLEMENT THIS PLAN:|Implement the following plan:)\r?\n+([\s\S]+)$/.exec(this.text);
    return match && match[1].trim() ? match[1] : '';
  }
  presentation(): ReadingBlock[] {
    if (this.range) { return this.range; }
    const role = this.bodyRole || this.role;
    const plan = this.editedPlan();
    if (plan) { return readingBlocks(plan); }
    if (role === 'user' && !this.truncated && !this.bodyOffset && !this.text.includes('~~~')) {
      return [new ReadingBlock('user', this.text)];
    }
    if (role !== 'assistant' || this.truncated || this.bodyOffset > 0) { return [new ReadingBlock('literal', this.text)]; }
    if (!this.markup || this.pendingMarkup) {
      this.markup = this.markup || new ReadingMarkup();
      this.markup.update(this.proseText(), this.completed);
      this.pendingMarkup = false;
    }
    return this.markup.blocks;
  }
  inheritMarkup(previous: ReadingRow): void {
    if (!previous.markup || this.role !== 'assistant' || previous.completed || this.truncated ||
        this.key !== previous.key || this.turn !== previous.turn || this.phase !== previous.phase) { return; }
    this.markup = previous.markup;
    previous.markup = null;
    this.markup.update(this.proseText(), this.completed);
  }
  constructor(record: ArchiveObject, type: string = '', bodyRole: string = '', bodyKind: string = '') {
    this.key = field(record, 'key') || field(record, 'id');
    this.version = field(record, 'version');
    this.role = type || field(record, 'role');
    this.response = record['interaction'] === 'response';
    this.promptQuestion = record['interaction'] === 'question';
    this.turn = this.response ? '' : field(record, 'turnId');
    this.responseTurn = this.response ? field(record, 'turnId') : '';
    const start = record['turnStartedAt'], end = record['turnCompletedAt'];
    this.turnStartedAt = turnInstant(start);
    this.turnCompletedAt = turnInstant(end);
    this.turnClock = clockOf(start, this.turnStartedAt) | clockOf(end, this.turnCompletedAt);
    this.toolName = field(record, 'toolName');
    this.netChanges = (record['fileSummary'] as ArchiveObject)?.['basis'] === 'net';
    this.activityType = field(record, 'activityType');
    const actions = record['commandActions'] as ArchiveObject[];
    if (Array.isArray(actions) && actions.length <= 128) {
      this.commandActions = actions.map((action: ArchiveObject) => action ? field(action, 'type') : '');
    }
    this.turnStatus = field(record, 'turnStatus');
    this.turnError = !!record['turnError'] || this.role === 'error';
    this.originalQuestion = this.role === 'user' && !this.response && this.turn !== 'history' &&
      (record['originalQuestion'] === undefined || record['originalQuestion'] === true);
    this.completionKnown = record['turnCompletionKnown'] !== false;
    this.completed = this.turnStatus === 'completed' && this.completionKnown &&
      !this.turnError && record['kind'] !== 'plan';
    // Some providers omit phase. Only a completed, gateway-confirmed reply
    // can use the legacy signal. A display title is never answer text.
    this.phase = field(record, 'phase');
    if (this.role === 'assistant') {
      if (!field(record, 'text').trim()) { this.phase = ''; }
      else if ((record['phase'] === undefined || record['phase'] === null) && this.completed && record['forkable'] === true) {
        this.phase = 'final_answer';
      }
    }
    this.bodyRole = bodyRole;
    this.kind = bodyKind || field(record, 'kind');
    this.command = this.kind === 'commandExecution';
    this.status = field(record, 'status');
    this.alert = field(record, 'processAlert');
    this.stepsOnly = this.role === 'process' && record['stepsOnly'] === true;
    const plan = record['planRevision'];
    if (this.stepsOnly && typeof plan === 'string' && (!plan || /^[a-f0-9]{24}$/.test(plan))) {
      this.planRevision = plan;
    }
    const count = record['processCount'] as number;
    this.count = Number.isSafeInteger(count) && count > 0 ? count : 0;
    const stats = record['processStats'] as ArchiveObject;
    if (this.stepsOnly && stats && typeof stats === 'object') {
      const commands = Number(stats['commands'] || 0), searches = Number(stats['searches'] || 0);
      const pages = Number(stats['pages'] || 0), images = Number(stats['images'] || 0);
      const files = Number(stats['files'] || 0), running = Number(stats['running'] || 0);
      if ([commands, searches, pages, images, files, running].every((n: number) => Number.isSafeInteger(n) && n >= 0) &&
          commands + searches + pages + images + running <= this.count && files <= 512 * this.count) {
        this.activityLabel = activityCounts(files, commands, running > 0, searches, pages, images).join('，');
      }
    }
    const reasoning = record['reasoningCount'] as number;
    this.reasoningCount = this.count && Number.isSafeInteger(reasoning) && reasoning >= 0 && reasoning <= this.count ? reasoning : -1;
    this.synced = Number(record['syncedAt'] || 0);
    if (this.role === 'user' || this.role === 'assistant') {
      this.messageTime = readingClock(record['timestamp']);
    }
    this.order = Number(record['order'] || 0);
    const summary = !type ? eventSummary(record) : '';
    if (summary) { this.role = 'event'; }
    if (!type && record['agentEvent']) {
      this.agentSignals = agentSignals(record);
      this.noticeOnly = pureAgentNotice(record, this.agentSignals);
    }
    this.changes = recordedChanges(record, summary);
    this.text = summary || field(record, 'text') || field(record, 'title');
    if (summary && record['agentEvent'] && field(record, 'text').trim()) {
      // An event with real content is still a readable activity.
      this.role = 'activity'; this.text = field(record, 'text');
    }
    this.truncated = record['truncated'] === true;
    // The existing gateway formats a single response as question LF answer.
    // Preserve ambiguous multiline records, partial pages and old text as-is.
    if (this.response && !this.truncated && !record['offset'] && !record['next']) {
      const lines = this.text.split('\n');
      if (lines.length === 2 && lines[0].trim() && lines[1].trim()) {
        this.responseQuestion = lines[0]; this.responseAnswer = lines[1];
      }
    }
    const length = record['activityInputLength'] as number, offset = record['activityOutputOffset'] as number;
    if ((this.role === 'activity' || this.role === 'body') && Number.isSafeInteger(length) && length >= 0 &&
        Number.isSafeInteger(offset) && (offset === length || offset === length + 2)) {
      this.inputLength = length; this.outputOffset = offset;
    }
    if (!this.truncated && !record['offset'] && !record['next'] && this.inputLength >= 0 &&
        typeof record['text'] === 'string') {
      // Wire offsets count code points, not UTF-16 code units.
      const text = record['text'] as string;
      const inputEnd = readingBoundary(text, length), outputStart = readingBoundary(text, offset);
      if (offset <= readingPoints(text) && (offset === length || text.slice(inputEnd, outputStart) === '\n\n')) {
        this.input = text.slice(0, inputEnd);
        this.output = text.slice(outputStart);
        this.split = !!(this.input || this.output);
      }
    }
    if (Array.isArray(record['attachments'])) {
      for (const item of record['attachments'] as ArchiveObject[]) {
        if (item) {
          this.attachments.push(field(item, 'offlineName') || field(item, 'name') || field(item, 'filename') || '附件');
          if (item['onlineLabel'] === true) {
            this.attachmentRefs.push({ 'onlineLabel': true, 'session': field(item, 'session'), 'uploadId': field(item, 'uploadId'),
              'desktopId': field(item, 'desktopId') } as ArchiveObject);
            continue;
          }
          const version = field(item, 'offlineVersion');
          const alias = field(item, 'uploadId') || field(item, 'desktopId') || field(item, 'path');
          this.attachmentRefs.push(/^[a-f0-9]{64}$/.test(version) ? { 'version': version } as ArchiveObject :
            { 'attachmentKey': alias } as ArchiveObject);
        }
      }
    }
  }
}

// Only disclosure choices survive lazy row eviction. Text and access
// proofs stay with the visible component, never in this map.
export class ProcessChoices {
  private choices: Map<string, boolean> = new Map();
  private requests: Map<string, number> = new Map();
  // Throttle rapid replacement of a visible process row across LazyForEach
  // component lifetimes. Never retain output or delay a manual disclosure.
  delay(session: string, row: ReadingRow, now: number): number {
    const last = this.requests.get(this.key(session, true, row));
    return last === undefined || now < last ? 0 : Math.max(0, 600 - (now - last));
  }
  started(session: string, row: ReadingRow, now: number): void {
    const key = this.key(session, true, row);
    this.requests.delete(key); this.requests.set(key, now);
    if (this.requests.size > 128) { this.requests.delete(Array.from(this.requests.keys())[0]); }
  }
  private key(session: string, online: boolean, row: ReadingRow): string {
    return JSON.stringify([session, online, row.turn, row.key]);
  }
  expanded(session: string, online: boolean, row: ReadingRow, mode: string = 'auto'): boolean {
    const saved = this.choices.get(this.key(session, online, row));
    if (saved !== undefined) { return saved; }
    // A newer question supersedes the inline preview, never the alert label
    // or the live approval panel. This says nothing about task completion.
    if (row.laterQuestion) { return false; }
    return (!!row.alert && !row.completed) || mode === 'open' ||
      (mode !== 'closed' && !row.ended && !row.completed);
  }
  choose(session: string, online: boolean, row: ReadingRow, open: boolean): void {
    this.save(this.key(session, online, row), open);
  }
  turnExpanded(session: string, online: boolean, row: ReadingRow): boolean {
    return this.choices.get(JSON.stringify(['turn', session, online, row.turn, row.key])) === true;
  }
  chooseTurn(session: string, online: boolean, row: ReadingRow, open: boolean): void {
    if (row.role === 'turnSummary' && row.turn && row.key) {
      this.save(JSON.stringify(['turn', session, online, row.turn, row.key]), open);
    }
  }
  private parts: Map<string, boolean> = new Map();
  part(session: string, online: boolean, row: ReadingRow, part: string): boolean | undefined {
    if (!session || !row.key) { return undefined; }
    return this.parts.get(this.key(session, online, row) + part);
  }
  choosePart(session: string, online: boolean, row: ReadingRow, part: string, open: boolean): void {
    if (!session || !row.key) { return; }
    const key = this.key(session, online, row) + part;
    this.parts.delete(key); this.parts.set(key, open);
    if (this.parts.size > 256) { this.parts.delete(Array.from(this.parts.keys())[0]); }
  }
  private save(key: string, open: boolean): void {
    this.choices.delete(key);
    this.choices.set(key, open);
    if (this.choices.size > 128) { this.choices.delete(Array.from(this.choices.keys())[0]); }
  }
}

function unsafeStep(row: ReadingRow): boolean {
  return row.turnError || !!row.alert || row.role === 'error' ||
    ['pendingApproval', 'waitingForApproval', 'failed', 'error', 'errored', 'interrupted', 'cancelled'].includes(row.status);
}

export class ProcessStepGroup {
  key: string;
  category: string;
  rows: ReadingRow[];
  constructor(row: ReadingRow, category: string) {
    this.key = row.key; this.category = category; this.rows = [row];
  }
  title(live: boolean = false): string {
    const last = this.rows[this.rows.length - 1];
    if (this.category === 'pause') { return '思考与等待'; }
    if (this.category === 'lookup') {
      let reads = 0, lists = 0, searches = 0, pages = 0;
      for (const row of this.rows) {
        if (row.kind === 'webSearch' || row.activityType === 'web-search' || row.activityType === 'web-read') {
          if (row.activityType === 'web-read') { pages++; } else { searches++; }
        } else {
          for (const type of row.commandActions) {
            if (type === 'read') { reads++; } else if (type === 'search') { searches++; } else { lists++; }
          }
        }
      }
      const details: string[] = [];
      if (reads) { details.push('读取文件 ' + reads + ' 次'); }
      if (lists) { details.push('浏览目录 ' + lists + ' 次'); }
      if (searches) { details.push('搜索 ' + searches + ' 次'); }
      if (pages) { details.push('查看网页 ' + pages + ' 次'); }
      return details.join('，');
    }
    if (this.category === 'reasoning') { return '思考摘要'; }
    if (this.category === 'sleep') { return '等待'; }
    if (this.category === 'tool') { return last.toolName || '工具调用'; }
    if (this.category === 'file') {
      return last.activityType === 'file-create' ? '创建文件' : last.activityType === 'file-delete' ? '删除文件' :
        last.activityType === 'file-move' ? '移动文件' : '编辑文件';
    }
    if (live && ['inProgress', 'running', 'started'].includes(last.status)) {
      // Only the current command may expose a one-line preview. Do not
      // substitute the elapsed time of the entire turn for a tool duration.
      const input = (last.input || last.text || '').split('\n')[0].trim();
      const preview = input.slice(0, readingBoundary(input, 128));
      return !preview || preview === '执行命令' ? '正在运行命令' :
        '正在运行 ' + preview + (preview.length < input.length ? '…' : '');
    }
    return this.rows.length > 1 ? '运行了 ' + this.rows.length + ' 条命令' : '运行了命令';
  }
}

export function visibleProcessSteps(rows: ReadingRow[]): ReadingRow[] {
  return rows.filter((row: ReadingRow) => !row.noticeOnly &&
    (!!row.text.trim() || row.attachments.length > 0 || !!row.changes?.length ||
    (row.bodyRole || row.role) === 'error' || !!row.alert ||
    ['failed', 'error', 'errored', 'pendingApproval', 'waitingForApproval'].includes(row.status)));
}

function activityCounts(files: number, commands: number, running: boolean, searches: number,
  pages: number, images: number): string[] {
  const labels: string[] = [];
  if (files) { labels.push('已编辑 ' + files + ' 个文件'); }
  if (commands) { labels.push('已运行 ' + commands + ' 条命令'); }
  if (running) { labels.push('正在运行命令'); }
  if (searches) { labels.push('已搜索网页 ' + searches + ' 次'); }
  if (pages) { labels.push('已浏览网页 ' + pages + ' 次'); }
  if (images) { labels.push('已查看 ' + images + ' 张图像'); }
  return labels;
}

export function processSummary(groups: ProcessStepGroup[], ended: boolean): string {
  let commands = 0, searches = 0, pages = 0, images = 0;
  let thinking = false, running = false, fileEvent = false;
  const paths = new Set<string>();
  const others: ProcessStepGroup[] = [];
  for (const group of groups) {
    for (const row of group.rows) {
      if (row.kind === 'reasoning' || row.role === 'reasoning') { thinking = true; }
      else if (row.activityType === 'web-read') { pages++; }
      else if (row.activityType === 'web-search' || row.kind === 'webSearch') { searches++; }
      else if (['ImageView', 'imageView'].includes(row.kind)) { images++; }
      else if (row.command) {
        if (!ended && ['inProgress', 'running', 'started'].includes(row.status)) { running = true; }
        else { commands++; }
      } else if (row.kind === 'fileChange' || row.kind === 'FileChange' || row.activityType.startsWith('file-')) {
        fileEvent = true;
        if (!row.status || ['completed', 'success', 'succeeded'].includes(row.status)) {
          for (const file of row.changes) { paths.add(file.path); }
        }
      } else { others.push(new ProcessStepGroup(row, group.category)); }
    }
  }
  const labels = activityCounts(paths.size, commands, running, searches, pages, images);
  if (fileEvent && !paths.size) { labels.unshift('文件变更'); }
  if (!labels.length && others.length) {
    labels.push(others.length === 1 && others[0].category ? others[0].title() : '执行了 ' + others.length + ' 项操作');
  }
  if (!labels.length && thinking) { labels.push('思考摘要'); }
  return labels.join('，') || (ended ? '执行记录' : '执行过程');
}

// Group only adjacent operations. Never infer a command's purpose by parsing
// shell text, or fold an error, request or user response into a successful run.
export function groupProcessSteps(rows: ReadingRow[]): ProcessStepGroup[] {
  const groups: ProcessStepGroup[] = [];
  for (const row of rows) {
    const actions = row.commandActions || [];
    const lookup = ['web-search', 'web-read'].includes(row.activityType) || row.kind === 'webSearch' ||
      (row.command && actions.length > 0 && actions.every((kind: string) =>
        ['read', 'search', 'listFiles', 'list_files'].includes(kind)));
    const category = unsafeStep(row) || row.response || row.attachments?.length || row.changes?.length ? '' :
      row.kind === 'reasoning' || row.role === 'reasoning' ? 'reasoning' : row.role !== 'activity' ? '' :
      lookup ? 'lookup' : row.command ? 'command' : row.kind === 'sleep' ? 'sleep' :
      row.kind === 'fileChange' || row.kind === 'FileChange' || row.activityType?.startsWith('file-') ? 'file' :
      row.toolName === 'update_plan' || row.kind === 'todo/write' || row.toolName === 'TodoWrite' ? '' :
      row.toolName || ['functionCallOutput', 'storedToolEvent', 'mcpToolCall', 'dynamicToolCall'].includes(row.kind) ? 'tool' : '';
    const previous = groups[groups.length - 1];
    if (previous && previous.rows[0].turn === row.turn && ['sleep', 'reasoning'].includes(category) &&
        ['sleep', 'reasoning', 'pause'].includes(previous.category)) {
      // One quiet line for a contiguous pause. Keep every ordered record
      // behind it, never grouping across prose, receipts, errors or turns.
      if (previous.category !== category) { previous.category = 'pause'; }
      previous.rows.push(row);
    } else if (['lookup', 'command'].includes(category) &&
        previous?.category === category && previous.rows[0].turn === row.turn) { previous.rows.push(row); }
    else { groups.push(new ProcessStepGroup(row, category)); }
  }
  return groups;
}

function elapsedTurn(question: ReadingRow, rows: ReadingRow[]): string {
  let start = question.turnStartedAt, end = question.turnCompletedAt, clock = question.turnClock;
  for (const row of rows) {
    clock |= row.turnClock;
    if (clock === invalidClock || (start && row.turnStartedAt && start !== row.turnStartedAt) ||
        (end && row.turnCompletedAt && end !== row.turnCompletedAt)) { return ''; }
    start = start || row.turnStartedAt; end = end || row.turnCompletedAt;
  }
  if (!start || !end || end < start) { return ''; }
  const seconds = Math.floor((end - start) / 1000);
  if (!seconds) { return '用时不到 1 秒'; }
  const hours = Math.floor(seconds / 3600), minutes = Math.floor(seconds / 60) % 60, rest = seconds % 60;
  return ('用时 ' + (hours ? hours + ' 小时 ' : '') + (minutes ? minutes + ' 分 ' : '') +
    (rest ? rest + ' 秒' : '')).trimEnd();
}

// A command can fail and be retried in a successful turn. Keep its error
// in the expanded record. A turn error or unresolved approval always wins.
function blocksDisclosure(row: ReadingRow): boolean {
  if (row.turnError || row.role === 'error' || (row.alert && !(row.role === 'process' && row.alert === 'failed'))) {
    return true;
  }
  return ['pendingApproval', 'waitingForApproval', 'interrupted', 'cancelled'].includes(row.status) ||
    (row.role !== 'activity' && ['failed', 'error', 'errored'].includes(row.status));
}

function readingTurn(row: ReadingRow): string {
  return row.role === 'user' && row.response ? row.responseTurn : row.turn;
}

// Project after A15 has resolved all pagination and answer boundaries. Only
// the work preceding the final continuous answer is eligible for disclosure.
export function foldReadingTurns(rows: ReadingRow[], choices: ProcessChoices, session: string,
  online: boolean, pending: boolean = false): ReadingRow[] {
  const result: ReadingRow[] = [];
  for (let i = 0; i < rows.length;) {
    const question = rows[i++];
    question.turnOpen = false; result.push(question);
    if (!question.originalQuestion || !question.turn || !session || question.turnStatus !== 'completed' ||
        (pending && question.turn === (rows[rows.length - 1].turn || rows[rows.length - 1].responseTurn))) { continue; }
    const start = i;
    while (i < rows.length && !rows[i].originalQuestion && readingTurn(rows[i]) === question.turn) { i++; }
    const work = rows.slice(start, i);
    for (const row of work) { row.turnOpen = false; }
    const last = work.findIndex((row: ReadingRow) => !!row.answer && row.role === 'assistant' && row.completed &&
      row.phase === 'final_answer' && !row.truncated);
    if (last < 0 || unsafeStep(question) || !question.completionKnown || !question.key ||
        (question.turnStatus && question.turnStatus !== 'completed') ||
        work.some((row: ReadingRow) => blocksDisclosure(row) || !row.completionKnown ||
          row.turnStatus !== 'completed' ||
          row.sections.some((part: ReadingRow) => blocksDisclosure(part) || part.inlineSteps.some(blocksDisclosure)))) {
      result.push(...work); continue;
    }
    let first = last;
    for (let n = last - 1; n >= 0; n--) {
      const prior = work[n];
      if (prior.role === 'event') { continue; }
      if (prior.role !== 'assistant' || prior.phase !== 'final_answer' || !prior.completed || prior.truncated) { break; }
      first = n;
    }
    const answer = first === last ? work[last].text : work.slice(first, last + 1)
      .filter((row: ReadingRow) => row.role === 'assistant').map((row: ReadingRow) => row.text).join('\n\n');
    if (answer !== work[last].answer) {
      result.push(...work); continue;
    }
    const collapsible = first > 0 && work.slice(0, first).some((row: ReadingRow) =>
      row.role === 'process' || row.response || row.kind === 'plan' ||
      row.kind === 'contextCompaction' || row.kind === 'imageGeneration');
    const elapsed = elapsedTurn(question, work);
    if (!collapsible && !elapsed) { result.push(...work); continue; }
    const summary = new ReadingRow({ 'key': 'turn-summary:' + question.key, 'turnId': question.turn,
      'text': elapsed || '思考与执行', 'turnStatus': 'completed' } as ArchiveObject, 'turnSummary');
    if (!collapsible) {
      summary.timingOnly = true; result.push(summary);
      result.push(...work); continue;
    }
    summary.turnOpen = choices.turnExpanded(session, online, summary);
    result.push(summary);
    for (let n = 0; n < first; n++) {
      const row = work[n];
      row.turnOpen = summary.turnOpen;
      if (summary.turnOpen || row.promptQuestion || row.questionMirror || row.changes.length ||
          (row.role === 'assistant' && row.phase === 'commentary') ||
          (row.role === 'user' && !row.response)) { result.push(row); }
    }
    result.push(...work.slice(first));
  }
  return result;
}

export class ReadingRoute {
  mode: string;
  session: string;
  key: string;
  version: string;
  cursor: string;
  wideChunk: boolean = false;
  inlineProcess: boolean = false;
  bridgeGap: boolean = false;
  rangeStart: string = '';
  rangeEnd: string = '';
  bodyKind: string = '';
  bodyRole: string = '';
  bodyStatus: string = '';
  bodyPhase: string = '';
  bodyResponse: boolean = false;
  bodyTurn: string = '';
  activity: boolean = false;
  inputLength: number = -1;
  outputOffset: number = -1;
  detail(row: ReadingRow): ReadingRoute {
    const next = new ReadingRoute(row.role === 'process' ? 'process' : 'body', this.session, row.key, row.version);
    next.bodyRole = row.role; next.bodyStatus = row.status; next.bodyPhase = row.phase; next.bodyResponse = row.response;
    next.bodyKind = row.kind; next.bodyTurn = row.turn; next.activity = row.role === 'activity';
    next.inputLength = row.inputLength; next.outputOffset = row.outputOffset;
    return next;
  }
  advance(cursor: string): ReadingRoute {
    const next = new ReadingRoute(this.mode, this.session, this.key, this.version, cursor);
    next.inlineProcess = this.inlineProcess;
    next.bodyRole = this.bodyRole; next.bodyStatus = this.bodyStatus; next.bodyPhase = this.bodyPhase; next.bodyResponse = this.bodyResponse;
    next.bodyKind = this.bodyKind; next.bodyTurn = this.bodyTurn; next.activity = this.activity;
    next.inputLength = this.inputLength; next.outputOffset = this.outputOffset;
    return next;
  }
  newer: string[] = [];
  anchor: number = 0;
  anchorKey: string = '';
  neighbor: string = '';
  offset: number = 0;
  remember(items: ReadingRow[], first: number, offset: number): void {
    if (first < 0 || first >= items.length || !Number.isFinite(offset)) { return; }
    this.anchor = first; this.anchorKey = items[first].key;
    this.neighbor = items[first + 1]?.key || items[first - 1]?.key || '';
    this.offset = Math.max(0, offset);
  }
  locate(items: ReadingRow[]): number {
    const found = items.findIndex((row: ReadingRow) => row.key === this.anchorKey);
    if (found >= 0) { return found; }
    const next = items.findIndex((row: ReadingRow) => row.key === this.neighbor);
    return next >= 0 ? next : Math.min(this.anchor, items.length - 1);
  }
  constructor(mode: string = 'list', session: string = '', key: string = '', version: string = '', cursor: string = '') {
    this.mode = mode; this.session = session; this.key = key; this.version = version; this.cursor = cursor;
  }
}

// The archive contains the original appearance object. Only project
// supported display fields. Never infer a launch mode or an online grant.
export class ReadingStyle {
  body: number;
  code: number;
  leading: number;
  percent: number;
  inputOpen: boolean;
  outputOpen: boolean;
  wrap: boolean;
  processDefault: string;
  static validSize(value: string): boolean {
    return typeof value === 'string' && /^(1[0-9]|2[0-9]|3[0-2])$/.test(value);
  }
  static archived(raw: ArchiveObject): Record<string, string> {
    const values: Record<string, string> = {};
    const local = raw['nativeDisplay'] as Record<string, string>;
    const size = raw['fontSize'];
    if (typeof size === 'number' && ReadingStyle.validSize(String(size))) { values['fontSize'] = String(size); }
    if (ReadingStyle.validSize(local?.['fontSize'])) { values['fontSize'] = local['fontSize']; }
    for (const key of ['wrapBlocks', 'expandActivities']) {
      if (local?.[key] === 'on' || local?.[key] === 'off') { values[key] = local[key]; }
    }
    for (const theme of [raw['theme'], local?.['theme']]) {
      if (typeof theme === 'string' && ['system', 'light', 'dark'].includes(theme)) { values['theme'] = theme; }
    }
    return values;
  }
  constructor(values: Record<string, string>, wide: boolean) {
    // Both live and archived conversations use the same app-owned typography and disclosure policy.
    this.body = ReadingStyle.validSize(values['fontSize']) ? Number(values['fontSize']) : 17;
    this.code = Math.max(10, Math.round(this.body * 14 / 17));
    this.leading = 1.65;
    this.percent = wide ? 36 : 24;
    this.inputOpen = false;
    this.outputOpen = false;
    this.wrap = values['wrapBlocks'] === 'on';
    this.processDefault = values['expandActivities'] === 'on' ? 'open' : 'auto';
  }
}

export class ReadingPage {
  // Online coverage only. Never restore this hint from a local archive.
  partialTurn: string = '';
  previewOwner: string = '';
  // Only a manual scroll during this launch crosses the preview / live boundary.
  display: Record<string, string> = {};
  anchor: string = '';
  cursor: string;
  session: string;
  title: string = '';
  synced: number = 0;
  rows: ReadingRow[] = [];
  next: string = '';
  gaps: boolean = false;
  // A directory may have a real conversation name while recent pages carry
  // the full prompt. Navigation must not depend on which messages are loaded.
  navigationTitle(fallback: string = '对话详情', directoryTitle: string = ''): string {
    const name = directoryTitle.trim();
    // An explicit list title is the user's navigation label, including
    // disambiguating suffixes. Only derive a phrase from raw prompt titles.
    if (name && name !== '未命名对话' && !/[\r\n]/.test(name) && !/^\/goal(?:\s|$)/i.test(name)) {
      return name;
    }
    const title = name && name !== '未命名对话' ? name : this.title.trim();
    const content = title.replace(/^\/goal(?:\\?[ \t]*\r?\n|[ \t])+/i, '').trim();
    const clean = content.replace(/\\[ \t]*\r?\n/g, '\n').replace(/^#{1,6}[ \t]+/, '').trim();
    if (!clean || /^\/[a-z0-9_-]+$/i.test(clean)) { return fallback; }
    if (clean.length <= 48 && !/[\r\n]/.test(clean)) { return clean; }
    const first = clean.split(/[\r\n。！？]|[.!?](?:\s|$)/, 1)[0].trim();
    // Long mobile prompts often have only commas before their first line
    // break. Keep a real phrase in the toolbar without exposing a pasted
    // unbroken token, command or a whole multi-line request as its title.
    const phrase = first.length <= 48 ? first : first.split(/[，、；：]|[,;:][ \t]/, 1)[0].trim();
    return phrase.length >= 2 && phrase.length <= 48 && !/^\/[a-z0-9_-]+$/i.test(phrase) ? phrase : fallback;
  }
  constructor(route: ReadingRoute, data: ArchiveObject) {
    this.cursor = route.cursor;
    this.session = route.session;
    this.title = field(data, 'title') || '本机记录';
    this.synced = Number(data['syncedAt'] || 0);
    this.gaps = data['gaps'] === true;
    if (route.mode === 'list') {
      this.rows = (data['sessions'] as ArchiveObject[]).map((item: ArchiveObject) => new ReadingRow(item, 'session'));
    } else if (route.mode === 'body') {
      if (data['key'] !== route.key || data['version'] !== route.version || data['offset'] !== Number(route.cursor) ||
        (data['next'] !== null && (!Number.isSafeInteger(data['next']) || Number(data['next']) <= Number(route.cursor)))) {
        throw new Error('正文版本已变化');
      }
      this.title = route.activity ? '执行内容' : '消息正文';
      if (typeof data['text'] !== 'string' || data['fileIndex'] !== undefined) { throw new Error('正文格式不符'); }
      if (route.activity && route.inputLength >= 0) {
        if (data['activityInputLength'] === undefined && data['activityOutputOffset'] === undefined) {
          data['activityInputLength'] = route.inputLength; data['activityOutputOffset'] = route.outputOffset;
        } else if (route.inputLength !== data['activityInputLength'] || route.outputOffset !== data['activityOutputOffset']) {
          throw new Error('执行内容已变化');
        }
      }
      const row = new ReadingRow(data, 'body', route.bodyRole, route.bodyKind);
      this.next = data['next'] === null ? '' : String(data['next']);
      row.bodyOffset = Number(route.cursor); row.bodyNext = this.next;
      const length = data['bodyLength'];
      if (length !== undefined) {
        if (typeof length !== 'number' || !Number.isSafeInteger(length) || length < 0) { throw new Error('正文长度无效'); }
        row.bodyLength = length;
      }
      row.kind = route.bodyKind; row.command = route.activity && row.kind === 'commandExecution';
      row.turn = route.bodyTurn; row.status = route.bodyStatus;
      row.phase = route.bodyPhase; row.response = route.bodyResponse;
      row.pagedActivity = route.activity && !!(row.bodyOffset || this.next);
      this.rows = [row];
    } else {
      if (data['id'] !== route.session) { throw new Error('会话已变化'); }
      this.rows = (data['rows'] as ArchiveObject[]).map((item: ArchiveObject) => new ReadingRow(item));
      if (route.mode === 'recent') {
        for (const turn of data['turns'] as ArchiveObject[]) {
          for (const group of turn['processes'] as ArchiveObject[]) {
            const item = new ReadingRow(group, 'process');
            item.turn = field(turn, 'id');
            // Offline turn status may come from a different row in a partial
            // page. It cannot certify this segment or grant whole-answer copy.
            if (turn['status'] === 'failed' || turn['error']) { item.alert = 'failed'; item.turnError = true; }
            this.rows.push(item);
          }
        }
        this.rows.sort((a: ReadingRow, b: ReadingRow) => a.order - b.order);
      } else { this.title = '执行详情'; }
      this.next = field(data, route.mode === 'recent' ? 'before' : 'next');
    }
  }
}

// The archive paginates backwards. Retain three adjacent pages and only
// opaque cursors for evicted newer pages. A different snapshot starts over.
export class ReadingWindow {
  private pages: ReadingPage[] = [];
  private newer: string[] = [];
  constructor(page: ReadingPage, route: ReadingRoute) {
    this.pages = [page]; this.newer = route.newer.slice();
  }
  // A short native tail can be padded with older turns, the carried
  // question and a cut tool group. Those rows do not prove that the
  // intervening live rows disappeared. Join only at an unchanged public
  // row followed by the same ordered suffix. Keep the actual proof intact.
  private activeBoundary(prior: ReadingWindow, tail: ReadingPage, known: Set<string>): number {
    const turn = tail.partialTurn;
    if (!turn) { return 0; }
    let start = tail.rows.findIndex((row: ReadingRow) => row.turn === turn);
    if (start < 0) { return 0; }
    const carried = tail.rows[start].originalQuestion ? tail.rows[start] : null;
    if (carried) { start++; }
    if (tail.rows[start]?.role === 'process') { start++; }
    if (!start) { return 0; }
    const first = tail.rows[start];
    if (!first || first.turn !== turn || first.role !== 'assistant' || first.phase !== 'commentary' ||
        !first.version || !first.text || first.truncated || first.turnError) { return 0; }
    const old: ReadingRow[] = [];
    for (const held of prior.pages) {
      if (held.gaps) { return 0; }
      for (const row of held.rows) { old.push(row); }
    }
    if (carried) {
      const input = old.find((row: ReadingRow) => row.turn === turn && row.originalQuestion);
      if (input && (input.key !== carried.key || input.version !== carried.version || input.text !== carried.text)) { return 0; }
    }
    const cut = old.findIndex((row: ReadingRow) => row.key === first.key);
    if (cut <= 0 || old[cut - 1].turn !== turn || old[cut].text !== first.text ||
        old[cut].version !== first.version || old[cut].truncated) { return 0; }
    // A partial flag by itself says nothing about what was lost. Never
    // mask a real edit in the earlier rows of an otherwise current page.
    let missing = false;
    for (let i = 0; i < cut; i++) {
      const row = old[i];
      if (known.has(row.key)) {
        const next = tail.rows.find((item: ReadingRow) => item.key === row.key);
        if (!next || next.turn !== row.turn || next.version !== row.version || next.text !== row.text ||
            next.turnStatus !== row.turnStatus || next.role !== row.role || next.kind !== row.kind) { return 0; }
      } else if (row.turn === turn && row.turnStatus === 'inProgress' && row.role === 'assistant' &&
          row.phase === 'commentary' && row.text && !row.turnError) { missing = true; }
    }
    if (!missing) { return 0; }
    for (let i = cut; i < old.length; i++) {
      const a = old[i], b = tail.rows[start + i - cut];
      if (!b || a.turn !== turn || b.turn !== turn || a.turnStatus !== 'inProgress' || b.turnStatus !== 'inProgress' ||
          a.key !== b.key || a.role !== b.role || a.phase !== b.phase || a.kind !== b.kind ||
          a.completionKnown !== b.completionKnown) { return 0; }
    }
    return start;
  }
  // The recent response is authoritative only from its real "before"
  // boundary. Context inserted before that key was removed by OnlineReader.
  // Share older rows only at a proved overlap, never by position or text.
  retainBefore(prior: ReadingWindow): number {
    const tail = this.pages[0];
    if (!tail.rows.length || tail.gaps || tail.cursor || !tail.next || tail.next !== tail.rows[0].key ||
        prior.hasNewer() || prior.pages[0].session !== tail.session) { return 0; }
    const known = new Set<string>(tail.rows.map((row: ReadingRow) => row.key));
    if (known.size !== tail.rows.length || known.has('')) { return 0; }
    const boundary = this.activeBoundary(prior, tail, known), first = tail.rows[boundary];
    for (let i = 0; i < boundary; i++) { known.delete(tail.rows[i].key); }
    const earlier: ReadingRow[] = [];
    for (const held of prior.pages) {
      if (held.gaps) { return 0; }
      for (const row of held.rows) {
        if (row.key === first.key) {
          if (!earlier.length || row.turn !== first.turn || row.role !== first.role ||
              row.kind !== first.kind || row.phase !== first.phase || row.version !== first.version) { return 0; }
          // A partial turn cannot acquire completion or folding evidence
          // from the previous snapshot across a changed turn boundary.
          const last = earlier[earlier.length - 1];
          if (last.turn === first.turn && (row.turnStatus !== first.turnStatus ||
              row.completionKnown !== first.completionKnown)) { return 0; }
          // At most two extra online pages, also bounded by the existing
          // plain-text reopen budget. Eviction retains an exclusive cursor.
          let start = earlier.length, units = 0;
          while (start && earlier.length - start < 80) {
            units += earlier[start - 1].text.length;
            if (units > 2097152) { break; }
            start--;
          }
          if (start === earlier.length) { return 0; }
          if (boundary) {
            const live = new ReadingPage(new ReadingRoute('recent', tail.session),
              { 'id': tail.session, 'rows': [], 'turns': [] } as ArchiveObject);
            live.rows = tail.rows.slice(boundary); live.next = first.key; live.synced = tail.synced;
            this.pages[0] = live;
          }
          const route = new ReadingRoute('recent', tail.session, '', '', first.key);
          const prefix = new ReadingPage(route, { 'id': tail.session, 'rows': [], 'turns': [] } as ArchiveObject);
          prefix.rows = earlier.slice(start); prefix.synced = tail.synced;
          prefix.next = start ? prefix.rows[0].key : prior.olderCursor();
          this.pages.unshift(prefix);
          return boundary;
        }
        if (!row.key || known.has(row.key)) { return 0; }
        known.add(row.key); earlier.push(row);
      }
    }
    return 0;
  }
  // Ask only for the visible anchor, bracketed by real neighbours. A
  // missing endpoint can never prove its own deletion.
  anchorProbe(item: ReadingRow): ReadingRoute | null {
    const rows: ReadingRow[] = [];
    for (const held of this.pages) {
      if (held.gaps) { return null; }
      for (const row of held.rows) { rows.push(row); }
    }
    const index = rows.findIndex((row: ReadingRow) => row.key === item.key && row.version === item.version);
    if (index < 0) { return null; }
    const probe = new ReadingRoute('recent', this.pages[0].session, item.key, item.version);
    probe.rangeStart = (rows[index - 1] || item).key; probe.rangeEnd = (rows[index + 1] || item).key;
    return probe;
  }
  repair(probe: ReadingRoute, replacement: ReadingRow | null): boolean {
    if (probe.session !== this.pages[0].session) { return false; }
    for (const page of this.pages) {
      const index = page.rows.findIndex((row: ReadingRow) => row.key === probe.key && row.version === probe.version);
      if (index < 0) { continue; }
      const old = page.rows[index];
      if (replacement) {
        if (replacement.key !== old.key || replacement.turn !== old.turn ||
            replacement.role !== old.role || replacement.version === old.version) { return false; }
        page.rows[index] = replacement;
      } else {
        // Do not invalidate an outstanding pagination boundary.
        if (page.next === old.key || page.rows.length === 1) { return false; }
        page.rows.splice(index, 1);
      }
      return true;
    }
    return false;
  }
  // A search result can reopen a verified page using cursors only. Never retain
  // an unbounded list of bodies or reuse a stale display offset as a cursor.
  searchCursors(): string[] {
    const path = this.newer.slice();
    for (let i = this.pages.length - 1; i >= 0; i--) { path.push(this.pages[i].cursor); }
    return path;
  }
  syncedAt(): number { return this.pages[0].synced; }
  // A held and a newly arrived window are separate until the newer cursor
  // chain proves the whole visible suffix. Never infer order from timestamps.
  disjoint(page: ReadingPage): boolean {
    if (this.hasNewer() || page.cursor || page.gaps || !page.next || page.next !== page.rows[0]?.key ||
        page.session !== this.pages[0].session) { return false; }
    const keys = new Set<string>(page.rows.map((row: ReadingRow) => row.key));
    if (keys.has('') || keys.size !== page.rows.length) { return false; }
    for (const held of this.pages) {
      if (held.gaps || !held.rows.length || held.rows.some((row: ReadingRow) => !row.key || keys.has(row.key))) { return false; }
    }
    return true;
  }
  coversFrom(prior: ReadingWindow, key: string, version: string): boolean {
    if (!key || !version || prior.pages[0].session !== this.pages[0].session) { return false; }
    const rows: ReadingRow[] = [];
    for (const page of this.pages) {
      if (page.gaps) { return false; }
      rows.push(...page.rows);
    }
    let at = rows.findIndex((row: ReadingRow) => row.key === key && row.version === version);
    if (at < 0) { return false; }
    let found = false;
    for (const page of prior.pages) {
      if (page.gaps) { return false; }
      for (const held of page.rows) {
        if (!found && held.key !== key) { continue; }
        found = true;
        const next = rows[at++];
        if (!next || !held.version || held.key !== next.key || held.version !== next.version || held.role !== next.role ||
            held.kind !== next.kind || held.turn !== next.turn || held.phase !== next.phase ||
            held.response !== next.response || held.responseTurn !== next.responseTurn) { return false; }
      }
    }
    return found;
  }
  olderCursor(): string { return this.pages[0].next; }
  hasNewer(): boolean { return this.newer.length > 0; }
  newerCursor(): string { return this.newer[this.newer.length - 1] || ''; }
  bookmark(route: ReadingRoute, key: string = route.anchorKey): void {
    const newer = this.newer.slice();
    for (let i = this.pages.length - 1; i >= 0; i--) {
      const page = this.pages[i];
      if (page.rows.some((row: ReadingRow) => row.key === key)) {
        route.cursor = page.cursor; route.newer = newer; return;
      }
      newer.push(page.cursor);
    }
  }
  extend(page: ReadingPage, older: boolean): void {
    if (!page.rows.length || page.session !== this.pages[0].session || page.synced !== this.pages[0].synced ||
        (older ? !this.olderCursor() || page.cursor !== this.olderCursor() :
          !this.hasNewer() || page.cursor !== this.newerCursor() || page.next !== this.pages[this.pages.length - 1].cursor)) {
      throw new Error('分页已变化');
    }
    const keys = new Set<string>();
    for (const held of this.pages) { for (const item of held.rows) { keys.add(item.key); } }
    for (const row of page.rows) {
      if (!row.key || keys.has(row.key)) { throw new Error('记录顺序已变化'); }
      keys.add(row.key);
    }
    if (older) {
      this.pages.unshift(page);
      if (this.pages.length > 3) { this.newer.push(this.pages.pop()!.cursor); }
    } else {
      this.newer.pop(); this.pages.push(page);
      if (this.pages.length > 3) { this.pages.shift(); }
    }
  }
  rows(): ReadingRow[] {
    const rows: ReadingRow[] = [];
    for (const page of this.pages) {
      for (const row of page.rows) {
        // A legacy prompt can share its identity with a live request. Keep
        // its explanatory text and options, never its final-answer actions.
        if (row.questionMirror) {
          if (!row.text.trim()) { continue; }
          row.promptQuestion = true; row.phase = '';
        }
        rows.push(row);
      }
    }
    // Do not infer a complete answer across a gap or an unseen turn edge.
    const prose = new Set<string>();
    let nextQuestion = '';
    for (let i = rows.length - 1; i >= 0; i--) {
      const row = rows[i];
      row.answer = '';
      // Visible prose ends the preceding disclosure even when the gateway
      // paginates its body. That partial text cannot grant whole-answer copy.
      if (row.originalQuestion && row.turn) { nextQuestion = row.turn; }
      if (row.role === 'process') {
        row.ended = row.completed || (!!row.turn && prose.has(row.turn));
        row.laterQuestion = !!row.turn && !!nextQuestion && nextQuestion !== row.turn;
      }
      if (row.role === 'assistant' && row.turn && row.text.trim() &&
          !['loading', 'placeholder', 'contextCompaction', 'plan'].includes(row.kind)) { prose.add(row.turn); }
    }
    if (this.pages.some((page: ReadingPage) => page.gaps)) { return rows; }
    let parts: string[] = [], turn = '', complete = false;
    for (let i = 0; i < rows.length; i++) {
      const row = rows[i];
      if (row.role === 'user') {
        // A same-turn follow-up or receipt can separate progress from the
        // result, but cannot establish a missing original question.
        if (row.originalQuestion) { turn = row.turn; complete = !!turn; }
        else if (readingTurn(row) !== turn || row.truncated || !row.completed) { turn = ''; complete = false; }
        parts = [];
      }
      // A process can separate commentary from an answer, but cannot
      // repair missing question evidence or a contradictory turn state.
      if (!turn || readingTurn(row) !== turn || row.turnError || !row.completionKnown ||
          (row.turnStatus && row.turnStatus !== 'completed')) {
        turn = ''; complete = false; continue;
      }
      if (row.role === 'user' || (row.role === 'event' && row.completed)) { continue; }
      if (row.role === 'process' || row.promptQuestion || row.questionMirror) { parts = []; complete = true; continue; }
      // A completed commentary prefix may lead straight into the answer.
      // Commentary inserted between final fragments is ambiguous, so the
      // previous fragments still suppress the whole-turn action.
      if (row.role === 'assistant' && row.phase === 'commentary' && row.completed &&
          !row.truncated && !parts.length) { continue; }
      // A standalone plan or generated picture ends the preceding prose.
      // Only the continuous final answer after it can own the actions.
      if (row.turnStatus === 'completed' && !row.truncated &&
          ((row.role === 'assistant' && row.kind === 'plan') ||
           (row.role === 'activity' && row.kind === 'imageGeneration' && row.attachments.length > 0))) {
        parts = []; complete = true; continue;
      }
      if (row.role !== 'assistant' || row.truncated || !row.completed || row.phase !== 'final_answer' ||
          ['loading', 'placeholder', 'contextCompaction'].includes(row.kind) || !row.text.trim()) {
        complete = false; continue;
      }
      parts.push(row.text);
      let following = i + 1;
      while (following < rows.length && rows[following].role === 'event' && rows[following].turn === turn &&
          rows[following].completed) { following++; }
      const end = following === rows.length ? !this.hasNewer() :
        rows[following].originalQuestion && !!rows[following].turn && rows[following].turn !== turn;
      if (complete && end) { row.answer = parts.join('\n\n'); }
    }
    return rows;
  }
}

// Read transport chunks behind a single message. Offline rows can use
// UTF-16 offsets. The live gateway always counts Unicode code points.
export async function completeReadingBody(row: ReadingRow, session: string, online: boolean,
  read: (route: ReadingRoute, expected: number) => Promise<ReadingPage | null>, latest: boolean = false): Promise<void> {
  if (!row.truncated || !row.key || !row.version || !['user', 'assistant', 'error'].includes(row.role)) { return; }
  const route = new ReadingRoute('recent', session).detail(row);
  const start = online ? row.resumeOffset : 0;
  const parts: string[] = start ? [row.text] : [];
  let cursor = start ? String(start) : '', points = start, units = start ? row.text.length : 0;
  let byPoints = true, byUnits = !online, expected = row.bodyLength;
  while (true) {
    const page = await read(route.advance(cursor), expected);
    if (!page) {
      if (online && points > start) {
        const prefix = parts.join('');
        if (prefix.startsWith(row.text)) {
          row.text = prefix; row.resumeOffset = points; row.bodyLength = expected;
        }
      }
      return;
    }
    if (page.session !== session || page.cursor !== cursor || page.rows.length !== 1) { return; }
    const part = page.rows[0], text = part.text;
    if (part.key !== row.key || part.version !== row.version || part.bodyOffset !== Number(cursor) ||
        part.truncated || part.bodyNext !== page.next || !text || text.length > (online ? 131072 : 65536)) { return; }
    const count = part.points();
    if (count < 0) { return; }
    if (online && expected >= 0 && part.bodyLength !== expected) { return; }
    expected = part.bodyLength;
    parts.push(text); points += count; units += text.length;
    if (online && expected >= 0 && (page.next ? points >= expected : points !== expected)) { return; }
    if (!page.next) { row.finishBody(parts.join('')); return; }
    if (online && row.role === 'assistant' && !row.response && row.phase === 'final_answer' &&
        !cursor && expected > 1048576 && (count === 16000 || count === 65536) && Number(page.next) === count) {
      row.bodyLength = expected; row.chunkWidth = count;
      if (!text.startsWith(row.text)) { return; }
      if (latest) {
        const finalOffset = Math.floor((expected - 1) / count) * count;
        const finalPage = await read(route.advance(String(finalOffset)), expected);
        if (finalPage && finalPage.session === session && finalPage.rows.length === 1 &&
            finalPage.cursor === String(finalOffset) && row.acceptChunk(finalPage.rows[0], finalOffset, true)) { return; }
      }
      row.acceptChunk(part, 0, true);
      return;
    }
    byPoints = byPoints && page.next === String(points);
    byUnits = byUnits && page.next === String(units);
    if (!byPoints && !byUnits) { return; }
    cursor = page.next;
  }
}

export class ArchiveReader {
  private generation: number = 0;
  private archive: OfflineArchive;
  private account: ArchiveAccount;
  constructor(archive: OfflineArchive, account: ArchiveAccount) {
    this.archive = archive; this.account = account;
  }
  cancel(): void { this.generation++; }
  async savedChunk(route: ReadingRoute): Promise<ReadingPage | null> {
    const ticket = this.generation;
    const part = await this.archive.serial(async (): Promise<ArchiveObject | null> => {
      if (ticket !== this.generation) { return null; }
      const current = await this.archive.current(this.account, false);
      if (current.revision !== this.account.revision || current.status !== this.account.status) {
        throw new Error('本机记录已变化');
      }
      return this.archive.savedChunk(current, route.session, route.key, route.version, Number(route.cursor));
    }) as ArchiveObject | null;
    if (!part || ticket !== this.generation) { return null; }
    const page = new ReadingPage(route, part);
    page.rows[0].chunkBefore = Number(part['prior']);
    return page;
  }
  async read(route: ReadingRoute): Promise<ReadingPage | null> {
    const ticket = ++this.generation;
    const result = await this.archive.serial(async () => {
      if (ticket !== this.generation) { return null; }
      const current = await this.archive.current(this.account, false);
      if (current.revision !== this.account.revision || current.status !== this.account.status) {
        throw new Error('本机记录已变化');
      }
      if (route.mode === 'list') { return this.archive.list(current); }
      return this.archive.page(current, route.session, {
        'mode': route.mode, 'key': route.key, 'version': route.version, 'offset': route.mode === 'body' ? Number(route.cursor) : 0,
        'before': route.cursor, 'after': route.cursor
      });
    }) as ArchiveObject | null;
    if (ticket !== this.generation) { return null; }
    if (!result) { throw new Error('此部分未保存在本机'); }
    const page = new ReadingPage(route, result);
    if (route.mode === 'recent' || route.mode === 'process') {
      for (const row of page.rows) {
        if (ticket !== this.generation) { return null; }
        if (route.mode === 'recent' && row.truncated && !row.response && row.role === 'assistant' && row.phase === 'final_answer') {
          const first = await this.savedChunk(route.detail(row));
          if (ticket !== this.generation) { return null; }
          if (first) {
            row.savedWindow = true;
            if (!row.acceptChunk(first.rows[0], 0, true)) { throw new Error('正文与本机记录不符'); }
            continue;
          }
        }
        await completeReadingBody(row, route.session, false, async (part: ReadingRoute): Promise<ReadingPage | null> => {
          const data = await this.archive.serial(async (): Promise<ArchiveObject | null> => {
            if (ticket !== this.generation) { return null; }
            const current = await this.archive.current(this.account, false);
            if (current.revision !== this.account.revision || current.status !== this.account.status) {
              throw new Error('本机记录已变化');
            }
            return this.archive.body(current, route.session, { 'key': row.key, 'version': row.version,
              'offset': Number(part.cursor) });
          }) as ArchiveObject | null;
          if (ticket !== this.generation || !data) { return null; }
          try { return new ReadingPage(part, data); }
          catch { return null; }
        });
      }
    }
    return ticket === this.generation ? page : null;
  }
}
