import { ParagraphArrival, reducedMotion } from './MessageArrival';
import { ReadingMotion } from './ReadingMotion';
import { Motion } from './Motion';
import { CodePart, languageName } from '../services/ReadingCode';
import { ReadingThumbnail } from './ReadingThumbnail';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
import { LengthMetrics } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { ProcessChoices, ReadingBlock, ReadingRow, ReadingSpan, readingMatch } from '../services/ArchiveReader';
import { PageMetrics, TypeScale } from './TypeScale';
import { ActionButton, ReadingAction } from './ActionButton';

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
  @Prop bodySize: number = 17;
  @Prop codeSize: number = 15;
  @Prop leading: number = 1.65;
  private line(size: number): string { return String(Math.round(size * this.leading * 10) / 10) + 'fp'; }
  private headingSize(block: ReadingBlock): number {
    if (block.kind !== 'heading') { return this.bodySize; }
    return this.bodySize + (block.label.length <= 1 ? 5 : block.label.length === 2 ? 3 : 1);
  }
  private proseLine(block: ReadingBlock): string {
    const size = this.headingSize(block);
    return this.line(this.codeSize > size && block.spans.some((span: ReadingSpan) => span.kind === 'code') ?
      this.codeSize : size);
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
          ForEach(readingMatch(span.text, this.match), (part: string, index: number) => {
            if (span.reference && !this.previewOnly && !this.inlineStep) {
              Span(part).fontSize(this.headingSize(block)).fontColor($r('app.color.link'))
                .fontWeight(FontWeight.Regular)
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
      .onTextSelectionChange((start, end) => this.selection(block.visible, start, end))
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
                    if (span.reference && !this.previewOnly && !this.inlineStep) {
                      Span(span.text).fontSize(this.bodySize).fontColor($r('app.color.link'))
                        .decoration({ type: TextDecorationType.Underline }).onClick(() => this.reference(this.item, span))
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
                .onTextSelectionChange((start, end) => this.selection(cell.visible, start, end))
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
  quote: (item: ReadingRow, text: string) => void = () => {};
  @State selected: string = '';
  @State selecting: boolean = false;
  protectSelection: () => void = () => {};
  private selection(text: string, start: number, end: number): void {
    this.selecting = start >= 0 && end > start && end <= text.length;
    if (this.selecting) { this.protectSelection(); }
    if (!this.selecting && !this.preset && (this.item.text.length > this.shownLength ||
        this.parsed.length > this.priorBlocks.length)) { this.paint(); }
    this.selected = this.selecting && this.allowQuote && this.item.role === 'assistant' ? text.slice(start, end) : '';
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
    this.staged = -1; this.parsed = [];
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
  private advance(): void {
    const pace = !!this.motion && !reducedMotion();
    while (this.parsed.length <= this.priorBlocks.length) {
      if (this.item.completed) { return; }
      const end = this.item.sealedLength(pace ? this.shownLength : -1);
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
      });
    this.publish(this.parsed.slice(0, this.staged + 1));
    this.motion.paragraphs.start(this.ticket);
  }
  aboutToDisappear(): void {
    clearTimeout(this.copyTimer); this.copyId++;
    this.motion?.paragraphs.detach(this.ticket);
    if (this.item.role === 'assistant') { this.item.unwatchAppend(this.appended); }
  }
  aboutToAppear(): void {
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
    if (this.item.split && this.choices) {
      this.inputChoice = this.choices.part(this.session, this.online, this.item, 'input');
      this.outputChoice = this.choices.part(this.session, this.online, this.item, 'output');
    }
  }
  private partOpen(input: boolean): boolean {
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
  private executionText(text: string) {
    if (this.codeWrap) {
      Text(text).fontSize(this.codeSize).fontFamily('monospace').lineHeight(this.line(this.codeSize))
        .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice).width('100%')
    } else {
      Scroll() {
        Text(text).fontSize(this.codeSize).fontFamily('monospace').lineHeight(this.line(this.codeSize))
          .fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice)
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
    }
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
        ReadingAction({ label: '复制' + label, caption: this.copied === '已复制' + label ? '已复制' : '复制', icon: this.copied === '已复制' + label ? $r('sys.symbol.checkmark') : $r('sys.symbol.doc_text_on_doc_text'), action: () => this.copy(text, '已复制' + label) })
      }.width('100%')
      if (this.partOpen(input)) { this.executionText(text) }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
  @Builder
  private markupBlock(block: ReadingBlock) {
    if (block.kind === 'text' && block.spans.length === 1 && block.spans[0].reference &&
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
        Scroll() {
          Text() {
            ForEach(block.tokens(), (part: CodePart) => {
              Span(part.text).fontFamily('monospace').fontSize(this.codeSize)
                .fontColor(part.kind === 'string' ? $r('app.color.code_string') :
                  part.kind === 'keyword' ? $r('app.color.code_keyword') :
                  part.kind === 'value' ? $r('app.color.code_value') :
                  part.kind === 'comment' ? $r('app.color.subtle') : $r('app.color.ink'))
            }, (_part: CodePart, index: number) => String(index))
          }.fontFamily('monospace').fontSize(this.codeSize).lineHeight(this.line(this.codeSize))
            .fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice)
            .onTextSelectionChange((start, end) => this.selection(block.text, start, end))
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
          .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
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
  build() {
    if (this.previewOnly && this.item.role === 'process') {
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
        } else if (this.item.role === 'user' && !this.match && this.item.text && !this.item.editedPlan()) {
          Text(this.item.text).fontSize(this.bodySize).lineHeight(this.line(this.bodySize))
            .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD).copyOption(CopyOptions.LocalDevice)
            .onTextSelectionChange((start, end) => this.selection(this.item.text, start, end))
        } else if (this.item.role === 'event') {
          Row({ space: PageMetrics.pair }) {
            if (this.item.kind === 'contextCompaction') {
              Image($r('app.media.activity_context')).width(TypeScale.inlineIcon).height(TypeScale.inlineIcon)
                .fillColor($r('app.color.activity_text')).accessibilityLevel('no')
            }
            Text(this.item.kind === 'contextCompaction' && this.item.text === '已整理上下文' ?
              '上下文已自动压缩' : this.item.text).fontSize(this.bodySize).lineHeight(this.line(this.bodySize))
              .fontColor($r('app.color.activity_text')).wordBreak(WordBreak.BREAK_WORD).copyOption(CopyOptions.LocalDevice)
              .flexShrink(1)
          }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
        } else if (this.item.split && !this.previewOnly) {
          if (this.item.input) { this.commandPart(this.item.command ? '命令' : '输入', this.item.input, true) }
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
        } else if (this.item.answer && !this.previewOnly) {
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(PageMetrics.small) } }) {
            ReadingAction({ label: '复制答复', icon: this.copied === '已复制答复' ? $r('sys.symbol.checkmark') : $r('sys.symbol.doc_text_on_doc_text'), quiet: true,
              action: () => this.copy(this.item.answer, '已复制答复') })
            if (this.allowQuote && !this.selected) {
              Button({ type: ButtonType.Normal }) {
                Row({ space: 3 }) {
                  ForEach([0, 1, 2], (_dot: number) => {
                    Row().width(3).height(3).borderRadius(2).backgroundColor($r('app.color.subtle'))
                  })
                }.accessibilityLevel('no')
              }.width(PageMetrics.touch).height(PageMetrics.touch).backgroundColor(Color.Transparent)
                .accessibilityText('更多答复操作')
                .bindMenu([{ value: '引用完整答复', action: () => { this.quote(this.item, this.item.answer); } }])
            }
          }.width('100%')
        } else if (this.item.command && !this.item.split && !this.item.pagedActivity && this.item.text && !this.item.truncated) {
          ActionButton({ label: '复制内容', secondary: true, action: () => this.copy(this.item.text, '已复制内容') })
        }
        if (this.allowQuote && this.selected.trim()) {
          ReadingAction({ label: '引用所选文字', caption: '引用所选文字', icon: $r('sys.symbol.arrowshape_turn_up_left'),
            action: () => { this.quote(this.item, this.selected); this.selected = ''; } })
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
      }.alignItems(HorizontalAlign.Start).constraintSize({ maxWidth: this.item.role === 'user' ?
          (this.item.response ? '72%' : '78%') : '100%' })
        .padding({ left: this.item.role === 'user' ? PageMetrics.group : 0, right: this.item.role === 'user' ? PageMetrics.group : 0,
          top: this.item.role === 'user' ? PageMetrics.control : 0, bottom: this.item.role === 'user' ? PageMetrics.control : 0 })
        .borderRadius(this.item.response ? PageMetrics.inset : PageMetrics.bubble)
        .backgroundColor(this.item.role === 'user' ? $r('app.color.user_message') : Color.Transparent)
        .margin({ top: this.preset?.kind === 'heading' ? PageMetrics.control : this.inlineStep ? 0 : PageMetrics.pair,
          bottom: this.inlineStep || this.item.role === 'user' ? 0 : (this.item.answer || this.item.previewActions) ? PageMetrics.group : PageMetrics.small })
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down && (this.selecting || this.inlineStep)) { event.stopPropagation(); }
        })
    }
  }
}
