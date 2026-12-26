import { ParagraphArrival, reducedMotion } from './MessageArrival';
import { ReadingMotion } from './ReadingMotion';
import { Motion } from './Motion';
import { CodePart, languageName } from '../services/ReadingCode';
import { ReadingThumbnail } from './ReadingThumbnail';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
import { LengthMetrics } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { ProcessChoices, ReadingBlock, ReadingRow, ReadingSpan, readingMatch, readingWebsite } from '../services/ArchiveReader';
import { PageMetrics, TypeScale } from './TypeScale';
import { ActionButton, MoreDots, ReadingAction } from './ActionButton';
import { ComposerSheetTitle } from './ComposerControls';
import { AnswerReference } from '../services/AnswerReferences';

@Component
export struct ReadingMessage {
  inlineStep: boolean = false;
  @Prop match: string = '';
  choices: ProcessChoices | null = null;
  session: string = '';
  online: boolean = false;
  @Prop inputOpen: boolean = true;
  @Prop outputOpen: boolean = true;
  @Prop codeWrap: boolean = true;
  @State inputChoice: boolean | undefined = undefined;
  @State outputChoice: boolean | undefined = undefined;
  @State compactionOpen: boolean = false;
  private signedMessage(): boolean {
    return this.item.role === 'user' && !this.item.response && this.item.kind !== 'functionCallOutput' &&
      !this.item.prefixContinues && this.item.text.trim().length > 0;
  }
  private compactionDetail(): string {
    const detail = this.item.text.trim();
    return detail && !['已整理上下文', '上下文已自动压缩'].includes(detail) ? detail : '较早的对话已压缩，为后续消息腾出空间。';
  }
  @Prop bodySize: number = 17;
  @Prop codeSize: number = 15;
  @Prop leading: number = 1.65;
  private line(size: number): string {
    if (this.leading === 1.65 && size === TypeScale.reading) { return TypeScale.readingLine; }
    return String(Math.round(size * this.leading * 10) / 10) + 'fp';
  }
  private headingSize(block: ReadingBlock): number {
    if (block.kind !== 'heading') { return this.bodySize; }
    return this.bodySize + (block.label.length <= 1 ? 5 : block.label.length === 2 ? 3 : 1);
  }
  private proseLine(block: ReadingBlock): string {
    const size = this.headingSize(block);
    return this.line(this.codeSize > size && block.spans.some((span: ReadingSpan) => span.kind === 'code') ?
      this.codeSize : size);
  }
  @Prop websites: boolean = false;
  private async openWebsite(span: ReadingSpan): Promise<void> {
    if (!this.websites || this.previewOnly || this.inlineStep || this.selecting || !this.ownsRow()) { return; }
    const uri = readingWebsite(span.website);
    if (!uri) { return; }
    const ui = this.getUIContext();
    try {
      const context = ui.getHostContext() as common.UIAbilityContext;
      await context.startAbility({ action: 'ohos.want.action.viewData', entities: ['entity.system.browsable'], uri: uri });
    } catch {
      try {
        if (this.ownsRow()) { ui.getPromptAction().showToast({ message: '浏览器未能打开此链接' }); }
      } catch (_) { /* The original window may already be gone. */ }
    }
  }
  private userWebsite(): boolean {
    return this.websites && this.blocks.some((block: ReadingBlock) =>
      block.spans.some((span: ReadingSpan) => !!span.website));
  }
  @Builder
  private attachment(name: string, index: number) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.pair }) {
        Image($r('app.media.rail_file')).width(TypeScale.icon).height(TypeScale.icon).fillColor($r('app.color.subtle'))
          .accessibilityLevel('no')
        Text(name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
          .wordBreak(WordBreak.BREAK_WORD).flexShrink(1)
      }.constraintSize({ maxWidth: '100%' })
        .padding({ left: PageMetrics.control, right: PageMetrics.control, top: PageMetrics.pair, bottom: PageMetrics.pair })
    }.backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
      .constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch, maxWidth: '100%' })
      .accessibilityText('预览图片 ' + name).onClick(() => this.preview(this.item, index))
  }
  @Builder
  private fileLink(span: ReadingSpan) {
    Column({ space: PageMetrics.small }) {
      if (this.online && span.kind === 'image' && this.item.file(span.reference)?.image) {
        ReadingThumbnail({ item: this.item, span: span, active: this.imagesActive,
          access: this.access, reader: this.reader, open: () => this.reference(this.item, span) })
      }
      Button({ type: ButtonType.Normal }) {
        Row({ space: PageMetrics.pair }) {
          Image($r('app.media.rail_file')).width(TypeScale.inlineIcon).height(TypeScale.inlineIcon)
            .fillColor($r('app.color.link')).accessibilityLevel('no')
          Text(span.text).fontSize(this.bodySize).lineHeight(this.line(this.bodySize))
            .wordBreak(WordBreak.BREAK_WORD).fontColor($r('app.color.link')).flexShrink(1)
          if (this.item.file(span.reference)?.name && !span.text.includes(this.item.file(span.reference)?.name || '')) {
            Text(this.item.file(span.reference)?.name || '').fontSize(TypeScale.caption).fontColor($r('app.color.subtle'))
              .wordBreak(WordBreak.BREAK_WORD).flexShrink(2)
          }
        }.constraintSize({ maxWidth: '100%' })
      }.backgroundColor(Color.Transparent).constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch, maxWidth: '100%' })
        .accessibilityText('查看' + (span.kind === 'image' ? '图片 ' : '文件 ') + span.text)
        .onClick(() => this.reference(this.item, span))
    }.alignItems(HorizontalAlign.Start).constraintSize({ maxWidth: '100%' })
  }
  @Builder
  private prose(block: ReadingBlock) {
    Text() {
      if (block.spans.length) {
        ForEach(block.spans, (span: ReadingSpan) => {
          if (span.reference && span.kind === 'link' && !this.previewOnly && !this.inlineStep) {
            ImageSpan($r('app.media.reference_document'))
              .width(this.headingSize(block)).height(this.headingSize(block))
              .verticalAlign(ImageSpanAlignment.CENTER).margin({ right: 2 })
              .onClick(() => this.reference(this.item, span))
          }
          ForEach(readingMatch(span.text, this.match), (part: string, index: number) => {
            if (span.website && this.websites && !this.previewOnly && !this.inlineStep) {
              Span(part).fontSize(this.headingSize(block)).fontColor($r('app.color.link'))
                .decoration({ type: TextDecorationType.Underline })
                .textBackgroundStyle({ color: index === 1 ? $r('app.color.search_match') : Color.Transparent, radius: 3 })
                .onClick(() => this.openWebsite(span))
            } else if (span.reference && !this.previewOnly && !this.inlineStep) {
              Span(part).fontSize(this.headingSize(block)).fontColor($r('app.color.link'))
                .fontWeight(span.emphasis === 'bold' ? FontWeight.Bold : FontWeight.Medium)
                .fontStyle(span.emphasis === 'italic' ? FontStyle.Italic : FontStyle.Normal)
                .decoration({ type: span.emphasis === 'strike' ? TextDecorationType.LineThrough : TextDecorationType.None })
                .textBackgroundStyle({ color: index === 1 ? $r('app.color.search_match') : Color.Transparent, radius: 3 })
                .onClick(() => this.reference(this.item, span))
            } else {
              Span(part).fontSize(span.kind === 'code' ? this.codeSize : this.headingSize(block))
                .fontWeight(span.kind === 'bold' || block.kind === 'heading' ? FontWeight.Bold : FontWeight.Regular)
                .fontFamily(span.kind === 'code' ? 'monospace' : 'HarmonyOS Sans')
                .fontStyle(span.kind === 'italic' ? FontStyle.Italic : FontStyle.Normal)
                .decoration({ type: span.kind === 'strike' ? TextDecorationType.LineThrough : TextDecorationType.None })
                .textBackgroundStyle({ color: index === 1 ? $r('app.color.search_match') :
                  span.kind === 'code' ? $r('app.color.panel') : Color.Transparent, radius: PageMetrics.small })
            }
          }, (part: string, index: number) => String(index) + part)
        }, (_span: ReadingSpan, index: number) => String(index))
      } else if (this.match) {
        ForEach(readingMatch(block.text, this.match), (part: string, index: number) => {
          Span(part).textBackgroundStyle({ color: index === 1 ? $r('app.color.search_match') : Color.Transparent, radius: 3 })
        }, (part: string, index: number) => String(index) + part)
      } else {
        Span(block.text)
      }
    }.fontSize(this.headingSize(block)).lineHeight(this.proseLine(block))
      .fontWeight(block.kind === 'heading' ? FontWeight.Bold : FontWeight.Regular)
      .fontColor(block.kind === 'quote' ?
        $r('app.color.subtle') : $r('app.color.ink'))
      .wordBreak(WordBreak.BREAK_WORD).copyOption(CopyOptions.LocalDevice)
      .editMenuOptions(this.selectionMenu(this.selectionText(block), '', this.selectionIcons(block)))
      .onTextSelectionChange((start, end) => this.selection(this.selectionText(block), start, end))
      .padding({ left: block.kind === 'quote' ? PageMetrics.control : 0 })
      .borderWidth({ left: block.kind === 'quote' ? 3 : 0 }).borderColor($r('app.color.accent'))
  }
  private tableWidth(units: number): number {
    const ui = this.getUIContext();
    return Math.ceil(ui.px2vp(ui.fp2px(units * this.bodySize * 0.59))) + 2 * PageMetrics.pair + 2;
  }
  @Builder
  private table(block: ReadingBlock) {
    Scroll() {
      Column() {
        ForEach(block.cellBlocks, (row: ReadingBlock[], rowIndex: number) => {
          Row() {
            ForEach(row, (cell: ReadingBlock, column: number) => {
              Text() {
                if (cell.spans.length) {
                  ForEach(cell.spans, (span: ReadingSpan) => {
                    if (span.website && this.websites && !this.previewOnly && !this.inlineStep) {
                      Span(span.text).fontSize(this.bodySize).fontColor($r('app.color.link'))
                        .decoration({ type: TextDecorationType.Underline }).onClick(() => this.openWebsite(span))
                    } else if (span.reference && !this.previewOnly && !this.inlineStep) {
                      if (span.kind === 'link') {
                        ImageSpan($r('app.media.reference_document')).width(this.bodySize).height(this.bodySize)
                          .verticalAlign(ImageSpanAlignment.CENTER).margin({ right: 2 })
                          .onClick(() => this.reference(this.item, span))
                      }
                      Span(span.text).fontSize(this.bodySize).fontColor($r('app.color.link'))
                        .fontWeight(span.emphasis === 'bold' ? FontWeight.Bold : FontWeight.Medium)
                        .fontStyle(span.emphasis === 'italic' ? FontStyle.Italic : FontStyle.Normal)
                        .decoration({ type: span.emphasis === 'strike' ? TextDecorationType.LineThrough : TextDecorationType.None })
                        .onClick(() => this.reference(this.item, span))
                    } else {
                      Span(span.text).fontSize(span.kind === 'code' ? this.codeSize : this.bodySize)
                        .fontWeight(span.kind === 'bold' ? FontWeight.Bold : rowIndex ? FontWeight.Regular : TypeScale.bodyWeight)
                        .fontFamily(span.kind === 'code' ? 'monospace' : 'HarmonyOS Sans')
                        .fontStyle(span.kind === 'italic' ? FontStyle.Italic : FontStyle.Normal)
                        .decoration({ type: span.kind === 'strike' ? TextDecorationType.LineThrough : TextDecorationType.None })
                    }
                  }, (_span: ReadingSpan, index: number) => String(index))
                } else {
                  Span(cell.text)
                }
              }.fontSize(this.bodySize).lineHeight(this.proseLine(cell))
                .fontWeight(rowIndex ? FontWeight.Regular : TypeScale.bodyWeight)
                .width(this.tableWidth(block.widths[column]))
                .padding(PageMetrics.pair).wordBreak(WordBreak.BREAK_WORD)
                .textAlign(block.alignment[column] === 'center' ? TextAlign.Center :
                  block.alignment[column] === 'end' ? TextAlign.End : TextAlign.Start)
                .fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice)
                .editMenuOptions(this.selectionMenu(this.selectionText(cell), '', this.selectionIcons(cell)))
                .onTextSelectionChange((start, end) => this.selection(this.selectionText(cell), start, end))
            }, (_cell: ReadingBlock, column: number) => String(column))
          }.alignItems(VerticalAlign.Top).backgroundColor(rowIndex === 0 ? $r('app.color.panel') :
            rowIndex % 2 ? Color.Transparent : $r('app.color.code_surface'))
            .borderWidth({ bottom: 1 }).borderColor($r('app.color.separator'))
        }, (_row: ReadingBlock[], rowIndex: number) => String(rowIndex))
      }.alignItems(HorizontalAlign.Start)
    }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
  item: ReadingRow = new ReadingRow({});
  @Prop previewOnly: boolean = false;
  @Prop imagesActive: boolean = false;
  access: () => ReaderSnapshot | null = () => null;
  reader: () => OnlineReader | null = () => null;
  reference: (row: ReadingRow, span: ReadingSpan) => void = () => {};
  showBlock: ((row: ReadingRow, block: ReadingBlock) => void) | null = null;
  preview: (row: ReadingRow, index: number) => void = () => {};
  open: (row: ReadingRow) => void = () => {};
  @Prop allowQuote: boolean = false;
  quote: (item: ReadingRow, text: string) => boolean = () => false;
  quoteGuard: () => () => boolean = () => () => false;
  private mounted: boolean = false;
  private selecting: boolean = false;
  protectSelection: () => void = () => {};
  // ArkUI returns UTF-16 offsets relative to this Text, including rendered
  // spans. Never search for the substring in another paragraph or output.
  private boundary(text: string, offset: number): boolean {
    if (!Number.isInteger(offset) || offset < 0 || offset > text.length) { return false; }
    if (offset === 0 || offset === text.length) { return true; }
    const a = text.charCodeAt(offset - 1), b = text.charCodeAt(offset);
    return !(a >= 0xd800 && a <= 0xdbff && b >= 0xdc00 && b <= 0xdfff);
  }
  private selectionIcons(block: ReadingBlock): number[] | undefined {
    return !this.inlineStep && !this.previewOnly ? block.fileIcons : undefined;
  }
  private selectionText(block: ReadingBlock): string {
    return this.selectionIcons(block)?.length ? block.selectable : block.visible;
  }
  private selectedPart(text: string, start: number, end: number, icons?: number[]): string {
    if (!this.boundary(text, start) || !this.boundary(text, end)) { return ''; }
    let from = Math.min(start, end);
    const stop = Math.max(start, end);
    if (!icons?.length) { return text.slice(from, stop); }
    let value = '';
    for (const position of icons) {
      if (position >= stop) { break; }
      if (position < from || text.charAt(position) !== '\uFFFC') { continue; }
      value += text.slice(from, position);
      from = position + 1;
    }
    return value + text.slice(from, stop);
  }
  private quoteRole(): boolean {
    const role = this.item.bodyRole || this.item.role;
    return role === 'assistant' || role === 'activity';
  }
  // Selection changes only suspend playback. Extract text once, on the verified menu action.
  private selection(text: string, start: number, end: number): void {
    this.selecting = start !== end && this.boundary(text, start) && this.boundary(text, end);
    if (this.selecting) { this.protectSelection(); }
    if (!this.selecting && !this.preset && (this.item.text.length > this.shownLength ||
        this.parsed.length > this.priorBlocks.length)) { this.paint(); }
  }
  private selectionMenu(text: string, part: string = '', icons?: number[]): EditMenuOptions {
    const row = this.item;
    // Take the owner and source snapshot only when a selection menu opens.
    // A stream can keep growing off-screen without keeping earlier bodies alive.
    let current: (() => boolean) | null = null;
    const command = part === 'input' && row.command && row.split && !row.truncated;
    const valid = (): boolean => this.mounted && this.item === row && this.allowQuote &&
      this.quoteRole() && this.ownsRow() && !!row.key && !!text &&
      (part === 'input' ? this.partOpen(true) && text === row.input :
        part === 'output' ? this.partOpen(false) && text === row.output : true);
    return {
      onCreateMenu: (items: TextMenuItem[]): TextMenuItem[] => {
        current = null;
        if (!valid()) { return items; }
        const owner = this.quoteGuard(), version = row.version, original = row.text;
        if (!owner()) { return items; }
        current = (): boolean => valid() && owner() && row.version === version && row.text === original;
        const quote: TextMenuItem = { id: TextMenuItemId.of('quote-selection'),
          content: part === 'output' ? '引用所选输出' : '引用所选文字' };
        const menu = items.concat([quote]);
        if (command) { menu.push({ id: TextMenuItemId.of('quote-command'), content: '引用命令' }); }
        return menu;
      },
      onMenuItemClick: (item: TextMenuItem, range: TextRange): boolean => {
        const whole = command && item.id.equals(TextMenuItemId.of('quote-command'));
        if (!whole && !item.id.equals(TextMenuItemId.of('quote-selection'))) { return false; }
        if (!current || !current()) { return true; }
        const value = whole ? text : this.selectedPart(text, range.start ?? -1, range.end ?? -1, icons);
        if (value.trim() && this.quote(row, value)) {
          // This custom item has no built-in edit action. Let ArkUI finish
          // dismissing its selection overlay after consuming it once.
          current = null; return false;
        }
        return true;
      }
    };
  }
  actionsOnly: boolean = false;
  @Prop deferAnswer: boolean = false;
  @State answerOpen: boolean = false;
  @State answerPicking: boolean = false;
  @State showingFiles: boolean = false;
  @Prop canFork: boolean = false;
  fork: (item: ReadingRow) => void = () => {};
  answerPaths: (item: ReadingRow) => AnswerReference[] = () => [];
  showPath: ((path: AnswerReference, reopen: () => void) => void) | null = null;
  private paths: AnswerReference[] = [];
  private answerOwner: () => boolean = () => false;
  private answerCurrent: () => boolean = () => false;
  private answerText: string = '';
  private answerPart: string = '';
  private openAnswer(): void {
    const row = this.item, answer = row.answer, version = row.version, owner = this.quoteGuard();
    if (!answer || this.previewOnly || this.deferAnswer || this.answerOpen || !this.ownsRow() ||
        !this.mounted || row.truncated || row.chunkFailure) { return; }
    this.protectSelection();
    this.answerCurrent = (): boolean => this.mounted && this.item === row && !this.previewOnly && !this.deferAnswer &&
      this.ownsRow() && row.version === version && row.answer === answer && !row.truncated && !row.chunkFailure;
    this.answerOwner = owner; this.paths = this.answerPaths(row).filter((path: AnswerReference) => !!path.file); this.showingFiles = false;
    this.answerText = answer; this.answerPart = ''; this.answerPicking = false; this.answerOpen = true;
  }
  private closeAnswer(): void {
    this.answerOpen = false; this.answerPicking = false; this.answerCurrent = () => false;
    this.answerText = ''; this.answerPart = ''; this.answerOwner = () => false;
    this.paths = []; this.showingFiles = false;
  }
  private answerTitle(): string {
    if (this.showingFiles) { return '答复文件'; }
    if (this.answerPicking) { return '选择文字'; }
    return this.canFork || this.paths.length ? '更多答复操作' : '消息操作';
  }
  private answerHeight(): number | string {
    if (this.showingFiles || this.answerPicking) { return '78%'; }
    return 240 + 52 * (Number(this.canFork) + Number(!!this.paths.length) - Number(!this.allowQuote));
  }
  private openPath(path: AnswerReference): void {
    if (!this.answerOpen || !this.answerCurrent() || !this.paths.includes(path) || !path.current()) {
      this.closeAnswer(); return;
    }
    this.closeAnswer();
    if (!this.showPath) { this.reference(path.row, path.span); return; }
    this.showPath(path, () => {
      this.openAnswer();
      if (this.answerOpen && this.paths.length) { this.showingFiles = true; }
    });
  }
  private answerAction(action: string): void {
    if (!this.answerOpen || !this.answerCurrent()) { this.closeAnswer(); return; }
    if (action === 'copy') { this.copy(this.answerText, '已复制答复'); this.closeAnswer(); return; }
    if (action === 'select') { this.answerPart = this.answerText; this.answerPicking = true; return; }
    if (action === 'files' && this.paths.length) {
      if (this.paths.length === 1) { this.openPath(this.paths[0]); }
      else { this.showingFiles = true; }
      return;
    }
    if (!this.answerOwner()) { this.closeAnswer(); return; }
    if (action === 'fork' && this.canFork) { this.closeAnswer(); this.fork(this.item); return; }
    const value = this.answerPicking ? this.answerPart : this.answerText;
    if (!value.trim()) {
      this.getUIContext().getPromptAction().showToast({ message: '请先选择文字' });
      return;
    }
    if (action === 'quote' && this.allowQuote && this.quote(this.item, value)) { this.closeAnswer(); }
  }
  preset: ReadingBlock | null = null;
  ownsRow: () => boolean = () => true;
  @State private blocks: ReadingBlock[] = [];
  followState: () => number = () => 0;
  motion: ReadingMotion | null = null;
  finalStart: () => number = () => -1;
  private staged: number = -1;
  private ticket: number = 0;
  private parsed: ReadingBlock[] = [];
  private shownLength: number = 0;
  private sealedEnds: number[] = [];
  private priorBlocks: ReadingBlock[] = [];
  private blockKeys: number[] = [];
  private generation: number = 0;
  private publish(blocks: ReadingBlock[]): void {
    // The parser shares only immutable blocks before a safe restart boundary.
    // Equal lengths alone cannot distinguish a table from a revised paragraph.
    this.generation++;
    for (let i = 0; i < blocks.length; i++) {
      if (blocks[i] !== this.priorBlocks[i]) { this.blockKeys[i] = this.generation; }
    }
    this.blockKeys.length = blocks.length;
    this.priorBlocks = blocks;
    this.blocks = blocks;
    if (this.item.role === 'assistant' && !this.item.completed && this.staged < 0) { this.item.admit(blocks.length); }
  }
  private paint(): void {
    this.staged = -1; this.parsed = []; this.sealedEnds = [];
    this.shownLength = this.item.text.length;
    this.publish(this.item.presentation());
  }
  private appended: (animate: boolean) => void = (animate: boolean) => {
    if (!this.ownsRow() || this.selecting) { return; }
    if (!animate || this.followState() === 0) {
      if (this.staged >= 0) { this.motion?.paragraphs.skip(); }
      else { this.paint(); }
      return;
    }
    if (this.staged >= 0) { return; }
    this.advance();
  };
  // Reuse the row's incremental fence-aware scanner. Keep only two offsets,
  // not parsed blocks or off-screen layouts. A partial tail never counts.
  private hasBacklog(): boolean {
    const known = this.parsed.length - this.staged - 1;
    if (this.item.completed) { return known >= 2; }
    while (known + this.sealedEnds.length < 2) {
      const start = this.sealedEnds.length ? this.sealedEnds[this.sealedEnds.length - 1] : this.shownLength;
      if (start >= this.item.text.length) { break; }
      const end = this.item.sealedLength(start);
      if (end <= start || !this.item.text.slice(start, end).trim()) { break; }
      this.sealedEnds.push(end);
    }
    return known + this.sealedEnds.length >= 2;
  }
  private advance(): void {
    const pace = !!this.motion && !reducedMotion();
    while (this.parsed.length <= this.priorBlocks.length) {
      if (this.item.completed) { return; }
      const end = pace && this.sealedEnds.length ? this.sealedEnds.shift()! : this.item.sealedLength(pace ? this.shownLength : -1);
      if (end <= this.shownLength) { return; }
      this.shownLength = end;
      this.parsed = this.item.sealedBlocks(end);
      // An already visible unfinished line can become a table or a heading.
      // Replace the revised block in place, never fade the line a second time.
      if (this.parsed.length <= this.priorBlocks.length) { this.publish(this.parsed); }
    }
    if (!this.motion || !pace) { this.publish(this.parsed); return; }
    this.staged = this.priorBlocks.length;
    this.ticket = this.motion.paragraphs.stage(this.getUIContext(),
      () => !this.ownsRow() || this.selecting || reducedMotion() ? 0 : this.followState(),
      () => this.item.admit(this.priorBlocks.length),
      (skip: boolean) => {
        this.staged = -1;
        if (!this.ownsRow() || this.selecting) { return; }
        if (skip) { this.paint(); } else { this.advance(); }
      }, this.hasBacklog());
    this.publish(this.parsed.slice(0, this.staged + 1));
    this.motion.paragraphs.start(this.ticket);
  }
  aboutToDisappear(): void {
    this.mounted = false;
    if (this.answerOpen) { this.closeAnswer(); }
    clearTimeout(this.copyTimer); this.copyId++;
    if (this.actionsOnly) { return; }
    this.motion?.paragraphs.detach(this.ticket);
    if (this.item.role === 'assistant') { this.item.unwatchAppend(this.appended); }
  }
  aboutToAppear(): void {
    this.mounted = true;
    if (this.actionsOnly) { return; }
    if (this.preset) { this.publish([this.preset]); }
    else if (!this.item.response) {
      if (this.item.role === 'assistant' && !this.item.completed) { this.item.watchAppend(this.appended); }
      const start = this.item.completed ? this.finalStart() : -1;
      if (start >= 0 && this.followState() !== 0 && this.motion && !reducedMotion()) {
        this.shownLength = this.item.text.length;
        this.parsed = this.item.presentation();
        this.publish(this.parsed.slice(0, start));
        this.advance();
      } else if (this.item.takeReply() && this.followState() !== 0) {
        this.item.admit(0); this.appended(true);
      }
      else { this.paint(); }
    }
    if (this.item.kind === 'contextCompaction' && this.choices) {
      this.compactionOpen = this.choices.part(this.session, this.online, this.item, 'context:' + this.item.version) === true;
    }
    if (this.item.split && !this.item.command && this.choices) {
      this.inputChoice = this.choices.part(this.session, this.online, this.item, 'input');
      this.outputChoice = this.choices.part(this.session, this.online, this.item, 'output');
    }
  }
  private partOpen(input: boolean): boolean {
    if (this.item.command) { return true; }
    return input ? (this.inputChoice ?? this.inputOpen) : (this.outputChoice ?? this.outputOpen);
  }
  private togglePart(input: boolean): void {
    const open = !this.partOpen(input);
    this.getUIContext().animateTo(Motion.timing(Motion.reveal), () => {
      if (input) { this.inputChoice = open; } else { this.outputChoice = open; }
    });
    this.choices?.choosePart(this.session, this.online, this.item, input ? 'input' : 'output', open);
  }
  @State private copied: string = '';
  private copyId: number = 0;
  private copyTimer: number = -1;
  private copy(text: string, message: string = '已复制代码'): void {
    const prompt = this.getUIContext().getPromptAction();
    const id = ++this.copyId;
    clearTimeout(this.copyTimer); this.copied = '';
    pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text))
      .then(() => {
        if (id !== this.copyId) { return; }
        prompt.showToast({ message: message });
        this.copied = message;
        this.copyTimer = setTimeout(() => { if (id === this.copyId) { this.copied = ''; } }, 1400);
      })
      .catch(() => { prompt.showToast({ message: '复制失败，请选择文字重试' }); });
  }
  @Builder
  private executionText(text: string, part: string = '') {
    if (this.codeWrap) {
      Text(text).fontSize(this.codeSize).fontFamily('monospace').lineHeight(this.line(this.codeSize))
        .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice).width('100%')
        .editMenuOptions(this.selectionMenu(text, part))
        .onTextSelectionChange((start, end) => this.selection(text, start, end))
    } else {
      Scroll() {
        Text(text).fontSize(this.codeSize).fontFamily('monospace').lineHeight(this.line(this.codeSize))
          .fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice)
          .editMenuOptions(this.selectionMenu(text, part))
          .onTextSelectionChange((start, end) => this.selection(text, start, end))
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
    }
  }
  @Builder
  private answerChoice(label: string, symbol: Resource, action: string) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.control }) {
        SymbolGlyph(symbol).fontSize(TypeScale.icon).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        Text(label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.caption)
          .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 10, right: 10 })
      .backgroundColor(Color.Transparent).accessibilityText(label).onClick(() => this.answerAction(action))
  }
  @Builder
  private answerSheet() {
    Column() {
      ComposerSheetTitle({ title: this.answerTitle(), close: () => this.closeAnswer() })
      Scroll() {
        Column() {
          if (this.showingFiles) {
            ForEach(this.paths, (path: AnswerReference) => {
              Button({ type: ButtonType.Normal }) {
                Row({ space: PageMetrics.control }) {
                  Image($r('app.media.rail_file')).width(TypeScale.icon).height(TypeScale.icon)
                    .fillColor($r('app.color.subtle')).accessibilityLevel('no')
                  Column() {
                    Text(path.title).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
                      .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
                    Text(path.label()).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                      .fontColor($r('app.color.subtle'))
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                  SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.caption)
                    .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
                }.width('100%')
              }.width('100%').constraintSize({ minHeight: PageMetrics.bar }).backgroundColor(Color.Transparent)
                .onClick(() => this.openPath(path))
            }, (_path: AnswerReference, index: number) => String(index))
          } else if (this.answerPicking) {
            Text(this.answerText).width('100%').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
              .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
              .copyOption(CopyOptions.LocalDevice).selection(0, this.answerText.length)
              .onTextSelectionChange((start: number, end: number) => {
                this.answerPart = this.selectedPart(this.answerText, start, end);
              })
              .padding(PageMetrics.control).backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
          } else {
            if (this.allowQuote) {
              this.answerChoice('引用完整答复', $r('sys.symbol.arrowshape_turn_up_left'), 'quote')
            }
            this.answerChoice(this.canFork || this.paths.length ? '复制完整答复' : '复制', $r('sys.symbol.doc_text_on_doc_text'), 'copy')
            this.answerChoice('选择文字', $r('sys.symbol.ellipsis_bubble'), 'select')
            if (this.canFork) { this.answerChoice('从答复新建分支', $r('sys.symbol.square_and_pencil'), 'fork') }
            if (this.paths.length) {
              this.answerChoice('答复文件', $r('sys.symbol.doc_text_on_doc_text'), 'files')
            }
          }
        }.width('100%').alignItems(HorizontalAlign.Start)
      }.width('100%').layoutWeight(1).align(Alignment.TopStart)
      if (this.answerPicking && this.allowQuote) {
        ActionButton({ label: '引用所选文字', action: () => this.answerAction('quote') })
      }
    }.width('100%').height('100%').padding({ left: 20, right: 20, bottom: PageMetrics.inset })
  }
  @Builder
  private commandText(text: string, part: string) {
    Column() {
      this.executionText(text, part)
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding(14).backgroundColor($r('app.color.panel')).borderRadius(16)
  }
  @Builder
  private commandPart(label: string, text: string, input: boolean) {
    Column({ space: PageMetrics.pair }) {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween,
        space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
        Button({ type: ButtonType.Normal }) {
          Row({ space: PageMetrics.pair }) {
            Text(label).fontSize(TypeScale.note).fontWeight(TypeScale.bodyWeight)
              .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).flexShrink(1)
            SymbolGlyph(this.partOpen(input) ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
              .fontSize(TypeScale.inlineIcon).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
          }
        }.backgroundColor(Color.Transparent).constraintSize({ minHeight: 48, minWidth: 48, maxWidth: '100%' })
          .accessibilityText((this.partOpen(input) ? '收起' : '展开') + label).onClick(() => this.togglePart(input))
      }.width('100%')
      if (this.partOpen(input)) { this.executionText(text, input ? 'input' : 'output') }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
  @Builder
  private codeText(block: ReadingBlock) {
    Text() {
      ForEach(block.tokens(), (part: CodePart) => {
        Span(part.text).fontFamily('monospace').fontSize(this.codeSize)
          .fontColor(part.kind === 'string' ? $r('app.color.code_string') :
            part.kind === 'keyword' ? $r('app.color.code_keyword') :
            part.kind === 'value' ? $r('app.color.code_value') :
            part.kind === 'comment' ? $r('app.color.subtle') : $r('app.color.ink'))
      }, (_part: CodePart, index: number) => String(index))
    }.fontFamily('monospace').fontSize(this.codeSize).lineHeight(this.line(this.codeSize))
      .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
      .editMenuOptions(this.selectionMenu(block.text))
      .onTextSelectionChange((start, end) => this.selection(block.text, start, end))
  }
  @Builder
  private markupBlock(block: ReadingBlock) {
    if (block.kind === 'text' && block.spans.length === 1 && block.spans[0].kind === 'image' && block.spans[0].reference &&
        !this.inlineStep && !this.previewOnly) {
      this.fileLink(block.spans[0])
    } else if (block.kind === 'code') {
      Column({ space: PageMetrics.small }) {
        if (block.preview && this.showBlock && !this.previewOnly) {
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
            ActionButton({ label: block.preview === 'math' ? '预览公式' : '预览图表', secondary: true,
              action: () => { this.showBlock?.(this.item, block); } })
            ActionButton({ label: '复制源码', secondary: true, action: () => this.copy(block.text, '已复制源码') })
          }.width('100%')
        } else {
          Row({ space: PageMetrics.pair }) {
            Text('‹/›').fontSize(TypeScale.body).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
              .accessibilityLevel('no')
            Text(languageName(block.label)).fontSize(TypeScale.note).fontWeight(TypeScale.bodyWeight).layoutWeight(1).fontColor($r('app.color.ink'))
              .wordBreak(WordBreak.BREAK_ALL)
            ReadingAction({ label: '复制代码', icon: $r('sys.symbol.doc_text_on_doc_text'),
              action: () => this.copy(block.text) })
          }.width('100%')
        }
        if (this.codeWrap) {
          Column() { this.codeText(block) }.width('100%').alignItems(HorizontalAlign.Start)
        } else {
          Scroll() { this.codeText(block) }
            .scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
            .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
        }
      }.width('100%').padding({ left: PageMetrics.control, right: PageMetrics.control, bottom: PageMetrics.control })
        .backgroundColor($r('app.color.code_surface')).borderRadius(PageMetrics.corner)
        .border({ width: 0.5, color: $r('app.color.separator') })
    } else if (block.kind === 'table') {
      this.table(block)
    } else if (block.kind === 'rule') {
      Divider().color($r('app.color.separator')).strokeWidth(1)
        .margin({ top: PageMetrics.pair, bottom: PageMetrics.pair }).accessibilityLevel('no')
    } else if (block.kind === 'list') {
      Row({ space: PageMetrics.pair }) {
        Text(block.label).fontSize(this.bodySize).lineHeight(this.line(this.bodySize)).fontColor($r('app.color.subtle'))
          .fontFeature('tnum').width(String(Math.max(1.1, block.markerWidth * 0.68) * this.bodySize) + 'fp')
          .constraintSize({ maxWidth: '36%' }).textAlign(TextAlign.End)
          .accessibilityText(block.label === '☐' ? '未完成' : block.label === '☑' ? '已完成' : block.label)
        Column() { this.prose(block) }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.alignItems(VerticalAlign.Top).padding({ left: block.indent * PageMetrics.control,
        top: 0 }).width('100%')
    } else if (block.kind === 'quote') {
      Column() { this.prose(block) }.width('100%').alignItems(HorizontalAlign.Start)
        .padding({ left: block.indent * PageMetrics.control })
    } else if (block.kind === 'heading') {
      Column() { this.prose(block) }.width('100%').alignItems(HorizontalAlign.Start)
        .padding({ top: block === this.blocks[0] ? 0 : PageMetrics.pair })
    } else {
      this.prose(block)
    }
  }
  private copyAnswer(): void {
    if (this.mounted && !this.previewOnly && !this.deferAnswer && this.item.answer && this.ownsRow()) {
      this.copy(this.item.answer, '已复制答复');
    }
  }
  @Builder
  private answerControls() {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(PageMetrics.small) } }) {
      ReadingAction({ label: '复制答复', icon: this.copied === '已复制答复' ? $r('sys.symbol.checkmark') : $r('sys.symbol.doc_text_on_doc_text'), quiet: true,
        action: () => this.copyAnswer() })
      if (!this.item.truncated && !this.item.chunkFailure) {
        Button({ type: ButtonType.Normal }) {
          MoreDots()
        }.width(PageMetrics.touch).height(PageMetrics.touch).backgroundColor(Color.Transparent)
          .accessibilityText('更多答复操作')
          .onClick(() => this.openAnswer())
          .bindSheet(this.answerOpen, this.answerSheet(), {
            height: this.answerHeight(), dragBar: true, showClose: false,
            backgroundColor: $r('app.color.paper'),
            onWillDismiss: (request: DismissSheetAction) => { this.closeAnswer(); request.dismiss(); }
          })
      }
    }.width('100%')
  }
  build() {
    if (this.actionsOnly) {
      if (!this.previewOnly && !this.deferAnswer && this.item.answer) { this.answerControls() }
    } else if (this.previewOnly && this.item.role === 'process') {
      Text('执行过程 · 正在核对').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
    } else if (this.item.role === 'session' || this.item.role === 'process') {
      Button({ type: ButtonType.Normal }) {
        Row({ space: PageMetrics.control }) {
          Text(this.item.role === 'process' ? '查看执行详情' : (this.item.text.replace(/\s+/g, ' ').trim() || '未命名对话'))
            .maxLines(this.item.role === 'session' ? 1 : undefined)
            .textOverflow({ overflow: this.item.role === 'session' ? TextOverflow.Ellipsis : TextOverflow.None })
            .fontSize(TypeScale.body).fontColor(this.item.role === 'process' ? $r('app.color.subtle') : $r('app.color.ink'))
            .wordBreak(WordBreak.BREAK_ALL).layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.inlineIcon)
            .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        }.width('100%')
      }.backgroundColor(Color.Transparent).width('100%').constraintSize({ minHeight: 48 })
        .padding({ top: PageMetrics.control, bottom: PageMetrics.control }).onClick(() => this.open(this.item))
    } else {
      Column({ space: this.item.role === 'assistant' ? PageMetrics.paragraph : PageMetrics.pair }) {
        if (this.item.response) {
          if (this.item.responseQuestion) {
            Text(this.item.responseQuestion).fontSize(this.bodySize).lineHeight(this.line(this.bodySize))
              .fontColor($r('app.color.response_prompt')).wordBreak(WordBreak.BREAK_WORD)
              .copyOption(CopyOptions.LocalDevice)
              .onTextSelectionChange((start, end) => this.selection(this.item.responseQuestion, start, end))
          }
          Text(this.item.responseAnswer || this.item.text).fontSize(this.bodySize).lineHeight(this.line(this.bodySize))
            .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD).copyOption(CopyOptions.LocalDevice)
            .onTextSelectionChange((start, end) => this.selection(this.item.responseAnswer || this.item.text, start, end))
        } else if (this.item.role === 'user' && !this.match && !this.item.truncated &&
          this.item.text.trimEnd() === 'Please implement the plan.') {
          Text('是的，执行此计划').fontSize(this.bodySize).lineHeight(this.line(this.bodySize))
            .fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice)
        } else if (this.item.role === 'user' && !this.match && this.item.text && !this.item.editedPlan() && !this.userWebsite()) {
          Text(this.item.text).fontSize(this.bodySize).lineHeight(this.line(this.bodySize))
            .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD).copyOption(CopyOptions.LocalDevice)
            .onTextSelectionChange((start, end) => this.selection(this.item.text, start, end))
        } else if (this.item.role === 'event' && this.item.kind === 'contextCompaction') {
          Column({ space: PageMetrics.small }) {
            Button({ type: ButtonType.Normal }) {
              Row({ space: PageMetrics.pair }) {
                Image($r('app.media.activity_context')).width(TypeScale.inlineIcon).height(TypeScale.inlineIcon)
                  .fillColor($r('app.color.activity_text')).accessibilityLevel('no')
                Text('上下文已自动压缩').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                  .fontColor($r('app.color.activity_text')).maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
                SymbolGlyph(this.compactionOpen ?
                  $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
                  .fontSize(TypeScale.caption).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
              }.width('100%')
            }.width('100%').padding(0).constraintSize({ minHeight: 42 })
              .backgroundColor(Color.Transparent)
              .accessibilityText((this.compactionOpen ? '收起' : '展开') +
                '上下文已自动压缩')
              .onClick(() => {
                this.protectSelection();
                this.compactionOpen = !this.compactionOpen;
                this.choices?.choosePart(this.session, this.online, this.item, 'context:' + this.item.version, this.compactionOpen);
              })
            if (this.compactionOpen) {
              Text(this.compactionDetail()).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                .fontColor($r('app.color.subtle')).padding({ left: TypeScale.inlineIcon + PageMetrics.pair })
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
        } else if (this.item.role === 'event') {
          Text(this.item.text).fontSize(this.bodySize).lineHeight(this.line(this.bodySize))
            .fontColor($r('app.color.activity_text')).wordBreak(WordBreak.BREAK_WORD)
            .copyOption(CopyOptions.LocalDevice)
            .onTextSelectionChange((start, end) => this.selection(this.item.text, start, end))
            .width('100%').constraintSize({ minHeight: PageMetrics.touch })
        } else if (this.item.kind === 'reasoning' || this.item.role === 'reasoning') {
          Text(this.item.text).fontSize(this.bodySize).lineHeight(this.line(this.bodySize))
            .wordBreak(WordBreak.BREAK_WORD).fontColor($r('app.color.ink'))
        } else if (this.item.command && !this.previewOnly) {
          if (this.item.split) {
            if (this.item.input) { this.commandText(this.item.input, 'input') }
            if (this.item.output) {
              Text('运行结果').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
              this.commandText(this.item.output, 'output')
            }
          } else if (this.item.text) {
            this.commandText(this.item.text, '')
          }
        } else if (this.item.split && !this.previewOnly) {
          if (this.item.input) { this.commandPart('输入', this.item.input, true) }
          if (this.item.output) { this.commandPart('输出', this.item.output, false) }
        } else if ((this.item.bodyRole || this.item.role) === 'activity' && !this.previewOnly) {
          if (this.item.text) { this.executionText(this.item.text) }
        } else {
          if (this.item.editedPlan()) {
            Text('执行此计划').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
          }
          ForEach(this.blocks, (block: ReadingBlock, index: number) => {
            if (this.staged === index) {
              ParagraphArrival({ motion: this.motion, ticket: this.ticket }) { this.markupBlock(block) }
            } else {
              this.markupBlock(block)
            }
          }, (_block: ReadingBlock, index: number) => String(index) + ':' + this.blockKeys[index])
        }
        ForEach(this.inlineStep ? [] : this.item.attachments, (name: string, index: number) => {
          if (this.previewOnly) {
            Text(name + ' · 暂不支持预览').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
          } else if (this.item.attachmentRefs[index]?.['onlineLabel']) {
            if (this.item.attachmentRefs[index]['desktopId'] || this.item.attachmentRefs[index]['uploadId']) {
              this.attachment(name, index)
            } else {
              Text(name + ' · 暂不支持预览').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
                .wordBreak(WordBreak.BREAK_ALL)
            }
          } else if (this.item.attachmentRefs[index]?.['version'] || this.item.attachmentRefs[index]?.['attachmentKey']) {
            this.attachment(name, index)
          } else {
            Text(name + ' · 本机暂无预览').fontSize(TypeScale.note).fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
          }
        }, (_name: string, index: number) => String(index))
        if (this.previewOnly && this.item.previewActions) {
          Row().height(PageMetrics.touch).accessibilityLevel('no')
        } else if (this.item.answer && !this.previewOnly && !this.deferAnswer) {
          this.answerControls()
        }
        if (!this.previewOnly && this.item.chunkFailure) {
          ActionButton({ label: '重新读取', secondary: true, quiet: true, action: () => this.open(this.item) })
        } else if (this.item.truncated && !this.previewOnly && !this.item.prefixContinues && !this.inlineStep) {
          if (this.item.role === 'activity' || this.item.role === 'event') {
            ActionButton({ label: '查看执行详情', secondary: true, quiet: true, action: () => this.open(this.item) })
          } else {
            if (this.online) {
              Text('正文未完整加载').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
              ActionButton({ label: '重新读取正文', secondary: true, quiet: true, action: () => this.open(this.item) })
            } else {
              Text('本机未保存完整正文').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
            }
          }
        }
        if (this.signedMessage()) {
          Text() {
            Span('by-').fontFamily('serif').fontStyle(FontStyle.Italic).fontSize(12)
            Span('碳基小模型').letterSpacing(1).fontSize(11)
          }.fontColor($r('app.color.subtle')).maxLines(1).maxFontScale(1)
            .height(14).lineHeight('14vp').textAlign(TextAlign.Start)
            .margin({ top: -PageMetrics.pair })
        }
      }.alignItems(HorizontalAlign.Start).constraintSize({ maxWidth: this.item.role === 'user' ?
          (this.item.response ? '72%' : '78%') : '100%' })
        .padding({ left: this.item.role === 'user' ? PageMetrics.group : 0, right: this.item.role === 'user' ? PageMetrics.group : 0,
          top: this.signedMessage() ? 5 : this.item.role === 'user' ? PageMetrics.control : 0,
          bottom: this.signedMessage() ? 5 : this.item.role === 'user' ? PageMetrics.control : 0 })
        .borderRadius(this.item.response ? PageMetrics.inset : PageMetrics.bubble)
        .backgroundColor(this.item.role === 'user' ? $r('app.color.user_message') : Color.Transparent)
        .margin({ top: this.preset?.kind === 'heading' ? PageMetrics.control : this.inlineStep ? 0 : PageMetrics.pair,
          bottom: this.inlineStep || this.item.role === 'user' ? 0 : ((this.item.answer && !this.deferAnswer) || this.item.previewActions) ? PageMetrics.group : PageMetrics.small })
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down && (this.selecting || this.inlineStep)) { event.stopPropagation(); }
        })
    }
  }
}
