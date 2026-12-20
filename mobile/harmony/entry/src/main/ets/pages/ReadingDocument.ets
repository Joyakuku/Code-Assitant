import { ReadingBlock, ReadingRow, ReadingSpan, readingBlocks, readingLine } from '../services/ArchiveReader';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
import { ProjectRequest, ProjectView } from '../services/ProjectTools';
import { PicturePreview } from '../services/PicturePreview';
import { image } from '@kit.ImageKit';
import { ActionButton } from './ActionButton';
import { ReadingMessage } from './ReadingMessage';
import { ReadingPreview } from './ReadingPreview';
import { ReadingPicture } from './ReadingPicture';
import { reducedMotion } from './MessageArrival';
import { TypeScale, PageMetrics } from './TypeScale';

class DocumentPart {
  text: string;
  highlight: boolean;
  constructor(text: string, highlight: boolean) { this.text = text; this.highlight = highlight; }
}

// Keep HTML as text. Keep the selected line in its own block
// and cap the amount of text measured in any one ArkUI paragraph.
export class DocumentLines {
  parts: DocumentPart[] = [];
  start: number = 0;
  note: string = '';
  path: string;
  name: string;
  markdown: boolean;
  rendered: boolean;
  top: number = 0;
  sourceTop: number = 0;
  text: string;
  constructor(text: string, line: number, name: string = '', path: string = '') {
    this.text = text; this.path = path; this.name = name;
    this.markdown = /\.md$/i.test(name); this.rendered = this.markdown && !line;
    if (!text) { this.note = '空文件'; return; }
    let first = 0, n = 1, chunk = '';
    while (first < text.length) {
      const index = text.indexOf('\n', first);
      const end = index < 0 ? text.length : index + 1;
      const selected = n === line;
      if (chunk && (selected || chunk.length + end - first > 2048)) {
        this.parts.push(new DocumentPart(chunk.replace(/\r?\n$/, ''), false)); chunk = '';
      }
      if (selected) { this.start = this.parts.length; }
      while (end - first > 2048) {
        const stop = first + (/[\ud800-\udbff]/.test(text[first + 2047]) ? 2047 : 2048);
        this.parts.push(new DocumentPart(text.slice(first, stop), selected)); first = stop;
      }
      chunk += text.slice(first, end); first = end;
      if (selected || first === text.length) {
        this.parts.push(new DocumentPart(chunk.replace(/\r?\n$/, ''), selected)); chunk = '';
      }
      n++;
    }
    this.sourceTop = this.start;
    if (line) { this.note = line < n ? '第 ' + line + ' 行' : '文件中已没有第 ' + line + ' 行'; }
  }
}

// Resolve once against a verified project path. The server still checks file
// type, symlinks, directory ownership and byte limits on every navigation.
export function documentPath(base: string, raw: string): string {
  if (!base || !raw || raw.length > 4096 || /^(?:\/|\\)|[\\?\x00-\x1f\x7f]/.test(raw)) { return ''; }
  const path = raw.replace(/(?:#L|:)[1-9][0-9]{0,6}(?:-L?[1-9][0-9]{0,6})?$/, '');
  if (!path || /[:#]|%(?:2e|2f|5c|25)/i.test(path)) { return ''; }
  const parts = base.split('/'); parts.pop();
  for (const component of path.split('/')) {
    let name = '';
    try { name = decodeURIComponent(component); } catch { return ''; }
    if (!name || /[\/\\:#?%\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/.test(name)) { return ''; }
    if (name === '.') { continue; }
    if (name === '..') { if (!parts.length) { return ''; } parts.pop(); }
    else { parts.push(name); }
  }
  const target = parts.join('/');
  if (!/\.(md|png|jpe?g|webp)$/i.test(target)) { return ''; }
  try { new ProjectRequest('preview', target).parameters(); } catch { return ''; }
  return target;
}

class MarkdownSource implements IDataSource {
  private items: ReadingBlock[] = [];
  private listeners: DataChangeListener[] = [];
  totalCount(): number { return this.items.length; }
  getData(index: number): ReadingBlock { return this.items[index]; }
  registerDataChangeListener(listener: DataChangeListener): void { this.listeners.push(listener); }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }
  replace(text: string): void {
    this.items = readingBlocks(text);
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded());
  }
}

@Component
export struct ReadingDocument {
  content: DocumentLines = new DocumentLines('', 0);
  @Prop codeSize: number = 15;
  @Prop bodySize: number = 17;
  @Prop leading: number = 1.65;
  reader: () => OnlineReader | null = () => null;
  access: () => ReaderSnapshot | null = () => null;
  register: (back: () => boolean) => void = () => {};
  @State private page: DocumentLines = new DocumentLines('', 0);
  @State private rendered: boolean = false;
  @State private preview: ReadingBlock | null = null;
  @State private picture: image.PixelMap | null = null;
  @State private label: string = '';
  @State private status: string = '';
  private history: DocumentLines[] = [];
  private blocks: MarkdownSource = new MarkdownSource();
  private stream: OnlineReader | null = null;
  private epoch: number = 0;
  private restore: number = -1;
  private scroll: Scroller = new Scroller();
  private row: ReadingRow = new ReadingRow({ 'role': 'assistant' });
  aboutToAppear(): void {
    this.register(() => this.back()); this.show(this.content);
  }
  aboutToDisappear(): void { this.reset(); this.register(() => false); }
  private reset(): void {
    clearTimeout(this.restore);
    this.epoch++; this.stream?.cancel(); this.stream = null; this.status = ''; this.preview = null;
    const image = this.picture; this.picture = null; image?.release().catch(() => {});
  }
  private show(page: DocumentLines): void {
    this.reset(); this.page = page; this.rendered = page.rendered; this.label = page.name;
    const epoch = this.epoch, top = page.top;
    if (page.rendered) {
      this.restore = setTimeout(() => {
        if (epoch === this.epoch && this.rendered) { this.scroll.scrollToIndex(top, false, ScrollAlign.START); }
      }, 16);
    }
    this.blocks.replace(page.markdown ? page.text : '');
  }
  private back(): boolean {
    if (this.preview || this.picture || this.status) { this.reset(); this.label = this.page.name; return true; }
    if (!this.history.length) { return false; }
    this.show(this.history.pop()!); return true;
  }
  private switchMode(rendered: boolean): void {
    if (this.rendered === rendered) { return; }
    this.getUIContext().animateTo({ duration: reducedMotion() ? 0 : 150, curve: Curve.EaseOut }, () => {
      this.page.rendered = rendered; this.rendered = rendered;
    });
  }
  private async visit(span: ReadingSpan): Promise<void> {
    if (this.stream) { return; }
    const path = documentPath(this.page.path, span.reference), proof = this.access();
    const reader = this.reader();
    if (!path || !proof || !reader || proof.sideParent || !proof.directory || this.history.length >= 12) {
      this.status = '无法在当前项目内打开此链接'; return;
    }
    const epoch = ++this.epoch;
    const current = (): boolean => epoch === this.epoch && this.access() === proof && !proof.denied;
    this.stream = reader; this.status = '正在读取文件';
    try {
      const request = new ProjectRequest('preview', path);
      const response = await reader.project(proof, request);
      if (!current() || !response || response.denied) { throw new Error('不可用'); }
      if (response.image) {
        const picture = await PicturePreview.decode(response.image.data, current, response.image.mime);
        if (!current()) { await picture?.release(); return; }
        if (!picture) { throw new Error('无法解码'); }
        this.label = path; this.picture = picture; this.status = ''; return;
      }
      if (!response.data) { this.status = response.message; return; }
      const view = new ProjectView(request, response.data);
      if (view.imageMime) {
        const image = await PicturePreview.project(view.imageData, view.imageSize, view.imageMime, current);
        if (!current()) { await image?.release(); throw new Error('已取消'); }
        if (!image) { throw new Error('无法解码'); }
        this.label = path; this.picture = image; this.status = '';
      } else if (response.data['kind'] === 'text' && /\.md$/i.test(path)) {
        this.history.push(this.page);
        this.show(new DocumentLines(view.source, readingLine(span.reference), path, path));
      } else { throw new Error('不支持'); }
    } catch { if (epoch === this.epoch) { this.status = '无法预览，请检查文件位置和访问权限'; } }
    finally { if (epoch === this.epoch) { this.stream = null; } }
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      if (this.preview) {
        ReadingPreview({ block: this.preview, bodySize: this.bodySize, current: () => !!this.preview,
          close: () => { this.preview = null; } }).layoutWeight(1).width('100%')
      } else if (this.picture) {
        Text(this.label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).maxLines(2)
        ReadingPicture({ picture: this.picture, label: this.label }).layoutWeight(1).width('100%')
      } else {
        if (this.page.markdown) {
          Row({ space: PageMetrics.small }) {
            ActionButton({ label: '渲染', quiet: this.rendered === false, secondary: true, action: () => this.switchMode(true) })
            ActionButton({ label: '源码', quiet: this.rendered, secondary: true, action: () => this.switchMode(false) })
            if (this.history.length) {
              Text(this.label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).layoutWeight(1)
                .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }.width('100%').padding({ left: PageMetrics.control, right: PageMetrics.control })
        }
        if (this.status || this.page.note && (!this.rendered || !this.page.text)) {
          Text(this.status || this.page.note).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            .padding({ left: PageMetrics.group, right: PageMetrics.group })
        }
        if (this.rendered) {
          List({ initialIndex: this.page.top, scroller: this.scroll }) {
            LazyForEach(this.blocks, (block: ReadingBlock) => {
              ListItem() {
                ReadingMessage({ item: this.row, preset: block, bodySize: this.bodySize, codeSize: this.codeSize,
                  leading: this.leading, reference: (_row: ReadingRow, span: ReadingSpan) => { this.visit(span); },
                  showBlock: (_row: ReadingRow, value: ReadingBlock) => { this.preview = value; } })
              }
            }, (_block: ReadingBlock, index: number) => this.page.path + ':' + index)
          }.width('100%').layoutWeight(1).cachedCount(3).padding({ left: PageMetrics.group, right: PageMetrics.group })
            .onScrollIndex((first: number) => { this.page.top = Math.max(first, 0); })
            .transition(TransitionEffect.OPACITY)
        } else {
          List({ initialIndex: this.page.sourceTop }) {
            ForEach(this.page.parts, (part: DocumentPart) => {
              ListItem() {
                Text(part.text || ' ').width('100%').fontFamily('monospace').fontSize(this.codeSize)
                  .lineHeight(String(this.codeSize * 1.55) + 'fp').fontColor($r('app.color.ink'))
                  .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
                  .backgroundColor(part.highlight ? $r('app.color.search_match') : Color.Transparent)
              }
            }, (_part: DocumentPart, i: number) => this.page.path + ':' + i)
          }.width('100%').layoutWeight(1).padding({ left: PageMetrics.group, right: PageMetrics.group })
            .onScrollIndex((first: number) => { this.page.sourceTop = Math.max(first, 0); })
            .transition(TransitionEffect.OPACITY)
        }
      }
    }.width('100%').height('100%').alignItems(HorizontalAlign.Start)
  }
}
