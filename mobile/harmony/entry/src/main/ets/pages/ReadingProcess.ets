import { ArchiveObject } from '../services/OfflineArchive';
import { CommandRead, CommandWindow } from '../services/CommandWindow';
import { ReadingPage } from '../services/ArchiveReader';
import { ProcessChoices, ReadingRow, ReadingChange, ProcessStepGroup, groupProcessSteps, processSummary, visibleProcessSteps } from '../services/ArchiveReader';
import { ActionButton } from './ActionButton';
import { TypeScale, PageMetrics } from './TypeScale';
import { ReadingMessage } from './ReadingMessage';

function processStepStatus(row: ReadingRow): string {
  if (['failed', 'error', 'errored'].includes(row.status) || row.role === 'error') { return '执行失败'; }
  if (['pendingApproval', 'waitingForApproval'].includes(row.status)) { return '审批记录'; }
  if (['cancelled', 'interrupted'].includes(row.status)) { return '已中断'; }
  if (['inProgress', 'running', 'started'].includes(row.status)) { return '运行中'; }
  if (row.activityType === 'web-read') { return '浏览网页'; }
  if (row.kind === 'webSearch' || row.activityType === 'web-search') { return '搜索网页'; }
  if (row.command) { return row.status === 'completed' ? '已运行' : '命令'; }
  return '查看图像';
}

@Component
export struct ReadingProcess {
  item: ReadingRow = new ReadingRow({});
  @Prop allowQuote: boolean = false;
  quoteGuard: () => () => boolean = () => () => false;
  quote: (part: ReadingRow, row: ReadingRow, text: string) => boolean = () => false;
  private quoteStep(group: ProcessStepGroup, step: ReadingRow, text: string): boolean {
    if (!this.revealed || this.waiting || !this.allowQuote || !this.groups.includes(group) ||
        !group.rows.includes(step) || !this.item.key || step.turn !== this.item.turn) { return false; }
    return this.quote(this.item, step, text);
  }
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
      if (!part) { this.inspection()?.review(); return; }
      if (part === this.item) { return; }
      this.discard(true);
      this.item = part; this.syncHeader();
      if (this.revealed && part.inlineSteps.length) { this.load(); }
      return;
    }
    if (this.item === owner) {
      if (owner.sections.length) { this.project(); }
      return;
    }
    this.discard(true); this.inspected = false; this.retries = 0; this.manual = false;
    this.item = owner; this.syncHeader(); this.project();
    this.expanded = this.revealed || this.turnOpen || this.choices.expanded(this.session, this.online, owner, this.processDefault);
    if (this.visible || this.selectedKey()) { this.load(); }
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
  owner: () => ReadingRow = () => this.item;
  inspection: () => ProcessInspection | null = () => null;
  private selectedKey(): string { return this.inspection()?.selectedKey(this.item) || ''; }
  private showDetail(group: ProcessStepGroup, row: ReadingRow): void {
    if (!this.revealed || this.waiting || !this.groups.includes(group) || !group.rows.includes(row) ||
        !this.item.key || row.turn !== this.item.turn) { return; }
    this.protectSelection();
    this.inspection()?.open(this.owner(), this.item, group, row);
  }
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
  private previewAnchor: string = '';
  private discard(refresh: boolean = false): void {
    // Keep just the key. A live refresh must re-authorize every rendered
    // step before it becomes interactive again.
    if (!refresh || !this.revealed) { this.previewAnchor = ''; }
    else if (this.groups.length) { this.previewAnchor = this.groups[0].key; }
    this.inspection()?.review();
    if (this.pending !== -1) { clearTimeout(this.pending); this.pending = -1; }
    this.revision++; this.cancel(); this.cancel = () => {};
    this.steps = []; this.groups = []; this.summaryLabel = ''; this.needsFullRecord = false; this.filtered = false; this.contentHeight = 0; this.waiting = false; this.unavailable = false;
  }
  private reveal(): void {
    this.protectSelection();
    this.previewAnchor = '';
    this.revealed = !this.revealed;
    this.onDisclosure(this.revealed);
    this.choices.choosePart(this.session, this.online, this.item, 'activity', this.revealed);
    if (!this.revealed) {
      this.inspection()?.collapse(this.item);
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
    if ((!this.visible && !this.selectedKey()) || (!this.expanded && !mixed && !local?.length) || this.waiting || this.steps.length || this.filtered || this.unavailable) { return; }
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
    let projection: ProcessStepGroup[] = [];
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
      projection = groups;
      if (groups.length && (!this.item.activityLabel || this.item.count === rows.length)) {
        this.summaryLabel = processSummary(groups, this.item.ended);
      }
      if (groups.length) { this.item.activityLabel = this.summaryLabel; }
      // Reconcile the selected step against the full, freshly verified
      // projection. Rolling out of the six-group preview is not deletion.
      // Keep its group in order while the sheet is open, just like alerts.
      const selectedKey = this.selectedKey();
      const anchored = this.revealed && this.previewAnchor ?
        groups.findIndex((group: ProcessStepGroup) => group.key === this.previewAnchor) : -1;
      const first = anchored >= 0 ? anchored : end ? Math.max(0, groups.length - 6) : 0;
      this.groups = this.turnOpen ? groups : groups.filter((group: ProcessStepGroup, index: number) =>
        (index >= first && index < first + 6) || group.rows.some((row: ReadingRow) =>
          (!!selectedKey && row.key === selectedKey) || !!this.status(row) || !!row.alert || row.role === 'error'));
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
        } else { this.inspection()?.project(this.owner(), this.item, projection); }
      }
    }
  }
  private summary(): string {
    if (this.header === 'approval') { return '审批记录'; }
    if (this.header === 'failed') { return this.summaryLabel || this.item.activityLabel || '执行记录'; }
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
            Image(this.header === 'thinking' ? $r('app.media.activity_pause') :
              this.summary().startsWith('已编辑') ? $r('app.media.menu_rename') : $r('app.media.activity_command'))
              .width(TypeScale.inlineIcon).height(TypeScale.inlineIcon)
              .fillColor($r('app.color.activity_text')).accessibilityLevel('no')
            Text(this.summary()).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
              .fontColor($r('app.color.activity_text'))
            SymbolGlyph(this.revealed ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
              .fontSize(TypeScale.caption).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
          }.width('100%').padding({ right: PageMetrics.pair }).justifyContent(FlexAlign.Start)
        }.width('100%').padding(0).constraintSize({ minHeight: 42 }).backgroundColor(Color.Transparent)
          .accessibilityText((this.revealed ? '收起' : '展开') + this.summary()).onClick(() => this.reveal())
        if (this.revealed) {
          if (this.steps.length) {
            Scroll() {
              Column() {
                ForEach(this.groups, (group: ProcessStepGroup) => {
                  ProcessStepView({ group: group, protectSelection: this.protectSelection, details: () => this.show(this.item),
                    showDetail: (step: ReadingRow) => this.showDetail(group, step),
                    allowQuote: this.allowQuote, quoteGuard: this.quoteGuard,
                    quote: (step: ReadingRow, text: string) => this.quoteStep(group, step, text),
                    choices: this.choices, session: this.session, online: this.online,
                    inputOpen: this.inputOpen, outputOpen: this.outputOpen, codeWrap: this.codeWrap,
                    bodySize: this.bodySize, codeSize: this.codeSize, leading: this.leading })
                }, (group: ProcessStepGroup, index: number) => JSON.stringify([this.revision, index, group.key,
                  group.rows.map((row: ReadingRow) => row.version)]))
              }.alignItems(HorizontalAlign.Start).width('100%')
                .padding({ left: PageMetrics.control, right: PageMetrics.pair })
                .border({ width: { left: 1 }, color: $r('app.color.separator') })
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
        else if (!this.selectedKey() && (this.waiting || this.pending !== -1)) { this.discard(); this.inspected = false; this.retries = 0; }
      })
  }
}

// A data projection can disappear when a live process is split or when
// LazyForEach recycles the cell. The reader owns exactly one sheet. Cells
// only submit rows they have just authorized, never a durable action grant.
export interface ProcessInspection {
  open: (owner: ReadingRow, part: ReadingRow, group: ProcessStepGroup, step: ReadingRow) => void;
  project: (owner: ReadingRow, part: ReadingRow, groups: ProcessStepGroup[]) => void;
  selectedKey: (part: ReadingRow) => string;
  collapse: (part: ReadingRow) => void;
  review: () => void;
  suspend: () => void;
  close: () => void;
}

@Component
export struct ReadingProcessDetail {
  register: (actions: ProcessInspection) => () => void = () => () => {};
  private release: () => void = () => {};
  owns: (owner: ReadingRow, part: ReadingRow) => boolean = () => false;
  command: (owner: ReadingRow, segment: ReadingRow, step: ReadingRow, cursor: string, register: (cancel: () => void) => void) =>
    Promise<ReadingPage | null> = async () => null;
  select: (owner: ReadingRow, segment: ReadingRow, step: ReadingRow) => CommandRead | null = () => null;
  show: (owner: ReadingRow) => void = () => {};
  quote: (row: ReadingRow, text: string) => boolean = () => false;
  quoteGuard: () => () => boolean = () => () => false;
  protectSelection: () => void = () => {};
  choices: ProcessChoices = new ProcessChoices();
  @Prop allowQuote: boolean = false;
  @Prop online: boolean = false;
  @Prop session: string = '';
  @Prop inputOpen: boolean = true;
  @Prop outputOpen: boolean = true;
  @Prop codeWrap: boolean = true;
  @Prop codeSize: number = 15;
  @Prop bodySize: number = 17;
  @Prop leading: number = 1.65;
  private owner: ReadingRow | null = null;
  private part: ReadingRow | null = null;
  private ownerKey: string = '';
  private partKey: string = '';
  private revision: number = 0;
  aboutToAppear(): void {
    const actions: ProcessInspection = {
      open: (owner: ReadingRow, part: ReadingRow, group: ProcessStepGroup, row: ReadingRow) => this.inspect(owner, part, group, row),
      project: (owner: ReadingRow, part: ReadingRow, groups: ProcessStepGroup[]) => this.restoreDetail(owner, part, groups),
      selectedKey: (part: ReadingRow) => this.selectedKey(part),
      collapse: (part: ReadingRow) => { if (part === this.part) { this.closeDetail(); } },
      review: () => this.reviewAccess(),
      suspend: () => this.pauseDetail(),
      close: () => this.closeDetail()
    };
    this.release = this.register(actions);
  }
  aboutToDisappear(): void { this.release(); this.closeDetail(); }
  private selectedKey(part: ReadingRow): string {
    const source = this.detailSource;
    return source && source.turn === part.turn && (part.key === this.partKey || part.key === this.ownerKey) ? source.key : '';
  }
  @Prop @Watch('reviewAccess') detailAccess: boolean = true;
  @Prop @Watch('reviewAccess') detailEpoch: number = 0;
  detailGuard: () => () => boolean = () => () => false;
  identityGuard: () => () => boolean = () => this.detailGuard();
  @State private selected: ReadingRow | null = null;
  @State private checkingStep: boolean = false;
  private detailSource: ReadingRow | null = null;
  private detailStep: ReadingRow | null = null;
  private detailGroup: ProcessStepGroup | null = null;
  private checkDetail: () => boolean = () => false;
  private retainDetail: () => boolean = () => false;
  private window: CommandWindow | null = null;
  private selection: CommandRead | null = null;
  private bodyRow: ReadingRow | null = null;
  @State private pageIndex: number = -1;
  @State private reading: boolean = false;
  @State private failedPage: number = -1;
  private pendingPage: number = -1;
  private retryPage: boolean = false;
  private readTicket: number = 0;
  private cancelRead: () => void = () => {};
  private reviewAccess(): void {
    if (!this.selected) { return; }
    if (!this.retainDetail() || (this.selection && !this.selection.current())) { this.closeDetail(); return; }
    if (!this.detailAccess || !this.checkDetail()) {
      this.pauseDetail();
      if (this.detailAccess && this.selection) { this.checkDetail = this.detailGuard(); }
    } else if (!this.owner || !this.part || !this.owns(this.owner, this.part)) {
      this.pauseDetail(true);
    }
  }
  private pauseDetail(projection: boolean = false): void {
    if (!this.selected) { return; }
    if (!this.checkingStep) {
      this.checkingStep = true; this.revision++; this.detailGroup = null; this.detailStep = null;
      this.owner = null; this.part = null;
    }
    // A virtual cell leaving the projection immediately invalidates menus.
    // It cannot cancel an independently authenticated, immutable read.
    if (projection && this.independent()) { return; }
    if (this.selection && this.pendingPage >= 0) { this.failedPage = this.pendingPage; this.pendingPage = -1; }
    this.readTicket++; this.cancelRead(); this.cancelRead = () => {}; this.reading = false;
  }
  private independent(): boolean {
    return !!this.selection && this.selection.current() && this.detailAccess &&
      this.retainDetail() && this.checkDetail();
  }
  private closeDetail(): void {
    this.revision++; this.readTicket++; this.cancelRead(); this.cancelRead = () => {};
    this.owner = null; this.part = null; this.ownerKey = ''; this.partKey = '';
    this.window = null; this.selection = null; this.bodyRow = null; this.pageIndex = -1; this.failedPage = -1;
    this.detailSource = null; this.selected = null; this.reading = false;
    this.detailStep = null; this.detailGroup = null; this.checkingStep = false;
    this.pendingPage = -1; this.retryPage = false; this.checkDetail = () => false;
    this.retainDetail = () => false;
  }
  private detailCurrent(): boolean {
    return this.detailAccess && !!this.selected && !!this.detailStep && !!this.detailGroup &&
      (!this.selection || this.selection.current()) &&
      !this.checkingStep && this.retainDetail() && this.checkDetail() && !!this.owner && !!this.part && this.owns(this.owner, this.part) &&
      this.detailGroup.rows.includes(this.detailStep) && this.detailStep.key === this.detailSource?.key &&
      this.detailStep.version === this.detailSource?.version && this.detailStep.turn === this.detailSource?.turn;
  }
  private detailSelection(): () => boolean {
    const revision = this.revision, source = this.detailSource, index = this.pageIndex;
    const editor = this.quoteGuard();
    return () => this.detailCurrent() && revision === this.revision && this.detailSource === source &&
      this.pageIndex === index && !this.reading && editor();
  }
  private restoreDetail(owner: ReadingRow, part: ReadingRow, groups: ProcessStepGroup[]): void {
    const source = this.detailSource;
    if (!source) { return; }
    this.reviewAccess();
    if (!this.selected || !this.owns(owner, part) || part.turn !== source.turn || owner.turn !== source.turn) { return; }
    let step: ReadingRow | null = null;
    let containing: ProcessStepGroup | null = null;
    for (const group of groups) {
      for (const row of group.rows) {
        if (row.key !== source.key) { continue; }
        if (step || !source.version || !source.turn || row.version !== source.version || row.turn !== source.turn ||
            row.role !== source.role || row.kind !== source.kind || row.command !== source.command ||
            row.status !== source.status || ((row.text !== source.text || row.truncated !== source.truncated) &&
              !this.window?.projected(row, this.bodyRow)) ||
            row.inputLength !== source.inputLength || row.outputOffset !== source.outputOffset ||
            row.attachments.length || source.attachments.length || row.files.length || source.files.length) {
          this.closeDetail(); return;
        }
        step = row; containing = group;
      }
    }
    // A short tail or a new public paragraph can remove the former segment
    // without deleting its rows. Absence is not a grant and not a deletion.
    if (!step || !containing) {
      if (this.part === part) { this.pauseDetail(true); }
      return;
    }
    if (this.owner !== owner || this.part !== part || this.detailStep !== step) { this.pauseDetail(true); }
    const scope = this.detailGuard();
    if (!this.detailAccess || !scope() || !this.retainDetail()) { return; }
    this.checkDetail = scope;
    this.owner = owner; this.part = part; this.ownerKey = owner.key; this.partKey = part.key;
    this.detailStep = step; this.detailGroup = containing;
    this.checkingStep = false;
    if (this.selection) { return; }
    // At most one continuation for a read interrupted by a live rebind.
    // Continuous activity must never start a retry loop.
    if (this.failedPage >= 0 && !this.retryPage && this.online && this.window) {
      // An unrelated watch may have advanced before its projection reached
      // the reader. Resume only after the same command is verified again.
      this.loadCommand(this.failedPage, true); return;
    }
    if (this.pendingPage >= 0) {
      if (this.retryPage) { this.failedPage = this.pendingPage; this.pendingPage = -1; }
      else { this.loadCommand(this.pendingPage, true); }
    }
  }
  private inspect(owner: ReadingRow, part: ReadingRow, group: ProcessStepGroup, row: ReadingRow): void {
    if (this.selected || !this.detailAccess || !this.owns(owner, part) || !group.rows.includes(row) ||
        !part.key || !row.key || !row.turn || row.turn !== owner.turn || row.turn !== part.turn) { return; }
    const scope = this.detailGuard(), identity = this.identityGuard(), session = this.session, online = this.online;
    if (!scope() || !identity()) { return; }
    this.retainDetail = () => this.session === session && this.online === online && identity();
    this.checkDetail = scope;
    this.owner = owner; this.part = part; this.ownerKey = owner.key; this.partKey = part.key;
    this.detailGroup = group; this.detailStep = row; this.detailSource = row; this.selected = row;
    if (!row.command || !row.truncated) { return; }
    this.window = new CommandWindow(row, this.session, this.online);
    if (this.online) { this.selection = this.select(owner, part, row); }
    this.loadCommand(0);
  }
  private async loadCommand(index: number, retry: boolean = false): Promise<void> {
    const row = this.detailSource, window = this.window, group = this.detailGroup, step = this.detailStep;
    const owner = this.owner, part = this.part, selection = this.selection;
    if (selection && !selection.current()) { this.closeDetail(); return; }
    if (!row || !window || this.reading || (selection ? !this.independent() :
        !owner || !part || !step || !group || !this.detailCurrent())) { return; }
    const cursor = window.cursor(index);
    if (cursor === null || !window.matches(row, this.session, this.online)) { this.failedPage = index; return; }
    this.reading = true; this.failedPage = -1; this.pendingPage = index; this.retryPage = retry;
    const ticket = ++this.readTicket;
    const current = (): boolean => this.readTicket === ticket && this.window === window && this.detailSource === row;
    try {
      const register = (cancel: () => void): void => {
        if (current()) { this.cancelRead = cancel; } else { cancel(); }
      };
      const page = selection ? await selection.read(cursor, register) :
        await this.command(owner!, part!, step!, cursor, register);
      if (!current()) { return; }
      if (!this.checkDetail() || !this.retainDetail() || (selection && !this.independent())) { this.reviewAccess(); return; }
      const body = page && (selection ? this.independent() : this.detailCurrent()) && window.matches(row, this.session, this.online) ?
        window.accept(index, page) : null;
      if (!body) { this.failedPage = index; return; }
      this.bodyRow = body; this.pageIndex = index;
    } catch { if (current()) { this.failedPage = index; } }
    finally { if (current()) { this.cancelRead = () => {}; this.reading = false; this.pendingPage = -1; } }
  }
  private quoteDetail(row: ReadingRow, text: string): boolean {
    const source = this.detailSource;
    if (!this.detailCurrent() || !source || !this.detailGroup || !this.detailStep || !this.selected || this.reading ||
        (this.bodyRow ? this.bodyRow !== row || !this.window?.matches(source, this.session, this.online) ||
          row.key !== source.key || row.version !== source.version || row.turn !== source.turn || !row.text.includes(text) :
          source !== row) ||
        source.key !== this.selected.key || source.turn !== this.selected.turn ||
        source.version !== this.selected.version || source.text !== this.selected.text ||
        !this.allowQuote || !this.quote(this.detailStep, text)) { return false; }
    this.closeDetail();
    return true;
  }
  build() {
    Column().width(0).height(0).hitTestBehavior(HitTestMode.None)
      .bindSheet(!!this.selected, this.detailSheet(), {
        height: SheetSize.FIT_CONTENT, preferType: SheetType.CENTER, showClose: true, dragBar: false,
        backgroundColor: $r('app.color.paper'),
        onWillDismiss: (request: DismissSheetAction) => { this.closeDetail(); request.dismiss(); }
      })
  }
  @Builder
  private detailSheet() {
    Column({ space: PageMetrics.control }) {
      if (this.selected) {
        Text(this.selected.command ? '命令详情' : '执行详情').fontSize(TypeScale.section)
          .fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        Row({ space: 10 }) {
          Text(processStepStatus(this.selected) === '已运行' ? '●  执行成功' : processStepStatus(this.selected))
            .fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine)
            .fontColor(processStepStatus(this.selected) === '执行失败' ? $r('app.color.danger') :
              processStepStatus(this.selected) === '已运行' ? $r('app.color.diff_add') : $r('app.color.subtle'))
            .padding({ left: 10, right: 10, top: 4, bottom: 4 }).borderRadius(16)
            .backgroundColor(processStepStatus(this.selected) === '已运行' ? '#18179C69' :
              processStepStatus(this.selected) === '执行失败' ? '#18D33B2F' : $r('app.color.panel'))
          if (this.selected.toolName) {
            Text(this.selected.toolName).fontSize(TypeScale.caption).fontColor($r('app.color.subtle'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
          }
        }.width('100%')
        ForEach([this.pageIndex], (index: number) => {
          Scroll() {
            Column({ space: PageMetrics.pair }) {
              ReadingMessage({ item: this.bodyRow || this.detailSource || this.selected!, inlineStep: true,
                choices: this.choices, session: this.session, allowQuote: this.allowQuote && !this.checkingStep,
                quoteGuard: () => this.detailSelection(), ownsRow: () => this.detailCurrent(),
                protectSelection: this.protectSelection, quote: (row: ReadingRow, text: string) => this.quoteDetail(row, text),
                online: this.online, inputOpen: this.inputOpen, outputOpen: this.outputOpen, codeWrap: this.codeWrap,
                bodySize: this.bodySize, codeSize: this.codeSize, leading: this.leading })
            }.width('100%').alignItems(HorizontalAlign.Start)
          }.width('100%').constraintSize({ maxHeight: 440 }).flexShrink(1).align(Alignment.TopStart)
        }, (index: number) => String(index))
        if (this.checkingStep && !this.independent()) {
          Text(this.selection ? '连接恢复后可重新读取原命令' : '原记录暂时无法核对，请关闭后重新选择')
            .fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
        } else if (this.reading) {
          LoadingProgress().width(18).height(18).color($r('app.color.subtle')).accessibilityText('正在读取命令内容')
        } else if (this.failedPage >= 0) {
          Text(this.online ? this.selection?.reason || '暂时无法核对这条命令的完整内容' : '此段未完整保存在本机')
            .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          StepLink({ label: '重新读取此命令', show: () => { this.loadCommand(this.failedPage); } })
        }
        if (!this.reading && (!this.checkingStep || this.independent()) && (this.pageIndex > 0 || !!this.bodyRow?.bodyNext)) {
          Row() {
            if (this.pageIndex > 0) { StepLink({ label: '上一段', show: () => { this.loadCommand(this.pageIndex - 1); } }) }
            if (this.bodyRow?.bodyNext) { StepLink({ label: '下一段', show: () => { this.loadCommand(this.pageIndex + 1); } }) }
          }.width('100%').justifyContent(FlexAlign.SpaceBetween)
        }
        if (!this.reading && !this.checkingStep && (this.selected.truncated && (!this.selected.command || this.failedPage >= 0) ||
            this.selected.attachments.length || !!this.bodyRow?.attachments.length)) {
          StepLink({ label: '查看完整执行记录', show: () => { const owner = this.owner; if (owner && this.detailCurrent()) { this.closeDetail(); this.show(owner); } } })
        }
      }
    }.width('100%').padding({ left: 24, right: 24, top: 16, bottom: 24 }).alignItems(HorizontalAlign.Start)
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
  showDetail: (row: ReadingRow) => void = () => {};
  details: () => void = () => {};
  protectSelection: () => void = () => {};
  @Prop allowQuote: boolean = false;
  quoteGuard: () => () => boolean = () => () => false;
  quote: (row: ReadingRow, text: string) => boolean = () => false;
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
  private compact(row: ReadingRow): boolean {
    return row.command || row.kind === 'webSearch' || ['web-search', 'web-read'].includes(row.activityType) ||
      ['ImageView', 'imageView'].includes(row.kind);
  }
  private preview(row: ReadingRow): string {
    const text = row.input || (row.inputLength < 0 && this.outputOpen ? row.text : '');
    return (text.split('\n')[0].trim() || row.toolName || row.attachments[0] || '查看详情');
  }
  build() {
    Column() {
      ForEach(this.group.rows, (row: ReadingRow) => {
        if (this.compact(row)) {
          Button({ type: ButtonType.Normal }) {
            Row({ space: 6 }) {
              Image(row.command ? $r('app.media.activity_command') : $r('app.media.activity_lookup'))
                .width(TypeScale.inlineIcon).height(TypeScale.inlineIcon)
                .fillColor(processStepStatus(row) === '执行失败' ? $r('app.color.danger') : $r('app.color.activity_text')).accessibilityLevel('no')
              Text(processStepStatus(row) + '  ' + this.preview(row)).fontSize(TypeScale.note)
                .fontColor(processStepStatus(row) === '执行失败' ? $r('app.color.danger') : $r('app.color.activity_text'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
            }.width('100%')
          }.width('100%').backgroundColor(Color.Transparent).padding(0).constraintSize({ minHeight: 35 })
            .onClick(() => this.showDetail(row))
        } else {
          if (['failed', 'error', 'errored'].includes(row.status) || row.role === 'error') {
            Text('执行失败').fontSize(TypeScale.note).fontColor($r('app.color.danger'))
          } else if (['pendingApproval', 'waitingForApproval'].includes(row.status)) {
            Text('审批记录').fontSize(TypeScale.note).fontColor($r('app.color.accent'))
          }
          if (row.toolName === 'update_plan' || row.kind === 'todo/write' || row.toolName === 'TodoWrite') {
            Text('更新了任务清单').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          } else if (!row.changes.length || row.split || row.truncated || row.attachments.length) {
            ReadingMessage({ item: row, protectSelection: this.protectSelection, inlineStep: true, choices: this.choices, session: this.session,
              allowQuote: this.allowQuote, quoteGuard: this.quoteGuard, quote: this.quote,
              online: this.online, inputOpen: this.inputOpen, outputOpen: this.outputOpen, codeWrap: this.codeWrap,
              bodySize: this.bodySize, codeSize: this.codeSize, leading: this.leading })
          }
          if (row.truncated || row.attachments.length) {
            StepLink({ label: '详情', show: this.details })
          }
        }
        if (row.changes.length) { ReadingFileSummary({ item: row }) }
      }, (row: ReadingRow) => JSON.stringify([row.key, row.version]))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct ReadingFileSummary {
  item: ReadingRow = new ReadingRow({});
  @State expanded: boolean = false;
  @Prop canOpen: boolean = false;
  open: () => void = () => {};

  private total(plus: boolean): number {
    let count = 0;
    for (const file of this.item.changes) { count += plus ? file.added : file.removed; }
    return count;
  }
  private split(path: string): number {
    return Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\')) + 1;
  }
  @Builder
  private counts(added: number, removed: number) {
    Text() {
      Span('+' + added).fontColor($r('app.color.diff_add'))
      Span(' -' + removed).fontColor($r('app.color.danger'))
    }.fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine).fontFeature('"tnum" on')
      .wordBreak(WordBreak.BREAK_ALL).accessibilityText('增加 ' + added + ' 行，删除 ' + removed + ' 行')
  }
  @Builder
  private summary() {
    Column() {
      Row({ space: PageMetrics.pair }) {
        Image($r('app.media.rail_file')).width(38).height(38).padding(9).fillColor($r('app.color.subtle'))
          .backgroundColor($r('app.color.panel')).borderRadius(10).accessibilityLevel('no')
        Column() {
          Text('已编辑 ' + this.item.changes.length + ' 个文件').fontSize(TypeScale.note).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ink')).lineHeight(TypeScale.noteLine)
          this.counts(this.total(true), this.total(false))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (this.canOpen) {
          Button({ type: ButtonType.Normal }) {
            Text('查看变更').fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine).fontColor($r('app.color.ink'))
              .padding({ left: 9, right: 9, top: 5, bottom: 5 })
              .border({ width: 0.7, color: $r('app.color.separator'), radius: 11 })
          }.constraintSize({ minHeight: PageMetrics.touch, maxWidth: '40%' })
            .accessibilityText(this.item.netChanges ? '查看本轮净变更' : '查看本轮累计修改')
            .padding(0).backgroundColor(Color.Transparent).onClick(() => { if (this.canOpen) { this.open(); } })
        } else {
          Text(this.item.netChanges ? '净变更' : '累计修改').fontSize(TypeScale.caption).fontColor($r('app.color.subtle'))
            .constraintSize({ maxWidth: '36%' })
        }
      }.width('100%').padding({ left: 10, right: 10, top: 7, bottom: 7 }).constraintSize({ minHeight: 62 })
      Divider().strokeWidth(0.7).color($r('app.color.separator'))
      ForEach(this.expanded ? this.item.changes : this.item.changes.slice(0, 5), (file: ReadingChange) => {
        Row({ space: 6 }) {
          Text() {
            Span(file.path.slice(0, this.split(file.path))).fontColor($r('app.color.subtle'))
            Span(file.path.slice(this.split(file.path))).fontColor($r('app.color.ink'))
          }.fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).ellipsisMode(EllipsisMode.CENTER)
            .copyOption(CopyOptions.LocalDevice).accessibilityText(file.path)
            .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
          Row() { this.counts(file.added, file.removed) }.constraintSize({ maxWidth: '42%' })
        }.width('100%').padding({ left: 10, right: 10, top: 5.5, bottom: 5.5 }).constraintSize({ minHeight: 33 })
      }, (_file: ReadingChange, index: number) => String(index))
      if (this.item.changes.length > 5) {
        ActionButton({ label: this.expanded ? '收起文件清单' : '查看全部 ' + this.item.changes.length + ' 个文件',
          quiet: true, compact: true, action: () => { this.expanded = !this.expanded; } })
      }
    }.width('100%').alignItems(HorizontalAlign.Start).border({ width: 0.7, radius: PageMetrics.corner, color: $r('app.color.separator') })
  }
  build() {
    if (this.item.role === 'event' && this.item.kind === 'fileChanges' && this.item.changes.length) {
      this.summary()
    } else {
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
}

@Component
export struct TurnDisclosure {
  item: ReadingRow = new ReadingRow({});
  toggle: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.pair }) {
        Text(this.item.text.trim()).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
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
