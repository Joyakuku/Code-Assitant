import { Motion } from './Motion';
import { ArchiveObject } from '../services/OfflineArchive';
import { ProcessChoices, ReadingRow, ReadingChange, ProcessStepGroup, groupProcessSteps, processSummary, visibleProcessSteps } from '../services/ArchiveReader';
import { ActionButton } from './ActionButton';
import { TypeScale, PageMetrics } from './TypeScale';
import { ReadingMessage } from './ReadingMessage';

@Component
export struct ReadingProcess {
  item: ReadingRow = new ReadingRow({});
  section: boolean = false;
  onDisclosure: (open: boolean) => void = () => {};
  @BuilderParam sectionContent: (part: ReadingRow, owner: ReadingRow | null, current: () => ReadingRow | null) => void;
  @State sectionKeys: string[] = [];
  watch: (listener: (row: ReadingRow) => void) => () => void = () => () => {};
  private stopWatching: () => void = () => {};
  private parts: Map<string, ReadingRow> = new Map();
  private prose: Map<string, ReadingRow> = new Map();
  private cellId: number = 0;
  private pendingIds: Map<ReadingRow, string> = new Map();
  @State private header: string = '';
  private syncHeader(): void {
    const row = this.item;
    this.header = row.alert || (row.count && row.count === row.reasoningCount ? 'thinking' :
      row.ended ? 'ended' : 'running');
    this.summaryLabel = row.activityLabel;
  }
  @State private verifiedText: boolean = false;
  private plain(part: ReadingRow): boolean {
    return part.role === 'assistant' && part.phase === 'commentary' && !!part.key && !!part.text &&
      part.turn === this.item.turn && !part.response && !part.truncated && !part.answer && !part.original &&
      !part.files.length && !part.attachments.length && !part.attachmentRefs.length && !part.bodyChunks.length &&
      !part.bodyRole && !part.previewActions && !part.changes.length && !part.turnError &&
      !part.command && !part.split && !part.toolName && !part.activityType && !part.commandActions.length &&
      !part.text.includes('](') && !part.text.includes(':codex-file-citation{') &&
      !/(?:\x60{3}|~{3}|\$\$|\\\[)/.test(part.text);
  }
  private currentText(key: string): ReadingRow | null {
    if (!this.verifiedText || this.item.pendingSections.length) { return null; }
    const shown = this.parts.get(key);
    if (!shown) { return null; }
    return this.item.sections.find((part: ReadingRow) => part.key === shown.key && part.turn === shown.turn &&
      part.version === shown.version && part.text === shown.text && this.plain(part)) || null;
  }
  private project(): void {
    const owner = this.item;
    this.parts.clear();
    const pending = !!owner.pendingSections.length;
    this.verifiedText = !pending;
    const prose = new Map<string, ReadingRow>();
    const pendingIds = new Map<ReadingRow, string>();
    for (const part of pending ? owner.pendingSections : owner.sections) {
      // Keep a display-only row, never a former owner's handlers, cursors or
      // file grants. A fresh scope, version or even a same-length edit gets
      // a new cell. Neither the text nor a server-wide revision is a UI key.
      if (this.plain(part)) {
        const scope = JSON.stringify([this.session, this.online, owner.turn, owner.key, part.key, part.version]);
        let display = this.prose.get(scope);
        if (!display || display.text !== part.text) {
          display = new ReadingRow({ 'role': 'assistant', 'phase': 'commentary', 'turnId': part.turn,
            'key': part.key, 'version': part.version, 'text': part.text } as ArchiveObject);
          display.renderId = ++this.cellId;
        }
        prose.set(scope, display);
        this.parts.set('prose:' + String(display.renderId), display);
        continue;
      }
      const header = part.role === 'process' && (pending || !!part.inlineSteps.length);
      // A pending preview can keep its own display-only object. Actual file
      // and detail actions must always bind to the newly verified owner.
      const key = header ? JSON.stringify([part.role, part.key, part.alert]) :
        (pending && this.pendingIds.get(part)) || 'bound:' + String(++this.cellId);
      if (pending && !header) { pendingIds.set(part, key); }
      this.parts.set(key, part);
    }
    this.pendingIds = pendingIds;
    this.prose = prose;
    const keys = Array.from(this.parts.keys());
    if (keys.length !== this.sectionKeys.length || keys.some((key: string, i: number) => key !== this.sectionKeys[i])) {
      this.sectionKeys = keys;
    }
  }
  private rebind(owner: ReadingRow): void {
    if (this.section) {
      const key = this.item.key;
      const part = (owner.pendingSections.length ? owner.pendingSections : owner.sections)
        .find((row: ReadingRow) => row.role === 'process' && row.key === key);
      if (!part || part === this.item) { return; }
      this.discard();
      this.item = part; this.syncHeader();
      if (this.revealed && part.inlineSteps.length) { this.load(); }
      return;
    }
    if (this.item === owner) {
      if (owner.sections.length) { this.project(); }
      return;
    }
    this.discard(); this.inspected = false; this.retries = 0; this.manual = false;
    this.item = owner; this.syncHeader(); this.project();
    this.expanded = this.revealed || this.turnOpen || this.choices.expanded(this.session, this.online, owner, this.processDefault);
    if (this.visible) { this.load(); }
  }
  session: string = '';
  online: boolean = false;
  choices: ProcessChoices = new ProcessChoices();
  @Prop turnOpen: boolean = false;
  protectSelection: () => void = () => {};
  @State groups: ProcessStepGroup[] = [];
  @State needsFullRecord: boolean = false;
  @State summaryLabel: string = '';
  @State filtered: boolean = false;
  @Prop @Watch('defaultsChanged') processDefault: string = 'auto';
  @Prop inputOpen: boolean = true;
  @Prop outputOpen: boolean = true;
  @Prop codeWrap: boolean = true;
  @Prop limit: number = 180;
  @Prop codeSize: number = 15;
  @Prop bodySize: number = 17;
  @Prop leading: number = 1.65;
  read: (row: ReadingRow, register: (cancel: () => void) => void) => Promise<ReadingRow[]> = async () => [];
  show: (row: ReadingRow) => void = () => {};
  // Reading a mixed segment discovers public commentary. It does not
  // authorize displaying a command, its output or a reasoning summary.
  @State revealed: boolean = false;
  @State expanded: boolean = false;
  private retries: number = 0;
  @State steps: ReadingRow[] = [];
  @State waiting: boolean = false;
  @State unavailable: boolean = false;
  @State contentHeight: number = 0;
  private visible: boolean = false;
  private pending: number = -1;
  private manual: boolean = false;
  private revision: number = 0;
  private cancel: () => void = () => {};
  aboutToAppear(): void {
    this.project();
    this.syncHeader();
    this.stopWatching = this.watch((owner: ReadingRow) => this.rebind(owner));
    this.revealed = this.choices.part(this.session, this.online, this.item, 'activity') === true;
    this.expanded = this.revealed || this.turnOpen || this.choices.expanded(this.session, this.online, this.item, this.processDefault);
  }
  private defaultsChanged(): void {
    const open = this.revealed || this.turnOpen || this.choices.expanded(this.session, this.online, this.item, this.processDefault);
    if (this.expanded === open) { return; }
    this.expanded = open;
    if (open) { this.load(); } else { this.discard(); }
  }
  aboutToDisappear(): void {
    this.stopWatching(); this.visible = false; this.parts.clear(); this.prose.clear(); this.pendingIds.clear(); this.discard();
  }
  private discard(): void {
    if (this.pending !== -1) { clearTimeout(this.pending); this.pending = -1; }
    this.revision++; this.cancel(); this.cancel = () => {};
    this.steps = []; this.groups = []; this.summaryLabel = ''; this.needsFullRecord = false; this.filtered = false; this.contentHeight = 0; this.waiting = false; this.unavailable = false;
  }
  private reveal(): void {
    this.protectSelection();
    this.revealed = !this.revealed;
    this.onDisclosure(this.revealed);
    this.choices.choosePart(this.session, this.online, this.item, 'activity', this.revealed);
    if (!this.revealed) {
      // A background lookup may still be discovering public commentary.
      // Only stop detail-only work when its disclosure is closed.
      if (this.item.stepsOnly || this.item.count === this.item.reasoningCount || this.inspected) {
        if (this.waiting || this.pending !== -1) { this.discard(); }
      }
      return;
    }
    this.retry();
  }
  private retry(): void {
    if (this.pending !== -1) { clearTimeout(this.pending); this.pending = -1; this.waiting = false; }
    if (this.waiting || this.steps.length || this.filtered) { return; }
    this.manual = true; this.expanded = true; this.unavailable = false;
    this.retries = 0; this.load();
  }
  private inspected: boolean = false;
  private async load(): Promise<void> {
    if (this.item.sections.length || (this.section && (!this.item.inlineSteps.length || !this.revealed))) { return; }
    const local = this.item.inlineSteps;
    // The current page already contains every public paragraph. Resolving
    // a collapsed group would only fetch hidden tool payloads again.
    if (this.item.stepsOnly && !this.revealed && !this.manual) { return; }
    if (!this.revealed && !this.manual && this.item.count > 0 && this.item.count === this.item.reasoningCount) { return; }
    const mixed = !this.inspected && this.item.count > 0 && this.item.count !== this.item.reasoningCount && !local?.length;
    if (!this.visible || (!this.expanded && !mixed && !local?.length) || this.waiting || this.steps.length || this.filtered || this.unavailable) { return; }
    if (!local?.length && this.online && !this.manual && !this.item.alert && !this.item.ended) {
      const delay = this.choices.delay(this.session, this.item, Date.now());
      if (delay > 0) {
        this.waiting = true;
        this.pending = setTimeout(() => {
          this.pending = -1; this.waiting = false; this.load();
        }, delay);
        return;
      }
    }
    if (!local?.length && this.online) { this.choices.started(this.session, this.item, Date.now()); }
    this.manual = false;
    const revision = ++this.revision;
    this.waiting = true;
    try {
      const rows = local?.length ? local : await this.read(this.item, (cancel: () => void) => { this.cancel = cancel; });
      if (revision !== this.revision || this.item.sections?.length) { return; }
      this.inspected = true;
      if (!this.revealed && !this.expanded && this.item.laterQuestion && !local?.length && rows.length) { return; }
      // Bound the inline view. The independent full reader keeps both cursors,
      // attachment previews, body chunks and the original source ordering.
      const end = !this.item.ended && this.online;
      const visible = visibleProcessSteps(rows);
      this.filtered = !!rows.length && !visible.length;
      this.steps = end ? visible.slice(-6) : visible.slice(0, 6);
      const groups = groupProcessSteps(visible);
      this.summaryLabel = groups.length ? processSummary(groups, this.item.ended) : '';
      if (groups.length) { this.item.activityLabel = this.summaryLabel; }
      // Keep recent groups and every alert. Group expansion still has the
      // original commands and their independent input/output choices.
      this.groups = this.turnOpen ? groups : groups.filter((group: ProcessStepGroup, index: number) =>
        (end ? index >= groups.length - 6 : index < 6) || group.rows.some((row: ReadingRow) =>
          !!this.status(row) || !!row.alert || row.role === 'error'));
      this.unavailable = !rows.length;
      this.needsFullRecord = this.item.count > rows.length || groups.length > this.groups.length;
    } catch { if (revision === this.revision) { this.unavailable = true; } }
    finally {
      if (revision === this.revision) {
        this.waiting = false;
        if (this.unavailable && this.online && this.visible && this.retries < 2 && !this.item.sections?.length) {
          this.pending = setTimeout(() => {
            this.pending = -1; this.unavailable = false; this.inspected = false; this.load();
          }, ++this.retries * 650);
        }
      }
    }
  }
  private summary(): string {
    if (this.header === 'approval') { return '审批记录'; }
    if (this.header === 'failed') { return '执行记录 · 有失败步骤'; }
    if (this.header === 'thinking') { return '思考摘要'; }
    if (this.header !== 'running' && this.header !== 'ended') { return '执行记录 · 状态待核对'; }
    return this.summaryLabel || this.item.activityLabel || (this.header === 'ended' ? '执行记录' : '执行过程');
  }
  private status(row: ReadingRow): string {
    if (['failed', 'error', 'errored'].includes(row.status)) { return '执行失败'; }
    if (['pendingApproval', 'waitingForApproval'].includes(row.status)) { return '审批记录'; }
    return '';
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      if (this.sectionKeys.length) {
        ForEach(this.sectionKeys, (key: string) => {
          if (key.startsWith('prose:')) {
            this.sectionContent(this.parts.get(key)!, null, () => this.currentText(key))
          } else {
            this.sectionContent(this.parts.get(key)!, this.item, () => null)
          }
        }, (key: string) => key)
        if (this.unavailable && this.pending === -1) {
          StepLink({ label: '重新读取', show: () => this.retry() })
        }
      } else {
        Button({ type: ButtonType.Normal }) {
          Row({ space: PageMetrics.pair }) {
            Image(this.header === 'thinking' ? $r('app.media.activity_pause') : $r('app.media.activity_command'))
              .width(TypeScale.inlineIcon).height(TypeScale.inlineIcon)
              .fillColor($r('app.color.activity_text')).accessibilityLevel('no')
            Text(this.summary()).fontSize(this.bodySize).lineHeight(String(this.bodySize * this.leading) + 'fp')
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
              .fontColor(this.header === 'failed' ? $r('app.color.danger') : $r('app.color.activity_text'))
            SymbolGlyph(this.revealed ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
              .fontSize(TypeScale.caption).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
          }.width('100%').justifyContent(FlexAlign.Start)
        }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).backgroundColor(Color.Transparent)
          .accessibilityText((this.revealed ? '收起' : '展开') + this.summary()).onClick(() => this.reveal())
        if (this.revealed) {
          if (this.steps.length) {
            Scroll() {
              Column() {
                ForEach(this.groups, (group: ProcessStepGroup) => {
                  ProcessStepView({ group: group, protectSelection: this.protectSelection, details: () => this.show(this.item),
                    live: !this.item.ended && !this.turnOpen && group === this.groups[this.groups.length - 1], choices: this.choices, session: this.session, online: this.online,
                    inputOpen: this.inputOpen, outputOpen: this.outputOpen, codeWrap: this.codeWrap,
                    bodySize: this.bodySize, codeSize: this.codeSize, leading: this.leading })
                }, (group: ProcessStepGroup, index: number) => JSON.stringify([this.revision, index, group.key,
                  group.rows.map((row: ReadingRow) => row.version)]))
              }.alignItems(HorizontalAlign.Start).width('100%')
                .padding({ left: 0, right: PageMetrics.pair })
                .onAreaChange((_old, area) => { this.contentHeight = Number(area.height); })
            }.width('100%').constraintSize({ maxHeight: this.turnOpen ? undefined : this.limit || undefined }).scrollBar(BarState.Auto)
              .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
            if (!this.turnOpen && this.limit > 0 && this.contentHeight > this.limit + 1) {
              Text('上下滑动查看运行详情').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
            }
          }
          if (this.waiting || this.pending !== -1) {
            Row() {
              LoadingProgress().width(18).height(18).color($r('app.color.subtle')).accessibilityText('正在加载详情')
            }.constraintSize({ minHeight: PageMetrics.touch })
          } else if (this.unavailable) {
            StepLink({ label: '重新读取', show: () => this.retry() })
          } else if (this.needsFullRecord || this.filtered) {
            StepLink({ label: '查看执行记录', show: () => this.show(this.item) })
          }
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
      .onVisibleAreaChange([0.0], (visible: boolean, ratio: number) => {
        this.visible = visible && ratio > 0;
        if (this.visible) { this.load(); }
        else if (this.waiting || this.pending !== -1) { this.discard(); this.inspected = false; this.retries = 0; }
      })
  }
}

@Component
struct StepLink {
  label: string = '';
  show: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.small }) {
        Text(this.label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).flexShrink(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.caption)
          .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
      }.constraintSize({ maxWidth: '100%' })
    }.backgroundColor(Color.Transparent).constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch })
      .accessibilityText(this.label).onClick(() => this.show())
  }
}

@Component
struct ProcessStepView {
  details: () => void = () => {};
  protectSelection: () => void = () => {};
  live: boolean = false;
  group: ProcessStepGroup = new ProcessStepGroup(new ReadingRow({}), '');
  choices: ProcessChoices = new ProcessChoices();
  session: string = '';
  online: boolean = false;
  @Prop inputOpen: boolean = true;
  @Prop outputOpen: boolean = true;
  @Prop codeWrap: boolean = true;
  @Prop codeSize: number = 15;
  @Prop bodySize: number = 17;
  @Prop leading: number = 1.65;
  @State open: boolean = false;
  aboutToAppear(): void {
    this.open = !this.group.category || (this.choices.part(this.session, this.online, this.group.rows[0],
      'group-' + this.group.category) ?? true);
  }
  private icon(): Resource {
    if (this.group.category === 'command') { return $r('app.media.activity_command'); }
    if (this.group.category === 'lookup') { return $r('app.media.activity_lookup'); }
    if (['sleep', 'pause', 'reasoning'].includes(this.group.category)) { return $r('app.media.activity_pause'); }
    return $r('app.media.activity_detail');
  }
  private toggle(): void {
    this.protectSelection();
    const next = !this.open;
    if (this.group.rows.length > 12) { this.open = next; }
    else { this.getUIContext().animateTo(Motion.timing(Motion.reveal), () => { this.open = next; }); }
    this.choices.choosePart(this.session, this.online, this.group.rows[0], 'group-' + this.group.category, this.open);
  }
  build() {
    Column({ space: PageMetrics.small }) {
      if (this.group.category) {
        Button({ type: ButtonType.Normal }) {
          Row({ space: PageMetrics.pair }) {
            Image(this.icon()).width(TypeScale.inlineIcon).height(TypeScale.inlineIcon)
              .fillColor($r('app.color.activity_text')).accessibilityLevel('no')
            Text(this.group.title(this.live)).fontSize(this.bodySize).lineHeight(String(this.bodySize * this.leading) + 'fp')
              .fontColor($r('app.color.activity_text')).wordBreak(WordBreak.BREAK_WORD).layoutWeight(1)
              .maxLines(this.open ? undefined : 1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%')
        }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).backgroundColor(Color.Transparent)
          .accessibilityText((this.open ? '收起' : '展开') + this.group.title(this.live)).onClick(() => this.toggle())
      }
      if (this.open) {
        ForEach(this.group.rows, (row: ReadingRow) => {
          Column({ space: PageMetrics.small }) {
            if (['failed', 'error', 'errored'].includes(row.status) || row.role === 'error') {
              Text('执行失败').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger'))
            } else if (['pendingApproval', 'waitingForApproval'].includes(row.status)) {
              Text('审批记录').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.accent'))
            }
            if (row.changes.length) { ReadingFileSummary({ item: row }) }
            if (row.toolName === 'update_plan' || row.kind === 'todo/write' || row.toolName === 'TodoWrite') {
              Text('更新了任务清单').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            } else if (!row.changes.length || row.split || row.truncated || row.attachments.length) {
              ReadingMessage({ item: row, protectSelection: this.protectSelection, inlineStep: true, choices: this.choices, session: this.session,
                online: this.online, inputOpen: this.inputOpen, outputOpen: this.outputOpen, codeWrap: this.codeWrap,
                bodySize: this.bodySize, codeSize: this.codeSize, leading: this.leading })
            }

          }.width('100%').alignItems(HorizontalAlign.Start)
        }, (row: ReadingRow) => JSON.stringify([row.key, row.version]))
        if (this.group.rows.some((step: ReadingRow) => step.truncated || step.attachments.length > 0)) {
          StepLink({ label: '详情', show: this.details })
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct ReadingFileSummary {
  item: ReadingRow = new ReadingRow({});
  @State expanded: boolean = false;
  build() {
    Column({ space: PageMetrics.small }) {
      if (this.item.role === 'event' && this.item.changes.length > 1) {
        Text(this.item.netChanges ? '本轮净变更' : '本轮累计修改').fontSize(TypeScale.note)
          .lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      }
      ForEach(this.expanded ? this.item.changes : this.item.changes.slice(0, 5), (file: ReadingChange) => {
        Text() {
          if (this.item.role !== 'event') {
            Span(this.item.activityType === 'file-create' ? '创建  ' : this.item.activityType === 'file-delete' ? '删除  ' :
              this.item.activityType === 'file-move' ? '移动  ' : this.item.activityType === 'file-edit' ? '编辑  ' : '变更  ')
              .fontColor($r('app.color.subtle'))
          }
          Span(file.path).fontColor($r('app.color.accent'))
          Span('  +' + file.added).fontColor($r('app.color.diff_add'))
          Span('  −' + file.removed).fontColor($r('app.color.danger'))
        }.fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontFeature('"tnum" on')
          .wordBreak(WordBreak.BREAK_WORD).copyOption(CopyOptions.LocalDevice)
          .accessibilityText(file.path + '，增加 ' + file.added + ' 行，删除 ' + file.removed + ' 行')
          .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
      }, (_file: ReadingChange, index: number) => String(index))
      if (this.item.changes.length > 5) {
        ActionButton({ label: this.expanded ? '收起文件清单' : '查看全部 ' + this.item.changes.length + ' 个文件',
          quiet: true, secondary: true, action: () => { this.expanded = !this.expanded; } })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct TurnDisclosure {
  item: ReadingRow = new ReadingRow({});
  toggle: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.pair }) {
        Text(this.item.text.trim()).fontSize(TypeScale.body).lineHeight(TypeScale.noteLine)
          .fontColor($r('app.color.subtle')).fontFeature('"tnum" on').flexShrink(1)
        SymbolGlyph(this.item.turnOpen ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
          .fontSize(TypeScale.caption).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
      }.constraintSize({ maxWidth: '100%' })
    }.backgroundColor(Color.Transparent).constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch, maxWidth: '100%' })
      .margin({ top: PageMetrics.pair })
      .accessibilityText((this.item.turnOpen ? '收起本轮过程，' : '展开本轮过程，') + this.item.text)
      .onClick(() => this.toggle())
  }
}
