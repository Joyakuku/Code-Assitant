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
  numberLabel: string;
  constructor(text: string, highlight: boolean, numberLabel: string = '') {
    this.text = text; this.highlight = highlight; this.numberLabel = numberLabel;
  }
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
  line: number = 0;
  sourceVisited: boolean = false;
  text: string;
  constructor(text: string, line: number, name: string = '', path: string = '') {
    this.text = text; this.path = path; this.name = name; this.line = line;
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

// Index only the matching lines. Build text for visible rows on demand.
// Numbers live in a separate Text so they never enter a source selection.
class SourceLines implements IDataSource {
  private listeners: DataChangeListener[] = [];
  private offsets: number[] = [];
  private numbers: number[] = [];
  private text: string = '';
  private line: number = 0;
  start: number = 0;
  revision: number = 0;
  totalCount(): number { return this.offsets.length; }
  registerDataChangeListener(listener: DataChangeListener): void { this.listeners.push(listener); }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }
  replace(page: DocumentLines, query: string): void {
    this.offsets = []; this.numbers = []; this.text = page.text; this.line = page.line;
    this.start = 0; this.revision++;
    let first = 0, n = 1;
    while (first < this.text.length) {
      const lf = this.text.indexOf('\n', first);
      const end = lf < 0 ? this.text.length : lf;
      if (!query || this.text.slice(first, end).includes(query)) {
        if (n === this.line) { this.start = this.offsets.length; }
        let at = first;
        do {
          this.offsets.push(at); this.numbers.push(at === first ? n : -n);
          at += /[\ud800-\udbff]/.test(this.text.charAt(at + 2047)) ? 2047 : 2048;
        } while (at < end);
      }
      n++; first = end + 1;
    }
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded());
  }
  getData(index: number): DocumentPart {
    const start = this.offsets[index], n = this.numbers[index];
    const buffer = this.text.slice(start, start + 2048);
    const lf = buffer.indexOf('\n');
    const value = lf < 0 ? buffer.replace(/[\ud800-\udbff]$/, '') : buffer.slice(0, lf);
    return new DocumentPart(value.replace(/\r$/, ''), Math.abs(n) === this.line, n > 0 ? String(n) : '');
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
  register: (back: () => boolean, root: () => number) => void = () => {};
  @Prop projectFile: boolean = false;
  @Prop projectWritable: boolean = false;
  @Prop checkingFile: boolean = false;
  @Prop attachingFile: boolean = false;
  referenceFile: () => void = () => {};
  downloadFile: () => void = () => {};
  @Prop path: string = '';
  @Prop saveAvailable: boolean = false;
  @Prop retryAvailable: boolean = false;
  retryAnswer: () => void = () => {};
  @Prop saving: boolean = false;
  saveAnswer: () => void = () => {};
  copyPath: () => void = () => {};
  more: () => MenuElement[] = () => [];
  @State private page: DocumentLines = new DocumentLines('', 0);
  @State private rendered: boolean = false;
  @State private preview: ReadingBlock | null = null;
  @State private picture: image.PixelMap | null = null;
  @State private label: string = '';
  @State private status: string = '';
  private history: DocumentLines[] = [];
  private blocks: MarkdownSource = new MarkdownSource();
  private source: SourceLines = new SourceLines();
  private sourceScroll: Scroller = new Scroller();
  @State private filter: string = '';
  @State private emptyFilter: boolean = false;
  private filterTimer: number = -1;
  private indexed: boolean = false;
  private stream: OnlineReader | null = null;
  private epoch: number = 0;
  private restore: number = -1;
  private scroll: Scroller = new Scroller();
  private row: ReadingRow = new ReadingRow({ 'role': 'assistant' });
  aboutToAppear(): void {
    this.register(() => this.back(), () => !this.history.length && !this.picture && !this.preview && !this.status ? this.epoch : -1);
    this.show(this.content);
  }
  aboutToDisappear(): void { this.reset(); this.register(() => false, () => -1); }
  private reset(): void {
    clearTimeout(this.restore); clearTimeout(this.filterTimer);
    this.epoch++; this.stream?.cancel(); this.stream = null; this.status = ''; this.preview = null;
    const image = this.picture; this.picture = null; image?.release().catch(() => {});
  }
  private show(page: DocumentLines): void {
    this.reset(); this.page = page; this.rendered = page.rendered; this.label = page.name;
    this.indexed = false; this.filter = ''; this.emptyFilter = false;
    if (!this.rendered) { this.indexSource(); }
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
    if (!rendered && !this.indexed) { this.indexSource(); }
    this.getUIContext().animateTo({ duration: reducedMotion() ? 0 : 150, curve: Curve.EaseOut }, () => {
      this.page.rendered = rendered; this.rendered = rendered;
    });
  }
  private indexSource(): void {
    this.source.replace(this.page, this.filter); this.indexed = true;
    this.emptyFilter = !!this.filter && !this.source.totalCount();
    if (!this.page.sourceVisited) { this.page.sourceTop = this.source.start; this.page.sourceVisited = true; }
  }
  private filterLines(value: string): void {
    clearTimeout(this.filterTimer); this.filter = value;
    const epoch = this.epoch, original = this.page, top = original.sourceTop;
    this.filterTimer = setTimeout(() => {
      if (this.epoch !== epoch || this.page !== original || this.filter !== value) { return; }
      this.indexSource();
      if (!this.rendered && this.source.totalCount()) {
        this.sourceScroll.scrollToIndex(value ? 0 : top, false, ScrollAlign.START);
      }
    }, value ? 120 : 0);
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
  @Builder
  private fileAction(label: string, icon: Resource, run: () => void, menu: MenuElement[] = []) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.control }) {
        SymbolGlyph(icon).fontSize(TypeScale.inlineIcon).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        Text(label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.caption)
          .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).backgroundColor(Color.Transparent)
      .enabled(!this.saving).accessibilityText(label).onClick(run).bindMenu(menu)
  }
  @Builder
  private mode(label: string, rendered: boolean) {
    Button({ type: ButtonType.Normal }) {
      Text(label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
        .fontWeight(this.rendered === rendered ? TypeScale.bodyWeight : FontWeight.Regular)
        .fontColor(this.rendered === rendered ? $r('app.color.link') : $r('app.color.ink'))
    }.layoutWeight(1).constraintSize({ minHeight: 40 }).borderRadius(20)
      .backgroundColor(this.rendered === rendered ? $r('app.color.paper') : Color.Transparent)
      .accessibilityText(label + (this.rendered === rendered ? '，已选择' : ''))
      .onClick(() => this.switchMode(rendered))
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
        if (this.path && !this.history.length) {
          Text(this.path).fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine)
            .fontColor($r('app.color.subtle')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
            .padding({ left: PageMetrics.group, right: PageMetrics.group })
        }
        if (this.page.markdown) {
          if (this.history.length) {
            Text(this.label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).padding({ left: PageMetrics.group, right: PageMetrics.group })
          }
          Row() {
            this.mode('预览文档', true)
            this.mode('查看源码', false)
          }.padding(PageMetrics.small).backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.inset)
            .margin({ left: PageMetrics.group, right: PageMetrics.group })
        }
        if (this.status || this.page.note && (!this.rendered || !this.page.text)) {
          Text(this.status || this.page.note).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            .padding({ left: PageMetrics.group, right: PageMetrics.group })
          if (this.retryAvailable && !this.status && !this.history.length) {
            ActionButton({ label: '重新读取', secondary: true, available: !this.saving, action: this.retryAnswer })
              .margin({ left: PageMetrics.group })
          }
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
          Search({ value: this.filter, placeholder: '筛选行' }).height(PageMetrics.touch)
            .fontColor($r('app.color.ink')).backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
            .margin({ left: PageMetrics.group, right: PageMetrics.group }).onChange((query: string) => this.filterLines(query))
          if (this.emptyFilter) {
            Text('没有匹配的行').fontSize(TypeScale.note).fontColor($r('app.color.subtle')).padding({ left: PageMetrics.group })
          }
          List({ initialIndex: this.filter ? 0 : this.page.sourceTop, scroller: this.sourceScroll }) {
            LazyForEach(this.source, (part: DocumentPart) => {
              ListItem() {
                Row({ space: PageMetrics.pair }) {
                  Text(part.numberLabel).fontFamily('monospace').fontSize(this.codeSize)
                    .lineHeight(String(this.codeSize * 1.55) + 'fp').fontColor($r('app.color.subtle'))
                    .constraintSize({ minWidth: 28, maxWidth: '25%' }).textAlign(TextAlign.End)
                  Text(part.text || ' ').layoutWeight(1).fontFamily('monospace').fontSize(this.codeSize)
                    .lineHeight(String(this.codeSize * 1.55) + 'fp').fontColor($r('app.color.ink'))
                    .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
                }.width('100%').alignItems(VerticalAlign.Top)
                  .backgroundColor(part.highlight ? $r('app.color.search_match') : Color.Transparent)
              }
            }, (_part: DocumentPart, i: number) => String(this.source.revision) + ':' + i)
          }.layoutWeight(1).padding(PageMetrics.pair).backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
            .margin({ left: PageMetrics.group, right: PageMetrics.group }).cachedCount(4)
            .onScrollIndex((first: number) => { if (!this.filter) { this.page.sourceTop = Math.max(first, 0); } })
            .transition(TransitionEffect.OPACITY)
          ActionButton({ label: '清除行筛选', secondary: true, quiet: true, action: () => this.filterLines('') })
            .margin({ left: PageMetrics.group })
        }
        if (this.projectFile && !this.history.length && !this.status) {
          ProjectFileActions({ writable: this.projectWritable, checking: this.checkingFile, attaching: this.attachingFile,
            reference: this.referenceFile, download: this.downloadFile })
        } else if (this.path && !this.history.length) {
          Scroll() {
            Column() {
              Divider().color($r('app.color.separator'))
              if (this.saveAvailable) {
                this.fileAction(this.saving ? '正在另存' : '另存答复文件', $r('sys.symbol.arrow_down'), this.saveAnswer)
              }
              this.fileAction('复制路径', $r('sys.symbol.doc_text_on_doc_text'), this.copyPath)
              if (this.more().length) {
                this.fileAction('更多答复操作', $r('sys.symbol.ellipsis_bubble'), () => {}, this.more())
              }
            }.width('100%')
          }.width('100%').constraintSize({ maxHeight: '34%' }).padding({ left: PageMetrics.group, right: PageMetrics.group })
        }
      }
    }.width('100%').height('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct ProjectFileActions {
  @Prop writable: boolean = false;
  @Prop checking: boolean = false;
  @Prop attaching: boolean = false;
  reference: () => void = () => {};
  download: () => void = () => {};
  @Builder
  private action(label: string, quote: boolean) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.control }) {
        if (quote) {
          Text('❞').fontSize(TypeScale.inlineIcon).fontColor($r('app.color.subtle')).accessibilityLevel('no')
        } else {
          SymbolGlyph($r('sys.symbol.arrow_down')).fontSize(TypeScale.inlineIcon)
            .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        }
        Text(label).layoutWeight(1).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.caption)
          .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).backgroundColor(Color.Transparent)
      .accessibilityText(label).enabled(!this.checking && !this.attaching).onClick(quote ? this.reference : this.download)
  }
  build() {
    Scroll() {
      Column() {
        if (this.writable) { this.action(this.attaching ? '正在核对引用' : '引用到对话', true) }
        this.action(this.checking ? '正在核对' : '下载文件', false)
      }.width('100%')
    }.width('100%').constraintSize({ maxHeight: '34%' }).padding({ left: PageMetrics.group, right: PageMetrics.group })
  }
}
