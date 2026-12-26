import { Motion } from './Motion';
import { EditorCursor } from './EditorCursor';
import { SketchBoard } from './SketchBoard';
import { GatewayHttp } from '../services/GatewayHttp';
import { CommandMenu } from './CommandMenu';
import { commandName, commandArgument, commandMatches } from '../services/ComposerCommands';
import { LengthMetrics } from '@kit.ArkUI';
import { ComposerSheetTitle, ComposerSend, ComposerQuote } from './ComposerControls';
import { SideChoice } from './SideChoice';
import { effortName } from '../services/NativeDraft';
import { ModelPicker } from './ModelPicker';
import { common } from '@kit.AbilityKit';
import { SelectedAttachment } from '../services/SelectedAttachment';
import { DraftFile, ModelCatalog } from '../services/NativeDraft';
import { SideTransfer } from '../services/SideTransfer';
import { ArchiveObject } from '../services/OfflineArchive';
import { ActionButton } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct SideComposer {
  model: SideTransfer | null = null;
  acceptPng: (use: (data: ArrayBuffer) => Promise<boolean>) => void = () => {};
  visible: () => boolean = () => false;
  done: (message: string) => void = () => {};
  registerFollowing?: (adopt: (take: () => boolean) => boolean) => void;
  followingRoom?: (empty: boolean) => void;
  @Prop paused: boolean = false;
  @Prop resumeAction: string = '';
  @Prop pendingReview: boolean = false;
  reviewReturned: () => void = () => {};
  resumeTap: () => void = () => {};
  @Prop canManage: boolean = false;
  @Prop canStop: boolean = false;
  manage: (section?: string) => void = () => {};
  @Prop approvals: boolean = false;
  @Prop questions: boolean = false;
  sideAction: (action: string) => void = () => {};
  queryReceipt: () => void = () => {};
  registerFlush?: (flush: () => Promise<boolean>) => void;
  stop: () => void = () => {};
  writing: (active: boolean) => void = () => {};
  private focused: boolean = false;
  refresh: () => void = () => {};
  registerInput: (update: (dirty: boolean) => void, quote: (text: string, key: string) => boolean,
    back: () => boolean) => void = () => {};
  @State modes: string[] = [];
  @State modelLabel: string = '';
  @State effortLabel: string = '';
  @State uploadAvailable: boolean = false;
  private activity(): void { this.writing(this.focused || this.toolsOpen || this.modelOpen); }
  private quote(text: string, key: string): boolean {
    if (this.paused || !this.model || !this.active || this.busy || this.board || !this.visible()) { return false; }
    try { this.model.fields.addQuote(text, key, 'codex'); }
    catch (error) {
      try { this.getUIContext().getPromptAction().showToast({ message: (error as Error).message }); }
      catch { /* Selection can disappear with the window. */ }
      return false;
    }
    this.quoteVersion++; this.expanded = -1; this.quotes = this.quotes.concat([text]); this.changed();
    try { this.getUIContext().getFocusController().requestFocus('side-draft'); } catch { /* Already retained. */ }
    return true;
  }
  @State text: string = '';
  @State quotes: string[] = [];
  @State files: DraftFile[] = [];
  @State checking: boolean = false;
  @State progress: string = '';
  private syncFiles(): void {
    if (!this.model) { return; }
    this.files = this.model.files.slice(); this.checking = this.model.checking();
    const model = this.model;
    this.modes = model.modes.slice();
    this.modelLabel = model.readModels ? model.currentModel || '模型' : '';
    this.effortLabel = model.readModels ? effortName(model.currentEffort) || model.currentEffort || '' : '';
    this.uploadAvailable = model.canUpload;
    this.followingRoom?.(!this.text && !this.files.length && !this.quotes.length);
    if (this.modelOpen && !model.readModels) { this.closeSheet(); }
  }
  @State notice: string = '';
  @State modelOpen: boolean = false;
  @State toolsOpen: boolean = false;
  @State attachmentOpen: boolean = false;
  @State board: boolean = false;
  private sourcePng: ArrayBuffer | null = null;
  private leaveBoard: () => void = () => {};
  private beginBoard(source: ArrayBuffer | null): void {
    if (!this.active || !this.model?.canUpload || this.board) { return; }
    this.closeSheet(); this.sourcePng = source; this.board = true; this.writing(true);
  }
  private closeBoard(): void {
    this.board = false; this.sourcePng = null; this.leaveBoard = () => {}; this.activity();
  }

  @State effortFirst: boolean = false;
  @State effortStep: boolean = false;
  private closeSheet(notify: boolean = true): void {
    if (this.busy) { return; }
    this.toolsOpen = false; this.modelOpen = false; this.attachmentOpen = false;
    if (notify) { this.activity(); }
  }
  private openTool(tool: string): void {
    if (this.paused) { return; }
    if (!this.active || !this.visible() || this.busy || !this.model) { return; }
    this.closeSheet(false);
    if (tool === 'tools') { this.toolsOpen = true; }
    else if (tool === 'attachments' && this.model.canUpload) { this.toolsOpen = true; this.attachmentOpen = true; }
    else if (tool === 'upload' && this.model.canUpload) { this.attachment('add'); }
    else if ((tool === 'model' || tool === 'effort') && this.model.readModels && !this.checking) {
      this.effortFirst = tool === 'effort'; this.effortStep = this.effortFirst; this.modelOpen = true;
    }
    this.activity();
  }
  private chooseAction(action: string): void {
    if (!this.active || !this.visible() || !this.model || this.busy || this.paused || !this.toolsOpen || this.attachmentOpen) { return; }
    this.closeSheet();
    if (action === 'manage' && this.canManage) { this.manage('gateway'); }
    else if (action === 'receipt' && this.canManage) { this.queryReceipt(); }
    else if (action === 'stop' && this.canStop && !this.checking) { this.stop(); }
    else if (action === 'search' || action === 'approvals' && this.approvals || action === 'questions' && this.questions) {
      this.sideAction(action);
    } else if (action === 'review' && this.pendingReview) { this.reviewReturned(); }
  }
  private async flushBeforeLeave(): Promise<boolean> {
    const editor = this.model, ticket = this.generation;
    if (!editor || !this.active || !this.visible() || this.busy || this.board || this.toolsOpen || this.modelOpen) { return false; }
    this.busy = true;
    try {
      const saved = await editor.save();
      if (!this.active || ticket !== this.generation || editor !== this.model || !this.visible()) { return false; }
      this.unsaved = !saved;
      if (!saved) { this.notice = '尚未保存，请保留正文并核对原侧聊'; }
      return saved;
    } finally { if (this.active && editor === this.model) { this.busy = false; } }
  }
  private toolsHeight(): number {
    if (this.modelOpen) { return this.effortStep ? 448 : 324; }
    if (this.attachmentOpen) { return 208; }
    return 112 + 52 * (1 + Number(!!this.modelLabel) + Number(this.uploadAvailable) + 2 * Number(this.canManage) +
      Number(this.approvals) + Number(this.questions) + Number(this.canStop) +
      Number(this.pendingReview && !this.questions && !this.approvals));
  }
  @State busy: boolean = false;
  preparing: (model: SideTransfer, mode: string) => void = () => {};
  claimed: (model: SideTransfer, preview: string, count: number) => void = () => {};
  @State submitStatus: string = '';
  @State unsaved: boolean = false;
  @State expanded: number = -1;
  private quoteVersion: number = 0;
  private active: boolean = false;
  private restore: boolean = true;
  private generation: number = 0;
  private selectionTimer: number = -1;
  private controller: TextAreaController = new TextAreaController();
  private cursor: EditorCursor | null = null;
  aboutToAppear(): void {
    if (!this.model) { return; }
    this.acceptPng(data => this.attachment('add', '', data));
    this.registerFlush?.(() => this.flushBeforeLeave());
    this.active = true; this.syncFiles(); this.text = this.model.fields.text;
    this.quotes = this.model.fields.quotes.map((q: ArchiveObject) => q['text'] as string);
    this.registerFollowing?.(take => {
      const model = this.model;
      if (!this.active || !model || this.paused || this.text || this.busy || this.unsaved || this.toolsOpen ||
          this.modelOpen || this.board || !this.visible() || !take()) { return false; }
      this.text = model.fields.text; this.restore = true; this.changed(); return true;
    });
    this.registerInput(() => this.syncFiles(), (text, key) => this.quote(text, key), () => {
      if (this.busy) { return true; }
      if (this.modelOpen || this.toolsOpen) { this.closeSheet(); return true; }
      return false;
    });
  }
  aboutToDisappear(): void {
    this.cursor?.close(); this.cursor = null;
    this.active = false; this.generation++; clearTimeout(this.selectionTimer);
  }
  private editorFocused(): void {
    if (this.active && this.model) {
      const fields = this.model.fields;
      if (!this.cursor) { this.cursor = new EditorCursor(); }
      this.cursor.focus(true, fields, this.controller, () => this.active && this.model?.fields === fields &&
        this.text === fields.text && !this.busy && !this.board && !this.toolsOpen && !this.modelOpen,
        () => this.getUIContext().getFocusController().requestFocus('side-draft'));
    }
    this.focus();
  }
  private focus(): void {
    this.focused = true; this.activity();
    if (!this.model || !this.restore) { return; }
    this.restore = false;
    const fields = this.model.fields, start = fields.start, end = fields.end, ticket = this.generation;
    this.selectionTimer = setTimeout(() => {
      if (this.active && this.focused && ticket === this.generation && this.model?.fields === fields &&
          (!this.cursor || this.cursor.initialSelection())) {
        this.controller.setTextSelection(Math.min(start, end), Math.max(start, end));
      }
    }, 0);
  }
  private changed(): void {
    this.generation++;
    this.followingRoom?.(!this.text && !this.files.length && !this.quotes.length);
    if (!this.unsaved) { this.notice = ''; }
  }
  private remove(index: number): void {
    if (this.paused || !this.active || this.busy || !this.model || !this.visible() || !this.quotes[index]) { return; }
    this.model.fields.quotes.splice(index, 1); this.quoteVersion++;
    this.quotes = this.model.fields.quotes.map((q: ArchiveObject) => q['text'] as string);
    this.expanded = -1; this.changed();
  }
  private async discard(): Promise<void> {
    if (this.paused) { return; }
    if (this.busy || !this.unsaved || !this.active || !this.visible()) { return; }
    const ticket = this.generation;
    try {
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: '离开未保存的侧聊草稿？',
        message: '请先复制需要保留的文字。离开后会失去本次未保存的修改，原侧聊中已保存的内容不受影响。',
        buttons: [{ text: '继续编辑', color: $r('app.color.accent') }, { text: '放弃修改', color: $r('app.color.danger') }] });
      if (choice.index === 1 && this.active && ticket === this.generation && this.unsaved && this.visible()) { this.done(''); }
    } catch { /* A dismissed dialog keeps the draft open. */ }
  }
  private async attachment(action: string, id: string = '', png: ArrayBuffer | null = null): Promise<boolean> {
    if (this.paused) { return false; }
    const model = this.model;
    if (!model || this.busy || this.modelOpen || !this.active || !this.visible()) { return false; }
    const ticket = ++this.generation;
    const current = (): boolean => this.active && ticket === this.generation && this.visible() && model === this.model;
    this.busy = true; this.notice = '';
    try {
      if (!await model.save()) { this.unsaved = true; this.notice = '尚未保存，请保留正文并核对原侧聊'; return false; }
      this.unsaved = false;
      if (!current()) { return false; }
      if (action === 'remove') {
        if (!await model.removeFile(id)) { this.notice = '未确认移除，请返回原侧聊核对'; }
        return false;
      }
      let name = '', data: ArrayBuffer | null = null;
      if (!id) {
        if (!model.canUpload || this.files.length >= 10 || model.remainingBytes() < 1) {
          this.notice = '附件已达上限，请先移除部分附件'; return false;
        }
        const file = png ? SelectedAttachment.sketch(png) : await SelectedAttachment.pick(getContext(this) as common.UIAbilityContext, model.remainingBytes(),
          current, () => { this.progress = '正在读取文件'; });
        if (!file || !current()) { return false; }
        if (!file.data) { this.notice = '单个文件需为 1 字节至 20 MB，附件合计不超过 100 MB'; return false; }
        name = file.name; data = file.data;
      }
      this.progress = id ? '正在核对上传结果' : '正在上传 ' + name;
      const result = await model.uploadFile(name, data, id, current);
      if (!current()) { return false; }
      if (result === 'checkExisting') { this.notice = '此文件已有待确认的上传，请先核对原记录'; }
      if (result === 'blocked') { this.notice = '未能处理附件，请核对文件与当前侧聊'; }
      if (result === 'unknown') { this.notice = '上传结果待确认，可按原编号核对'; }
      if (result === 'unsaved') { this.unsaved = true; this.notice = '尚未保存，请先核对侧聊草稿'; }
      return result === 'ready' || result === 'unknown' && !!data && model.files.some(file => file.preview === data);
    } catch { if (current()) { this.notice = '无法读取所选文件，请检查访问权限'; } return false; }
    finally { if (this.active) { this.syncFiles(); this.progress = ''; this.busy = false; } }
  }
  private async applyModel(catalog: ModelCatalog, id: string, effort: string): Promise<void> {
    if (this.paused) { return; }
    const visible = (): boolean => this.active && this.visible() && this.modelOpen;
    if (this.busy || !this.model || !visible()) { return; }
    this.busy = true; this.generation++; this.notice = '';
    try {
      const result = await this.model.applyModel(catalog, id, effort, visible);
      if (!this.active) { return; }
      if (result === 'unsaved' || result === 'blocked') {
        this.modelOpen = false; this.activity(); this.unsaved = result === 'unsaved';
        this.notice = this.unsaved ? '尚未保存，请核对原侧聊草稿' : '未更改模型，请返回侧聊核对当前任务。';
        return;
      }
      this.done(result === 'applied' ? '已更新侧聊模型设置' :
        result === 'review' ? '未更改模型，请核对原侧聊' : '模型设置待确认，请在原侧聊核对');
    } finally { if (this.active) { this.busy = false; } }
  }
  private commandRows(): string[] {
    if (!this.text.startsWith('/') || !this.modelLabel || this.checking || this.busy) { return []; }
    return commandMatches(this.text, ['model', 'reasoning']);
  }
  private chooseCommand(name: string, source: string): void {
    if (this.paused) { return; }
    if (!this.active || !this.visible() || !this.model || this.busy || source !== this.text) { return; }
    if (!['model', 'reasoning'].includes(name) || !this.model.readModels || this.checking || commandArgument(source)) {
      this.notice = '当前侧聊无法使用这条命令，输入已保留'; return;
    }
    this.text = ''; this.model.fields.text = ''; this.model.fields.select(0, 0); this.changed();
    this.openTool(name === 'reasoning' ? 'effort' : name);
  }
  private async finish(mode: string): Promise<void> {
    if (this.paused) { return; }
    const model = this.model;
    if (!mode || this.busy || !model || !this.active || !this.visible() || this.modelOpen) { return; }
    const name = this.text.startsWith('/') ? commandName(this.text) : '';
    if (name) { this.chooseCommand(name, this.text); return; }
    if (this.text === '/') { return; }
    const operation = GatewayHttp.begin('side');
    this.busy = true; this.generation++; this.notice = '';
    this.submitStatus = mode === 'queue' ? '正在请求排队' : mode === 'steer' ? '正在提交补充' : '发送中，等待电脑确认';
    try {
      this.preparing(model, mode);
      operation?.mark('feedback');
      if (!await model.save()) { this.unsaved = true; this.notice = '尚未保存，请保留正文并核对原侧聊'; return; }
      this.unsaved = false;
      if (!this.active || !this.visible()) { return; }
      operation?.mark('saved');
      const answer = await model.submit(mode, (preview, count) => {
        operation?.mark('claimed');
        if (this.active && this.visible() && model === this.model) { this.claimed(model, preview, count); }
      }, operation);
      operation?.mark(answer);
      if (!this.active || model !== this.model) { return; }
      if (answer === 'blocked') { this.notice = '未能核实发送条件，输入已保留'; this.refresh(); return; }
      // The parent can re-open a draft within the same UI frame. Discard
      // this input's presentation only after the matching receipt was settled.
      if (answer === 'confirmed' && model === this.model) {
        this.text = ''; this.quotes = []; this.files = []; this.expanded = -1;
        this.quoteVersion++; this.restore = true;
      }
      this.done(answer === 'confirmed' ? (mode === 'queue' ? '已排队' : mode === 'steer' ? '已补充' : '已发送') :
        answer === 'review' ? '未发出，请核对原侧聊' : '发送结果待确认，请在原侧聊的消息管理中核对');
    } finally {
      if (this.active) { this.preparing(model, ''); this.submitStatus = ''; this.busy = false; }
    }
  }
  @Builder
  private drawing() {
    SketchBoard({ initial: this.sourcePng, close: () => this.closeBoard(), back: cb => { this.leaveBoard = cb; },
      attach: async (data: ArrayBuffer): Promise<boolean> => {
        if (!this.board || !this.active || !this.model?.canUpload || this.model.files.length >= 10 ||
            data.byteLength > this.model.remainingBytes()) { return false; }
        return this.attachment('add', '', data);
      } })
  }
  @Builder
  private composerSheet() {
    Column() {
      ComposerSheetTitle({ title: this.modelOpen ? (this.effortStep ? '思考强度' : '选择模型') :
        this.attachmentOpen ? '添加侧聊附件' : '侧聊操作', available: !this.busy,
        close: () => this.closeSheet() })
      Scroll() {
        Column() {
          if (this.modelOpen && this.model?.readModels) {
            ModelPicker({ onStepChange: (efforts: boolean) => { this.effortStep = efforts; },
              currentModel: this.model.currentModel, currentEffort: this.model.currentEffort,
              readModels: this.model.readModels, effortFirst: this.effortFirst, applyLabel: '应用',
              applyModel: (catalog: ModelCatalog, id: string, effort: string) => { this.applyModel(catalog, id, effort); } })
              .enabled(!this.busy)
          } else if (this.toolsOpen && this.attachmentOpen && this.model?.canUpload) {
            ActionButton({ label: '草图绘制', secondary: true, quiet: true,
                available: this.files.length < 10 && this.model.remainingBytes() > 0, action: () => this.beginBoard(null) })
            ActionButton({ label: '上传本机文件', secondary: true, quiet: true,
              available: !this.paused && !this.busy && this.files.length < 10 && this.model.remainingBytes() > 0,
              action: () => this.openTool('upload') })
          } else if (this.toolsOpen && !this.attachmentOpen) {
            if (this.modelLabel) {
              SideChoice({ title: '侧聊模型和思考强度', icon: $r('sys.symbol.gearshape'),
                detail: this.modelLabel + (this.effortLabel ? ' · ' + this.effortLabel : ''),
                available: !this.checking, action: () => this.openTool('model') })
            }
            SideChoice({ title: '搜索侧聊内容', icon: $r('sys.symbol.magnifyingglass'), action: () => this.chooseAction('search') })
            if (this.uploadAvailable) {
              SideChoice({ title: '添加侧聊附件', icon: $r('sys.symbol.link'), action: () => this.openTool('attachments') })
            }
            if (this.canManage) {
              SideChoice({ title: '侧聊消息队列', icon: $r('sys.symbol.ellipsis_bubble'), action: () => this.chooseAction('manage') })
            }
            if (this.approvals) {
              SideChoice({ title: '查看侧聊审批', icon: $r('sys.symbol.list_bullet'), action: () => this.chooseAction('approvals') })
            }
            if (this.questions) {
              SideChoice({ title: '回答侧聊问题', icon: $r('sys.symbol.square_and_pencil'), action: () => this.chooseAction('questions') })
            }
            if (this.pendingReview && !this.questions && !this.approvals) {
              SideChoice({ title: '查看待回答的问题或审批', icon: $r('sys.symbol.bell'), action: () => this.chooseAction('review') })
            }
            if (this.canManage) {
              SideChoice({ title: '查询侧聊发送回执', icon: $r('sys.symbol.arrow_clockwise'), action: () => this.chooseAction('receipt') })
            }
            if (this.canStop) {
              SideChoice({ title: '停止侧聊任务', icon: $r('sys.symbol.xmark'),
                available: !this.checking, action: () => this.chooseAction('stop') })
            }
          }
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: PageMetrics.inset }).enabled(!this.paused && !this.busy)
      }.layoutWeight(1).width('100%').align(Alignment.TopStart)
    }.height('100%').width('100%').padding({ left: PageMetrics.group, right: PageMetrics.group })
  }
  @Builder
  private onlineActions() {
    if (this.text.startsWith('/') && commandName(this.text)) {
      ActionButton({ label: '打开', secondary: true, available: !this.paused && !this.busy && !this.checking,
        action: () => this.chooseCommand(commandName(this.text), this.text) })
    } else if (this.model && this.modes.includes('send')) {
      ComposerSend({ available: this.text !== '/' && !this.busy && !this.checking &&
        (!!this.text.trim() || !!this.quotes.length || !!this.files.length),
        action: () => { this.finish('send'); } })
    }
  }
  @Builder
  private quickAction(title: string, enabled: boolean, run: () => void) {
    Button({ type: ButtonType.Normal }) {
      Text(title).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.link'))
    }.constraintSize({ minHeight: PageMetrics.touch }).backgroundColor(Color.Transparent)
      .padding({ left: PageMetrics.control, right: PageMetrics.control }).enabled(enabled)
      .accessibilityText(title).onClick(() => { if (enabled) { run(); } })
  }
  build() {
    Scroll() {
      Column({ space: PageMetrics.pair }) {
        if (this.submitStatus) {
          Text(this.submitStatus).width('100%').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.ink'))
            .accessibilityText(this.submitStatus)
        }
        if (this.notice) {
          Text(this.notice).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger')).wordBreak(WordBreak.BREAK_ALL)
        }
        if (this.quotes.length) {
          Scroll() {
            Column() {
              ForEach(this.quotes, (quote: string, index: number) => {
                ComposerQuote({ numberLabel: index + 1, text: quote, expanded: this.expanded === index,
                  removable: !this.paused && !this.busy,
                  toggle: () => { this.expanded = index === this.expanded ? -1 : index; },
                  remove: () => { if (this.quotes[index] === quote) { this.remove(index); } } })
              }, (_quote: string, index: number) => String(this.quoteVersion) + ':' + String(index))
            }.width('100%')
          }.width('100%').constraintSize({ maxHeight: '22%' }).align(Alignment.TopStart)
        }
        if (!this.paused && this.commandRows().length) {
          CommandMenu({ names: this.commandRows(), query: this.text, choose: (name, query) => this.chooseCommand(name, query) })
        }
        Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
          this.quickAction('侧聊操作', !this.paused && !this.busy, () => this.openTool('tools'))
          ForEach(this.modes.filter(mode => mode === 'queue' || mode === 'steer'), (mode: string) => {
            this.quickAction(mode === 'queue' ? '排队发送' : '补充当前任务',
              !this.paused && !this.busy && !this.checking && this.text !== '/' &&
              (!!this.text.trim() || !!this.quotes.length || !!this.files.length), () => { this.finish(mode); })
          }, (mode: string) => mode)
        }.width('100%')
        Row({ space: PageMetrics.pair }) {
          TextArea({ text: this.text, controller: this.controller, placeholder: '撰写侧聊消息' })
            .id('side-draft').maxLength(100000).layoutWeight(1).constraintSize({ minHeight: PageMetrics.touch, maxHeight: PageMetrics.editorLimit })
            .animation(Motion.timing(Motion.press))
            .padding({ left: PageMetrics.group, right: PageMetrics.group, top: PageMetrics.control, bottom: PageMetrics.control })
            .fontSize(TypeScale.body).lineHeight(TypeScale.compactLine).fontColor($r('app.color.ink'))
            .placeholderColor($r('app.color.subtle')).caretColor($r('app.color.accent')).backgroundColor($r('app.color.panel'))
            .borderWidth(1).borderColor($r('app.color.separator')).borderRadius(PageMetrics.inset)
            .enabled(!this.busy).enterKeyType(EnterKeyType.NEW_LINE)
            .accessibilityText('撰写侧聊消息，回车换行').onFocus(() => this.editorFocused())
            .onBlur(() => { clearTimeout(this.selectionTimer); this.cursor?.blur(); this.focused = false; this.activity(); })
            .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { this.cursor?.touch(); } })
            .onEditChange((editing: boolean) => { if (!editing) { this.cursor?.stopEditing(); } })
            .onChange((text: string, preview?: PreviewText) => {
              this.cursor?.edit(this.text !== text, preview);
              if (!this.active || !this.model || this.busy || this.text === text) { return; }
              this.text = text; this.model.fields.text = text;
              this.model.fields.select(this.model.fields.start, this.model.fields.end); this.changed();
            })
            .onTextSelectionChange((start: number, end: number) => {
              if (!this.active || !this.model || this.busy || start < 0 || end < 0) { return; }
              if (this.cursor && !this.cursor.selection(start, end)) { return; }
              const fields = this.model.fields;
              if (fields.start !== start || fields.end !== end) { fields.select(start, end); this.changed(); }
            })
          if (this.paused) {
            if (this.resumeAction) {
              Button(this.resumeAction).fontSize(TypeScale.note).fontColor($r('app.color.accent'))
                .backgroundColor(Color.Transparent).constraintSize({ minWidth: PageMetrics.touch, minHeight: PageMetrics.touch })
                .padding(0).onClick(this.resumeTap)
            } else { ComposerSend({ available: false, recovering: true }) }
          } else { this.onlineActions() }
        }.width('100%').alignItems(VerticalAlign.Bottom)
          .bindContentCover(this.board, this.drawing(), {
            enableSafeArea: true, backgroundColor: $r('app.color.paper'), transition: Motion.enter(Motion.cover, 0, 18),
            onWillDismiss: () => this.leaveBoard(), onDisappear: () => this.closeBoard()
          })
          .bindSheet(this.toolsOpen || this.modelOpen, this.composerSheet(), {
            height: this.toolsHeight(), showClose: false, dragBar: false, backgroundColor: $r('app.color.paper'),
            onWillDismiss: (request: DismissSheetAction) => { if (!this.busy) { this.closeSheet(); request.dismiss(); } }
          })
        if (this.progress) {
          LoadingProgress().width(18).height(18).color($r('app.color.accent')).accessibilityLevel('no')
            .transition(Motion.enter(Motion.selection))
          Text(this.progress).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
        }
        ForEach(this.files, (file: DraftFile) => {
          Column({ space: PageMetrics.pair }) {
            Text(file.name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
            Text(file.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor(file.checking ? $r('app.color.danger') : $r('app.color.subtle'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
              if (file.preview && this.model?.canUpload) {
              ActionButton({ label: '预览与标注', quiet: true, action: () => this.beginBoard(file.preview) })
            }
            if (file.checking && this.model?.canUpload) {
                ActionButton({ label: '核对上传', secondary: true, available: !this.paused && !this.busy && !this.modelOpen,
                  action: () => { this.attachment('check', file.id); } }).accessibilityText('核对上传 ' + file.name)
              }
              ActionButton({ label: '移除附件', secondary: true, quiet: true, available: !this.paused && !this.busy && !this.modelOpen,
                action: () => { this.attachment('remove', file.id); } }).accessibilityText('移除附件 ' + file.name)
            }.width('100%')
          }.width('100%').alignItems(HorizontalAlign.Start)
        }, (file: DraftFile) => file.id + ':' + String(file.checking))
        if (this.unsaved) {
          ActionButton({ label: '放弃未保存的修改', danger: true, available: !this.paused && !this.busy, action: () => { this.discard(); } })
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
    }.width('100%').constraintSize({ maxHeight: '48%' }).align(Alignment.Bottom)
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
}
