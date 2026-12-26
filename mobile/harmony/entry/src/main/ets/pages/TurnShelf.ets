import { LengthMetrics } from '@kit.ArkUI';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
import { ReadingChange, ReadingRow } from '../services/ArchiveReader';
import { PatchLine, TurnPatch, TurnReview, TurnStep } from '../services/TurnReview';
import { ActionButton, ReadingAction } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct TurnShelf {
  @Prop @Watch('updateReview') revision: number = 0;
  @Prop @Watch('updateReview') presented: boolean = true;
  current: () => ReaderSnapshot | null = () => null;
  online: OnlineReader | null = null;
  open: () => void = () => {};
  inlineChange: (item: ReadingRow) => boolean = () => false;
  @State private review: TurnReview = new TurnReview(null);
  @State private tasks: TurnStep[] = [];
  @State private expanded: boolean = false;
  private timer: number = -1;
  private reader: OnlineReader | null = null;
  private pending: string = '';
  private identity: Object | null = null;
  private loaded: string = '';
  private generation: number = 0;
  aboutToAppear(): void { this.updateReview(); }
  aboutToDisappear(): void { this.cancel(); }
  private cancel(): void {
    this.generation++; this.pending = ''; clearTimeout(this.timer); this.reader?.cancel(); this.reader = null;
  }
  private updateReview(): void {
    const proof = this.current(), review = new TurnReview(proof);
    if (!this.presented) { this.cancel(); return; }
    if (review.scope !== this.review.scope || proof?.binding !== this.identity) {
      this.expanded = false; this.loaded = ''; this.tasks = [];
    }
    this.review = review;
    const repeated = !!proof && proof.binding === this.identity && this.pending === review.planKey;
    this.identity = proof?.binding || null;
    if (repeated) { return; }
    this.cancel();
    if (!proof || !this.online || !review.sources.length) { this.loaded = ''; this.tasks = []; return; }
    if (this.loaded === review.planKey) { return; }
    const ticket = this.generation;
    // Coalesce streaming updates. No passive request for a patch, terminal,
    // ordinary tool body or a previous turn is made here.
    this.pending = review.planKey;
    this.timer = setTimeout(() => {
      const latest = this.current();
      if (latest && latest.binding === this.identity && new TurnReview(latest).planKey === review.planKey) {
        this.loadTasks(review, latest, ticket);
      } else if (ticket === this.generation) { this.pending = ''; }
    }, 320);
  }
  private async loadTasks(review: TurnReview, proof: ReaderSnapshot, ticket: number): Promise<void> {
    const active = (): boolean => {
      const latest = this.current();
      return this.presented && ticket === this.generation && !!latest && latest.binding === proof.binding &&
        !latest.denied && !proof.denied && new TurnReview(latest).planKey === review.planKey;
    };
    if (!this.online || !active()) { return; }
    const reader = this.online.projectReader(); this.reader = reader;
    try {
      const tasks = await review.tasks(proof, reader, active);
      if (!active()) { return; }
      this.tasks = tasks; this.loaded = review.planKey;
      if (!tasks.length) { this.expanded = false; }
    } catch {
      if (active()) { this.tasks = []; this.loaded = ''; }
    } finally { if (this.reader === reader) { this.reader = null; this.pending = ''; } }
  }
  private done(): number { return this.tasks.filter((item: TurnStep) => item.status === 'completed').length; }
  private needsChangeButton(): boolean {
    return !!this.review.change && !this.inlineChange(this.review.change);
  }
  private showChanges(): void {
    const proof = this.current();
    if (this.presented && proof && proof.binding === this.identity && this.needsChangeButton() && this.review.patchKey &&
        new TurnReview(proof).patchKey === this.review.patchKey) { this.open(); }
  }
  build() {
    if (this.tasks.length || this.needsChangeButton()) {
      Column() {
        Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween,
          space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
          if (this.tasks.length) {
            Button({ type: ButtonType.Normal }) {
              Row({ space: PageMetrics.pair }) {
                SymbolGlyph($r('sys.symbol.list_bullet')).fontSize(TypeScale.inlineIcon)
                  .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
                Text('任务 ' + this.done() + '/' + this.tasks.length).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                  .fontFeature('tnum').fontColor($r('app.color.ink')).flexShrink(1).wordBreak(WordBreak.BREAK_ALL)
                SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
                  .fontSize(12).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
              }.constraintSize({ maxWidth: '100%' })
            }.constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch, maxWidth: '100%' })
              .backgroundColor(Color.Transparent).padding(PageMetrics.pair).borderRadius(PageMetrics.corner)
              .accessibilityText((this.expanded ? '收起' : '展开') + '本轮任务，已完成 ' + this.done() + ' 项，共 ' + this.tasks.length + ' 项')
              .onClick(() => { this.expanded = !this.expanded; })
          }
          if (this.needsChangeButton()) {
            Button({ type: ButtonType.Normal }) {
              Text() {
                Span(this.review.files.length + ' 个文件  ').fontColor($r('app.color.ink'))
                Span('+' + this.review.added).fontColor($r('app.color.diff_add'))
                Span('  −' + this.review.removed).fontColor($r('app.color.danger'))
              }.fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontFeature('tnum').wordBreak(WordBreak.BREAK_ALL)
            }.constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch, maxWidth: '100%' })
              .padding(PageMetrics.pair).backgroundColor(Color.Transparent).borderRadius(PageMetrics.corner)
              .accessibilityText('查看本轮' + this.review.basis() + '，' + this.review.files.length + ' 个文件，增加 ' +
                this.review.added + ' 行，删除 ' + this.review.removed + ' 行')
              .onClick(() => this.showChanges())
          }
        }.width('100%')
        if (this.expanded && this.tasks.length) {
          Scroll() {
            Column({ space: PageMetrics.pair }) {
              ForEach(this.tasks, (task: TurnStep) => {
                Row({ space: PageMetrics.pair }) {
                  SymbolGlyph(task.status === 'completed' ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
                    .fontSize(TypeScale.inlineIcon).margin({ top: PageMetrics.small }).accessibilityLevel('no')
                    .fontColor([task.status === 'in_progress' ? $r('app.color.accent') : $r('app.color.subtle')])
                  Text((task.status === 'in_progress' ? '进行中 · ' : '') + task.text).fontSize(TypeScale.note)
                    .fontColor(task.status === 'completed' ? $r('app.color.subtle') : $r('app.color.ink'))
                    .lineHeight(TypeScale.noteLine).layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
                    .decoration({ type: task.status === 'completed' ? TextDecorationType.LineThrough : TextDecorationType.None })
                }.alignItems(VerticalAlign.Top).width('100%').accessibilityGroup(true).accessibilityText(task.label() + '，' + task.text)
              }, (task: TurnStep, i: number) => JSON.stringify([i, task.status, task.text]))
            }.width('100%').padding({ left: PageMetrics.pair, right: PageMetrics.pair, bottom: PageMetrics.control })
          }.width('100%').constraintSize({ maxHeight: 132 }).align(Alignment.TopStart)
        }
      }.width('100%').constraintSize({ maxWidth: PageMetrics.column })
        .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
    }
  }
}

class PatchRows implements IDataSource {
  private listeners: DataChangeListener[] = [];
  private lines: PatchLine[] = [];
  totalCount(): number { return this.lines.length; }
  getData(index: number): PatchLine { return this.lines[index]; }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) { this.listeners.push(listener); }
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }
  update(lines: PatchLine[]): void {
    this.lines = lines;
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded());
  }
}

@Component
export struct TurnDiffPanel {
  @Prop @Watch('reconcile') revision: number = 0;
  @Prop @Watch('reconcile') presented: boolean = true;
  current: () => ReaderSnapshot | null = () => null;
  online: OnlineReader | null = null;
  close: () => void = () => {};
  @State private review: TurnReview = new TurnReview(null);
  @State private selected: number = -1;
  @State private busy: boolean = false;
  @State private more: boolean = false;
  @State private error: string = '';
  private identity: Object | null = null;
  private generation: number = 0;
  private reader: OnlineReader | null = null;
  private rows: PatchRows = new PatchRows();
  private patch: TurnPatch = new TurnPatch();
  private scroller: Scroller = new Scroller();
  aboutToAppear(): void {
    const proof = this.current();
    this.review = new TurnReview(proof);
    this.identity = proof?.binding || null;
    if (!this.review.change) { this.error = '本轮记录已更新，请返回核对'; }
  }
  aboutToDisappear(): void { this.cancel(); }
  private cancel(): void {
    this.generation++; this.reader?.cancel(); this.reader = null; this.busy = false;
  }
  private valid(proof: ReaderSnapshot | null): boolean {
    return !!proof && this.presented && this.identity === proof.binding && !!this.review.patchKey &&
      new TurnReview(proof).patchKey === this.review.patchKey;
  }
  private reconcile(): void {
    if (!this.presented) {
      if (this.busy) { this.error = '读取已暂停'; }
      this.cancel(); return;
    }
    if (this.valid(this.current())) { return; }
    this.cancel(); this.review = new TurnReview(null); this.rows.update([]); this.selected = -1;
    this.patch = new TurnPatch(); this.more = false; this.error = '本轮记录已更新，请返回核对';
  }
  private toggle(index: number): void {
    if (!this.valid(this.current()) || index < 0 || index >= this.review.files.length) { return; }
    this.cancel(); this.error = ''; this.more = false;
    this.patch = new TurnPatch(); this.rows.update([]);
    this.selected = this.selected === index ? -1 : index;
    if (this.selected >= 0) {
      this.scroller.scrollToIndex(index, false, ScrollAlign.START);
      this.load();
    }
  }
  private async load(): Promise<void> {
    const proof = this.current(), row = this.review.change, index = this.selected;
    if (!this.online || !proof || !row || this.busy || index < 0 || this.patch.next < 0 || !this.valid(proof)) { return; }
    const reader = this.online.projectReader(), ticket = ++this.generation;
    this.reader = reader; this.busy = true; this.error = '';
    try {
      const wire = await reader.turnPatch(proof, row.key, row.version, index, this.patch.next);
      if (this.generation !== ticket || !this.valid(this.current())) { return; }
      const accepted = this.patch.accept(wire, row, index);
      if (!accepted && !this.patch.limited) { this.error = '无法核对文件差异，请重试'; return; }
      if (accepted) { this.rows.update(this.patch.lines); }
      this.more = this.patch.next >= 0;
      if (this.patch.limited) { this.error = '补丁超过阅读上限，完整差异请在电脑上查看'; }
      else if (!this.more && !this.patch.lines.length) { this.error = '本轮未保存此文件的文本差异'; }
    } catch {
      if (ticket === this.generation) { this.error = '暂时无法读取差异，请重试'; }
    } finally {
      if (ticket === this.generation) { this.busy = false; this.reader = null; }
    }
  }
  private showSummary(index: number): void {
    if (this.busy || !this.error || this.patch.next >= 0 || this.selected !== index || !this.valid(this.current())) { return; }
    this.toggle(index); this.scroller.scrollToIndex(0, false, ScrollAlign.START);
  }
  @Builder
  private file(file: ReadingChange, index: number) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.pair }) {
        SymbolGlyph(this.selected === index ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
          .fontSize(12).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        Text(file.path).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).wordBreak(WordBreak.BREAK_ALL)
          .fontWeight(this.selected === index ? TypeScale.bodyWeight : FontWeight.Regular)
          .fontColor($r('app.color.ink')).layoutWeight(1)
        Text() {
          Span('+' + file.added).fontColor($r('app.color.diff_add'))
          Span('  −' + file.removed).fontColor($r('app.color.danger'))
        }.fontSize(TypeScale.note).fontFeature('tnum').constraintSize({ maxWidth: '38%' }).wordBreak(WordBreak.BREAK_ALL)
      }.width('100%')
    }.constraintSize({ minHeight: PageMetrics.touch }).width('100%').padding(PageMetrics.pair)
      .backgroundColor(this.selected === index ? $r('app.color.panel') : Color.Transparent)
      .borderRadius(PageMetrics.corner).onClick(() => this.toggle(index))
      .accessibilityText((this.selected === index ? '收起' : '展开') + file.path + '，增加 ' + file.added + ' 行，删除 ' + file.removed + ' 行')
  }
  @Builder
  private line(line: PatchLine) {
    Row({ space: PageMetrics.pair }) {
      Text(line.before ? String(line.before) : '').fontSize(TypeScale.caption).fontFamily('monospace')
        .lineHeight(TypeScale.noteLine).textAlign(TextAlign.End).width('14%').fontColor($r('app.color.subtle'))
      Text(line.after ? String(line.after) : '').fontSize(TypeScale.caption).fontFamily('monospace')
        .lineHeight(TypeScale.noteLine).textAlign(TextAlign.End).width('14%').fontColor($r('app.color.subtle'))
      Text(line.text).fontSize(TypeScale.note).fontFamily('monospace').lineHeight(TypeScale.noteLine)
        .copyOption(CopyOptions.LocalDevice).layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
        .fontColor(line.kind === 'add' ? $r('app.color.diff_add') : line.kind === 'remove' ? $r('app.color.danger') :
          line.kind === 'header' ? $r('app.color.accent') : $r('app.color.ink'))
    }.alignItems(VerticalAlign.Top).width('100%')
      .backgroundColor(line.kind === 'header' ? $r('app.color.panel') : Color.Transparent)
  }
  build() {
    Column() {
      Row({ space: PageMetrics.pair }) {
        Column() {
          Text('本轮变更').fontSize(TypeScale.conversationTitle).lineHeight(TypeScale.headerLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
          if (this.review.change) {
            Text(this.review.basis() + ' · ' + this.review.files.length + ' 个文件  +' + this.review.added + '  −' + this.review.removed)
              .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontFeature('tnum').fontColor($r('app.color.subtle'))
              .wordBreak(WordBreak.BREAK_ALL)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        ReadingAction({ label: '关闭本轮变更', icon: $r('sys.symbol.xmark'), action: () => { this.cancel(); this.close(); } })
      }.width('100%').padding(PageMetrics.control)
      Divider().color($r('app.color.separator'))
      List({ scroller: this.scroller }) {
        if (!this.review.change && this.error) {
          ListItem() { Text(this.error).fontSize(TypeScale.body).fontColor($r('app.color.subtle')).padding(PageMetrics.group) }
        }
        ForEach(this.review.files, (file: ReadingChange, index: number) => {
          ListItem() { this.file(file, index) }
          if (this.selected === index) {
            LazyForEach(this.rows, (line: PatchLine) => {
              ListItem() { this.line(line) }
            }, (_line: PatchLine, i: number) => String(index) + '-' + String(i))
            ListItem() {
              Column() {
                if (this.busy) {
                  LoadingProgress().width(24).height(24).margin(PageMetrics.control).color($r('app.color.accent'))
                } else {
                  if (this.error) {
                    Text(this.error).fontColor($r('app.color.subtle')).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).padding(PageMetrics.pair)
                  }
                  if (this.error && this.patch.next < 0) {
                    ActionButton({ label: '查看变更摘要', secondary: true, action: () => this.showSummary(index) })
                  } else if (this.more || (this.error && this.patch.next >= 0)) {
                    ActionButton({ label: this.error ? '重试' : '继续读取差异', secondary: true, action: () => { this.load(); } })
                  }
                }
              }.width('100%')
            }
          }
        }, (_file: ReadingChange, i: number) => String(i))
      }.layoutWeight(1).width('100%').padding({ left: PageMetrics.control, right: PageMetrics.control })
    }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
}
