import { MessageTabs } from './MessageTabs';
import { Motion } from './Motion';
import { EditorCursor } from './EditorCursor';
import { SketchBoard } from './SketchBoard';
import { CommandMenu } from './CommandMenu';
import { commandName, commandArgument, commandMatches, commandLabel, goalLabel, goalActions, goalSummary } from '../services/ComposerCommands';
import { LengthMetrics } from '@kit.ArkUI';
import { ArchiveObject } from '../services/OfflineArchive';
import { ComposerChoice, ComposerSheetTitle, ComposerSend, ComposerGoal, ComposerQuote } from './ComposerControls';
import { effortName, permissionLabel, PermissionCatalog, PermissionOption } from '../services/NativeDraft';
import { ModelPicker } from './ModelPicker';
import { DraftFile, ModelCatalog, NativeDraft, SkillChoice, SkillPage } from '../services/NativeDraft';
import { ActionButton, ReadingAction } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct DraftPanel {
  model: NativeDraft | null = null;
  @Prop paused: boolean = false;
  registerPreview: (adopt: (model: NativeDraft, take: (text: string) => boolean, sameOwner: boolean) => void) => void = () => {};
  beginFollowing?: () => void;
  registerFollowing?: (adopt: (take: () => boolean) => boolean) => void;
  followingRoom?: (empty: boolean) => void;
  private localStart: number = 0;
  private localEnd: number = 0;
  private localEdit: boolean = false;
  private localComposing: boolean = false;
  private attachPreview(model: NativeDraft, take: (text: string) => boolean, sameOwner: boolean): void {
    if (!this.active || this.model) { return; }
    const preview = this.text;
    this.model = model;
    const edited = this.localEdit && take(this.text);
    if (edited) { model.fields.select(this.localStart, this.localEnd); }
    this.sync();
    if (edited) { this.changed(); }
    // An already focused preview will not receive another onFocus when
    // its verified editor arrives. Never transfer a conflicting selection.
    if (sameOwner && this.focused && !this.review && !this.localComposing &&
        this.text === preview && (edited || (!this.localEdit && !preview))) {
      this.bindFocusedEditor();
    }
    this.localEdit = false; this.localComposing = false;
  }
  @Prop resumeAction: string = '';
  @Prop pendingReview: boolean = false;
  reviewReturned: () => void = () => {};
  resumeTap: () => void = () => {};
  @Prop canManage: boolean = false;
  @Prop canStop: boolean = false;
  manage: (section?: string) => void = () => {};
  registerOutbox: (open: () => boolean) => void = () => {};
  @State attachmentOpen: boolean = false;
  @State sendingOptions: boolean = false;
  @Prop shortViewport: boolean = false;
  @Prop settingsPending: boolean = false;
  @State narrow: boolean = false;
  private optionVersion: number = -1;
  private chooseDelivery(): void {
    if (!this.active || this.paused || this.sending || this.settingsPending || this.review || !this.model ||
        !this.modes.some((mode: string) => this.model?.allows(mode) === true)) { return; }
    this.closeSheet(false); this.optionVersion = this.version; this.sendingOptions = true; this.activity();
  }
  private deliver(mode: string): void {
    if (this.settingsPending || !this.sendingOptions || this.optionVersion !== this.version || this.paused || !this.active ||
        this.sending || this.review || !this.model) { return; }
    if (mode === 'local') {
      if (!this.model.canQueue()) { return; }
      this.closeSheet(); this.enqueue(); return;
    }
    if (!['queue', 'steer'].includes(mode) || !this.modes.includes(mode) || !this.model.allows(mode)) { return; }
    this.closeSheet(); this.sendOrChoose(mode);
  }
  private showLocal(): boolean {
    if (!this.active || !this.model || this.paused || this.sending || this.editing || this.board ||
        this.commandBusy || this.review) { return false; }
    this.closeSheet(false);
    this.sync();
    this.expanded = true;
    this.activity();
    return true;
  }
  private selectMessages(section: string): void {
    if (!this.canManage || this.paused || !this.active || this.editing || this.sending || this.review ||
        !['gateway', 'review'].includes(section)) { return; }
    this.closeSheet();
    this.manage(section);
  }
  private async takePending(): Promise<void> {
    const model = this.model, item = this.outbox[this.outboxIndex];
    if (!model || !this.active || this.paused || this.sending || this.review || this.editing ||
        !this.expanded || !item || !model.canReturnPending(item)) { return; }
    this.sending = true;
    try {
      if (this.worker && !await this.worker) { return; }
      if (this.modified && !await this.persist()) { return; }
      if (!this.active || this.paused || this.model !== model || !this.expanded ||
          this.outbox[this.outboxIndex] !== item || !model.canReturnPending(item)) { return; }
      await model.takePending(item);
      if (!this.active || this.model !== model) { return; }
      this.sync(); this.error = ''; this.restoreSelection = true; this.closeSheet();
    } catch {
      this.review = model.needsReview();
      this.error = this.review ? '转入结果待确认，请重新打开本机记录核对' : '草稿或待发记录已变化，请重新打开核对';
    } finally { this.sending = false; }
  }
  stop: () => void = () => {};
  writing: (active: boolean) => void = () => {};
  private focused: boolean = false;
  newChat: (() => void) | null = null;
  composerAction: (version: string, action: string, objective: string) => Promise<string> = async () => 'blocked';
  recheckGoal: () => void = () => {};
  @State commandSheet: string = '';
  @State commandError: string = '';
  @State commandBusy: boolean = false;
  @State objective: string = '';
  @State goalState: string = '';
  @State goalText: string = '';
  @State goalPending: boolean = false;
  @State commands: string[] = [];
  @State contextSummary: string = '';
  @State sessionSummary: string = '';
  private commandVersion: string = '';
  private commandSource: string = '';
  private commandFromInput: boolean = false;

  private syncCommands(model: NativeDraft): void {
    const names: string[] = [];
    if (model.unconfirmedGoal && model.canGoal && model.composerVersion && model.composerVersion !== model.unconfirmedGoal) {
      model.unconfirmedGoal = '';
    }
    this.goalPending = !!model.unconfirmedGoal;
    if (model.online()) {
      if (model.canGoal) { names.push('goal'); }
      if (model.canPlan) { names.push('plan', 'default'); }
      if (model.readModels) { names.push('model', 'reasoning'); }
      if (model.readPermissions) { names.push('permissions'); }
      if (model.skillsEnabled()) { names.push('skills'); }
      if (model.contextSummary || model.canCompact) { names.push('context'); }
      if (model.canCompact) { names.push('compact'); }
      names.push('status');
      if (this.newChat) { names.push('new'); }
    }
    this.commands = names;
    this.contextSummary = model.contextSummary || '';
    this.sessionSummary = model.sessionSummary || '';
    if (this.commandSheet === 'goal' || this.commandSheet === 'compact' || this.commandSheet === 'context') {
      if (this.commandVersion && this.commandVersion !== model.composerVersion) { this.commandError = '会话已变化，请关闭后重新打开'; }
      return;
    }
    this.goalState = model.goalStatus || ''; this.goalText = model.goalObjective || '';
  }
  private goalLine(): string {
    if (this.commandSheet || this.commandRows().length || this.outbox.length || this.review) { return ''; }
    return goalSummary(this.goalState, this.goalText, this.commands.includes('goal'), this.goalPending);
  }
  private goalSheetHeight(): number {
    if (!this.goalState) { return this.blockedGoalText() || !this.modes.includes('send') ? 360 : 300; }
    if (this.goalState === 'paused' || this.goalState === 'complete') { return 394; }
    return this.goalText.length > 90 || this.goalText.includes('\n') ? 394 : 274;
  }
  private blockedGoalText(): boolean {
    return !!(this.files.length || this.skills.length || this.quotes.length);
  }
  private goalEditorReady(): boolean {
    return !!this.model && !!this.commandVersion && this.model.composerVersion === this.commandVersion &&
      this.commands.includes('goal') && this.model.canGoal && !this.goalPending && !this.commandBusy &&
      !this.paused && !this.review && !this.blockedGoalText();
  }
  private holdGoal(version: string): void {
    if (this.commandSheet !== 'goal' || !this.model || this.model.composerVersion !== version) { return; }
    this.model.unconfirmedGoal = version; this.goalPending = true;
  }
  private commandRows(): string[] {
    if (!this.text.startsWith('/') || this.review || this.editing || this.sending || this.outbox.length || this.commandSheet) {
      return [];
    }
    return commandMatches(this.text, this.commands);
  }
  private replaceInput(text: string): void {
    if (!this.model) { return; }
    this.text = text; this.model.fields.text = text; this.model.fields.select(text.length, text.length);
    this.changed(); this.commandError = '';
    const revision = this.version;
    clearTimeout(this.selectionTimer);
    this.selectionTimer = setTimeout(() => {
      if (this.active && this.focused && this.version === revision) { this.controller.setTextSelection(text.length, text.length); }
    }, 0);
  }
  private chooseCommand(name: string, source: string, fromInput: boolean = true): void {
    if (this.paused) { return; }
    const model = this.model;
    if (!this.active || !model || source !== this.text || this.review || this.editing || this.sending ||
        this.commandBusy || this.outbox.length || this.extra) { return; }
    if (!this.commands.includes(name)) { this.commandError = '当前会话无法使用 /' + name; return; }
    if (name === 'goal' && this.goalPending) {
      this.commandError = '目标结果待核对，请在原会话查看最新状态'; return;
    }
    const argument = fromInput ? commandArgument(source) : '';
    if (argument && !['goal', 'plan', 'default'].includes(name)) {
      this.commandError = '此命令不接收正文，请单独使用 /' + name; return;
    }
    this.closeSheet(false); this.commandError = '';
    if (name === 'new') {
      this.replaceInput(''); this.activity(); this.newChat?.(); return;
    }
    if (['goal', 'status', 'context', 'compact'].includes(name)) {
      if (name === 'goal' && fromInput && argument && model.plan && !this.blockedGoalText()) {
        model.plan = false; this.plan = false; this.changed();
      }
      if (fromInput && !argument) { this.replaceInput(''); }
      this.commandVersion = model.composerVersion; this.commandSource = this.text; this.commandFromInput = fromInput;
      this.goalState = model.goalStatus; this.goalText = model.goalObjective;
      this.objective = argument || (this.goalState === 'paused' ? this.goalText : '');
      this.commandSheet = name; this.activity(); return;
    }
    if (name === 'plan' || name === 'default') {
      if (!model.canPlan) { return; }
      model.plan = name === 'plan'; this.syncOptions();
      this.replaceInput(argument); this.activity(); return;
    }
    this.replaceInput('');
    this.openTool(name === 'reasoning' ? 'effort' : name);
  }
  private sendOrChoose(mode: string): void {
    if (this.paused) { return; }
    const name = commandName(this.text);
    if (name) { this.chooseCommand(name, this.text); return; }
    if (this.text === '/') { return; }
    this.submit(mode);
  }
  private canAct(action: string): boolean {
    if (this.paused || !this.model || this.commandBusy || this.sending || this.review || !this.commandVersion ||
        this.commandVersion !== this.model.composerVersion || this.commandSource !== this.text) { return false; }
    if (action === 'compact') { return this.model.canCompact; }
    if (action === 'resume' && this.goalState === 'paused' && this.objective.trim() !== this.goalText) { return false; }
    if (this.goalPending || !this.model.canGoal || !goalActions(this.goalState, this.modes.includes('send')).includes(action)) { return false; }
    if (action === 'create' || action === 'edit') {
      if (!this.goalEditorReady()) { return false; }
      return !!this.objective.trim() && this.objective.length <= 4000 &&
        (action !== 'edit' || this.objective.trim() !== this.goalText);
    }
    return true;
  }
  private async executeCommand(action: string): Promise<void> {
    if (!this.active || !this.canAct(action)) { return; }
    const version = this.commandVersion, sheet = this.commandSheet, source = this.commandSource;
    const writing = action === 'create' || action === 'edit';
    const objective = writing ? this.objective.trim() : '';
    if (action === 'cancel' && !await this.confirm('取消当前目标？', this.goalText, '取消目标')) { return; }
    if (!this.active || !sheet || sheet !== this.commandSheet || version !== this.commandVersion ||
        !this.canAct(action) || !this.model) { return; }
    this.commandBusy = true; this.commandError = '';
    try {
      const result = await this.composerAction(version, action, objective);
      if (!this.active || sheet !== this.commandSheet || version !== this.commandVersion) { return; }
      if (result !== 'submitted') {
        if (result !== 'blocked') { this.holdGoal(version); }
        this.commandError = result === 'blocked' ? '未提交，请核对当前会话和目标' : '结果待确认，请在原会话核对，勿重复提交';
        this.commandVersion = ''; return;
      }
      if (action === 'create' || action === 'resume') { this.model.plan = false; this.plan = false; this.changed(); }
      if (this.commandFromInput && source && source === this.text && (!commandArgument(source) || writing)) { this.replaceInput(''); }
      this.closeSheet(); this.syncOptions();
    } catch { this.holdGoal(version); this.commandVersion = ''; this.commandError = '操作结果待确认，请核对原会话'; }
    finally { this.commandBusy = false; }
  }
  inline: boolean = false;
  registerBack: (back: () => boolean) => void = () => {};
  private activity(): void {
    this.writing(this.focused || this.openQuote >= 0 || this.sendingOptions || this.expanded || this.attachmentOpen || !!this.commandSheet || this.permissionOpen || this.toolsOpen || this.modelOpen || this.skillsOpen || this.modeOpen);
  }
  private inputBlur(): void {
    clearTimeout(this.selectionTimer); this.cursor?.blur();
    this.focused = false; this.activity();
    if (!this.inline) { this.flush(); }
  }
  measureSend: (model: NativeDraft, visible: () => boolean) => void = () => {};
  private sendVisible: boolean = false;
  private measured: boolean = false;
  private observeSend(mode: string, visible: boolean): void {
    if (mode !== 'send') { return; }
    this.sendVisible = visible;
    const current = (): boolean => this.active && this.sendVisible && !this.version && !this.sending &&
      !this.busy && !this.review && !this.modelOpen && !this.editing && !this.modified;
    if (!this.measured && this.model && current()) {
      this.measured = true; this.measureSend(this.model, current);
    }
  }
  submit: (mode: string) => void = () => {};
  applyModel: (catalog: ModelCatalog, model: string, effort: string) => void = () => {};
  @State modelOpen: boolean = false;
  applyPermission: (catalog: PermissionCatalog, preset: string, confirmed: boolean) => void = () => {};
  @State permissionOpen: boolean = false;
  @State permissionText: string = '';
  @State permissionError: string = '';
  // Preserve the exact instance issued by DraftTransfer across the UI boundary.
  // ArkUI can wrap objects in @State, breaking the stale-catalog identity check.
  private permissionCatalog: PermissionCatalog | null = null;
  @State permissionsLoaded: boolean = false;
  @State selectedPermission: string = '';
  private permissionRequest: number = 0;
  private async readPermissions(): Promise<void> {
    if (!this.active || !this.permissionOpen || !this.model?.readPermissions) { return; }
    const request = ++this.permissionRequest;
    this.permissionsLoaded = false; this.permissionCatalog = null; this.permissionError = ''; this.selectedPermission = '';
    try {
      const catalog = await this.model.readPermissions();
      if (!this.active || request !== this.permissionRequest || !this.permissionOpen) { return; }
      this.permissionCatalog = catalog; this.selectedPermission = catalog.mode; this.permissionsLoaded = true;
    } catch {
      if (this.active && request === this.permissionRequest) { this.permissionError = '暂时无法核对当前权限'; }
    }
  }
  private async confirmPermission(): Promise<void> {
    const catalog = this.permissionCatalog, preset = this.selectedPermission;
    if (!this.active || !this.permissionOpen || this.sending || this.review || !catalog?.allows(preset)) { return; }
    const choice = catalog.options?.find((row: PermissionOption) => row.preset === preset);
    const web = !!choice?.label;
    if (web && !await this.confirm('更改 DSH 权限？', choice!.label + '\n' + choice!.reason, '确认更改')) { return; }
    const full = !web && preset === 'full-access';
    if (full && !await this.confirm('允许完全访问？',
      '此对话将能在工作区外读写文件、运行命令并访问网络，操作前无需逐次确认。', '允许完全访问')) { return; }
    if (!this.active || !this.permissionOpen || this.sending || this.review || this.permissionCatalog !== catalog ||
        this.selectedPermission !== preset || this.model?.permissionMode !== catalog.mode) { return; }
    this.closeSheet(); this.applyPermission(catalog, preset, full || web);
  }
  private permissionDetail(row: PermissionOption): string {
    if (row.label) { return row.reason || row.preset; }
    if (!row.available) { return row.reason || '当前接入不支持此选项'; }
    return row.preset === 'ask' ? '需要额外权限时询问你' : row.preset === 'auto-review' ?
      '由审查模型评估额外权限请求' : '可访问工作区外的文件和网络，无需逐次确认';
  }
  chooseProject: () => void = () => {};
  uploadSketch: (data: ArrayBuffer) => Promise<boolean> = async () => false;
  upload: (id: string, imageOnly?: boolean) => void = () => {};
  @State toolsOpen: boolean = false;
  @State board: boolean = false;
  private sourcePng: ArrayBuffer | null = null;
  private leaveBoard: () => void = () => {};
  private beginBoard(source: ArrayBuffer | null): void {
    if (this.paused) { return; }
    if (!this.active || !this.model?.canUpload || this.board) { return; }
    this.closeSheet(); this.sourcePng = source; this.board = true; this.writing(true);
  }
  private closeBoard(): void {
    this.board = false; this.sourcePng = null; this.leaveBoard = () => {}; this.activity();
  }

  @State modeOpen: boolean = false;
  @State effortFirst: boolean = false;
  @State effortStep: boolean = false;
  private closeSheet(notify: boolean = true): void {
    if (this.commandSheet) {
      this.commandSheet = ''; this.commandError = ''; this.commandVersion = ''; this.objective = '';
      this.goalState = this.model?.goalStatus || ''; this.goalText = this.model?.goalObjective || '';
    }
    if (this.skillsOpen) { this.skillRequest++; this.skillLoading = false; this.result = null; }
    this.permissionRequest++; this.permissionOpen = false; this.permissionsLoaded = false; this.permissionCatalog = null;
    this.openQuote = -1; this.sendingOptions = false; this.optionVersion = -1;
    this.expanded = false; this.attachmentOpen = false;
    if (this.modelOpen && this.model) {
      this.modelLabel = this.model.namedModel || this.model.currentModel || (this.model.readModels ? '模型' : '');
    }
    this.toolsOpen = false; this.modelOpen = false; this.modeOpen = false; this.skillsOpen = false;
    if (notify) { this.activity(); }
  }
  private chooseAttachment(imageOnly: boolean): void {
    if (!this.active || this.paused || !this.attachmentOpen || this.sending || this.review ||
        this.editing || !this.model?.canUpload || this.model.files.length >= 10 || this.model.remainingBytes() < 1) { return; }
    this.closeSheet(); this.upload('', imageOnly);
  }
  private openTool(tool: string): void {
    if (this.paused) { return; }
    if (!this.active || this.sending || this.review || this.editing ||
        this.settingsPending && ['model', 'effort', 'permissions'].includes(tool)) { return; }
    this.closeSheet(false);
    if (tool === 'tools') { this.toolsOpen = true; }
    else if (tool === 'permissions' && this.model?.readPermissions) {
      this.permissionOpen = true; this.readPermissions();
    }
    else if (tool === 'mode' && this.model?.canPlan) { this.modeOpen = true; }
    else if (tool === 'model' || tool === 'effort') {
      if (!this.model?.readModels) { this.activity(); return; }
      this.effortFirst = tool === 'effort'; this.effortStep = this.effortFirst; this.modelOpen = true;
    } else if (tool === 'skills' && this.model?.skillsEnabled()) {
      this.skillsOpen = true; this.findSkills();
    } else if (tool === 'upload' && this.model?.canUpload) { this.attachmentOpen = true; }
    else if (tool === 'project' && this.model?.canAttach) { this.chooseProject(); }
    this.activity();
  }
  private setPlan(plan: boolean): void {
    if (!this.modeOpen || !this.active || this.sending || this.review || !this.model?.canPlan) { return; }
    if (plan !== this.plan) { this.togglePlan(); }
    this.closeSheet();
  }
  registerFiles: (changed: (dirty: boolean) => void) => void = () => {};
  @State files: DraftFile[] = [];
  @State modes: string[] = [];
  @State modelLabel: string = '';
  @State effortLabel: string = '';
  @State uploadAvailable: boolean = false;
  @State plan: boolean = false;
  @State skillsOpen: boolean = false;
  @State skillLoading: boolean = false;
  @State skills: string[] = [];
  @State result: SkillPage | null = null;
  @State query: string = '';
  @State skillNotice: string = '';
  private search: string = '';
  private skillRequest: number = 0;
  @State names: Map<string, string> = new Map<string, string>();
  prefilled: boolean = false;
  register: (save: () => Promise<boolean>, quote: (text: string, key: string) => boolean, flush: () => Promise<boolean>) => void = () => {};
  private controller: TextAreaController = new TextAreaController();
  private cursor: EditorCursor | null = null;
  private version: number = 0;
  private stored: number = 0;
  private active: boolean = false;
  private worker: Promise<boolean> | null = null;
  private timer: number = -1;
  private selectionTimer: number = -1;
  private restoreSelection: boolean = true;
  @State text: string = '';
  @State quotes: ArchiveObject[] = [];
  private quoteVersion: number = 0;
  @State outbox: ArchiveObject[] = [];
  @State extra: string = '';
  @State error: string = '';
  @State openQuote: number = -1;
  @State quoteLimit: number = 226;
  @State expanded: boolean = false;
  @State outboxIndex: number = 0;
  @State review: boolean = false;
  @State editing: string = '';
  @State replacement: string = '';
  private original: string = '';
  private discarded: boolean = false;
  @State busy: boolean = false;
  @State sending: boolean = false;
  @State ready: boolean = false;
  @State modified: boolean = false;
  aboutToAppear(): void {
    this.active = true;
    if (this.model) { this.sync(); }
    else { this.registerPreview((model, take, sameOwner) => this.attachPreview(model, take, sameOwner)); }
    this.registerFollowing?.(take => {
      if (!this.active || !this.model || this.paused || this.text || this.review || this.sending || this.busy ||
          this.editing || this.board || this.toolsOpen || this.modelOpen || this.permissionOpen || this.skillsOpen ||
          this.commandSheet || this.commandBusy || this.modeOpen || !take()) { return false; }
      this.restoreSelection = true; this.sync(); this.changed(); return true;
    });
    if (this.inline && this.prefilled) { this.changed(); }
    this.registerOutbox(() => this.showLocal());
    this.registerBack(() => {
      if (this.expanded && this.editing) { this.cancelEdit(); return true; }
      if (this.openQuote >= 0 || this.sendingOptions || this.expanded || this.attachmentOpen) { if (!this.sending) { this.closeSheet(); } return true; }
      if (this.commandBusy) { return true; }
      if (this.commandSheet || this.permissionOpen || this.toolsOpen || this.modelOpen || this.modeOpen || this.skillsOpen) { this.closeSheet(); return true; }
      if (this.editing) { this.cancelEdit(); return true; }
      return this.sending;
    });
    this.registerFiles((dirty: boolean) => { if (this.active) { this.syncOptions(); if (dirty) { this.changed(); } } });
    this.register(() => this.leave(), (text: string, key: string) => this.quote(text, key), () => this.flush());
  }
  aboutToDisappear(): void {
    this.cursor?.close(); this.cursor = null;
    this.active = false; this.skillRequest++; clearTimeout(this.selectionTimer); clearTimeout(this.timer);
    if (!this.inline && this.modified && !this.sending && !this.discarded) { this.flush(); }
  }
  private sync(): void {
    const model = this.model!;
    if (this.openQuote >= 0 && !this.sameQuote(this.openQuote, this.quotes[this.openQuote])) { this.openQuote = -1; }
    this.text = model.fields.text; this.quoteVersion++; this.quotes = model.fields.quotes.slice();
    this.outbox = model.pending().slice();
    this.outboxIndex = Math.min(this.outboxIndex, Math.max(0, this.outbox.length - 1));
    this.syncOptions();
    this.review = model.needsReview(); this.extra = model.extras(); this.ready = model.canQueue();
  }
  private syncOptions(): void {
    const model = this.model!;
    this.files = model.files.slice();
    this.skills = model.skillIds.slice(); this.plan = model.plan;
    this.modelLabel = model.namedModel || model.currentModel || (model.readModels ? '模型' : '');
    this.effortLabel = this.modelLabel ? effortName(model.currentEffort) || model.currentEffort || '' : '';
    const shownPermission = model.permissionMode || model.displayedPermission;
    this.permissionText = model.permissionTitle || (shownPermission ? permissionLabel(shownPermission) : '');
    if (this.permissionOpen && (!model.readPermissions ||
        this.permissionCatalog && model.permissionMode !== this.permissionCatalog.mode)) { this.closeSheet(); }
    this.uploadAvailable = model.canUpload;
    if (this.modelOpen && !model.readModels) { this.closeSheet(); }
    this.modes = model.onlineModes(); this.ready = model.canQueue(); this.syncCommands(model);
  }
  private removeFile(id: string): void {
    if (this.paused) { return; }
    if (!this.active || this.sending || this.review || this.editing) { return; }
    this.model!.removeFile(id); this.syncOptions(); this.changed();
    if (this.inline) { this.flush(); }
  }
  private togglePlan(): void {
    if (this.paused) { return; }
    if (!this.active || this.sending || this.review || !this.model?.canPlan) { return; }
    this.model.plan = !this.plan; this.syncOptions(); this.changed();
  }
  private toggleSkill(id: string): void {
    if (this.paused) { return; }
    if (!this.active || this.sending || this.review || this.skillLoading || !this.result || !this.skillsOpen) { return; }
    try {
      this.model!.toggleSkill(id, this.result);
      this.syncOptions(); this.changed();
      this.skillNotice = this.skills.some((selected: string) => !this.names.has(selected)) ?
        '有技能未在当前目录中找到，请移除后重新选择' : this.result.cached ? '正在显示缓存，提交时会重新核对' : '';
    } catch (error) { this.skillNotice = (error as Error).message; }
  }
  private editSearch(text: string): void {
    if (text === this.query) { return; }
    this.query = text;
    this.skillRequest++; this.skillLoading = false; this.result = null; this.skillNotice = '';
  }
  private async findSkills(offset: number = 0): Promise<void> {
    if (!this.active || !this.skillsOpen || this.sending || this.review || !this.model?.skillsEnabled()) { return; }
    const request = ++this.skillRequest;
    if (!offset) { this.search = this.query.trim(); }
    this.skillLoading = true; this.skillNotice = ''; this.result = null;
    try {
      const page = await this.model.skills(this.search, offset);
      if (!this.active || !this.skillsOpen || request !== this.skillRequest) { return; }
      const names = new Map<string, string>();
      for (const row of page.rows.concat(page.selected)) { names.set(row.id, row.name); }
      this.names = names;
      this.result = page;
      if (page.selected.length !== this.skills.length) { this.skillNotice = '有技能未在当前目录中找到，请移除后重新选择'; }
      else if (page.cached) { this.skillNotice = '正在显示缓存，提交时会重新核对'; }
    } catch {
      if (this.active && request === this.skillRequest) { this.skillNotice = '暂时无法读取技能，请重新搜索'; }
    } finally { if (this.active && request === this.skillRequest) { this.skillLoading = false; } }
  }
  private showModels(): void {
    if (this.modelOpen) { this.closeSheet(); } else { this.openTool('model'); }
  }
  private showSkills(): void {
    if (this.skillsOpen) { this.closeSheet(); } else { this.openTool('skills'); }
  }
  private quote(text: string, key: string): boolean {
    if (this.paused || !this.active || !this.model || this.editing || this.sending || this.review ||
        this.board || this.commandBusy || this.commandSheet || this.extra) { return false; }
    try {
      this.model.addQuote(text, key);
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({ message: (error as Error).message });
      return false;
    }
    this.quoteVersion++; this.quotes = this.model.fields.quotes.slice(); this.openQuote = -1; this.changed();
    try { this.getUIContext().getFocusController().requestFocus('native-draft'); }
    catch { /* The quote is retained even if the editor lost focus. */ }
    return true;
  }
  // A re-index after removing a different chip must not retarget a queued tap.
  private sameQuote(index: number, expected: ArchiveObject): boolean {
    const current = this.model?.fields.quotes[index];
    return !!expected && !!current && expected['text'] === current['text'] &&
      expected['source'] === current['source'] && expected['provider'] === current['provider'];
  }
  private displayQuote(index: number, expected: ArchiveObject): void {
    if (this.paused || !this.active || this.sending || this.editing || this.board || this.commandBusy ||
        !this.sameQuote(index, expected)) { return; }
    this.closeSheet(false); this.openQuote = index; this.activity();
  }
  private remove(index: number, expected: ArchiveObject = this.quotes[index]): void {
    if (this.paused || !this.active || this.sending || this.review || this.editing || this.commandBusy ||
        !this.sameQuote(index, expected)) { return; }
    this.model!.fields.quotes.splice(index, 1);
    this.quoteVersion++; this.quotes = this.model!.fields.quotes.slice(); this.openQuote = -1; this.changed();
  }
  private changed(): void {
    this.version++; this.modified = true;
    this.followingRoom?.(!this.text && !this.files.length && !this.quotes.length && !this.skills.length && !this.plan);
    clearTimeout(this.timer);
    if (!this.inline) { this.timer = setTimeout(() => { this.flush(); }, 180); }
  }
  private async leave(): Promise<boolean> {
    if (this.sending) { return false; }
    if (this.expanded && this.editing) { await this.cancelEdit(); return false; }
    if (this.openQuote >= 0 || this.sendingOptions || this.expanded || this.attachmentOpen) { this.closeSheet(); return false; }
    if (this.modelOpen) { this.showModels(); return false; }
    if (this.skillsOpen) { this.showSkills(); return false; }
    if (this.commandSheet || this.permissionOpen || this.toolsOpen || this.modeOpen) { this.closeSheet(); return false; }
    if (this.editing) { await this.cancelEdit(); return false; }
    if (await this.flush()) { return !this.sending && !this.modified; }
    if (!this.active || this.sending) { return false; }
    const revision = this.version;
    const exit = await this.confirm('还有未保存的修改', '离开会丢失未保存的输入。可以先返回编辑器复制文字。', '放弃修改');
    if (!exit || revision !== this.version || this.busy || this.sending) { return false; }
    this.discarded = true; clearTimeout(this.timer);
    return true;
  }
  private flush(): Promise<boolean> {
    clearTimeout(this.timer);
    if (this.discarded || this.sending) { return Promise.resolve(false); }
    if (!this.modified) { return Promise.resolve(true); }
    if (!this.worker) {
      this.worker = this.persist().finally(() => { this.worker = null; });
    }
    return this.worker;
  }
  private async persist(): Promise<boolean> {
    this.busy = true;
    try {
      while (this.stored !== this.version) {
        const saving = this.version;
        await this.model!.store();
        this.stored = saving;
      }
      this.modified = false; this.error = '';
      if (this.active) { this.ready = this.model!.canQueue(); }
      return true;
    } catch {
      this.error = this.model?.desktopConflict ? this.model.desktopConflict + '，当前输入尚未保存。请先复制文字再核对原会话。' :
        this.text.length > 100000 ? '尚未保存，请将正文缩短至 100000 字符以内' :
        '尚未保存，请重试或复制文字后重新打开'; return false;
    } finally { this.busy = false; }
  }
  private async enqueue(): Promise<void> {
    if (this.paused) { return; }
    if (!this.active || this.editing || this.sending || !this.ready || this.review) { return; }
    clearTimeout(this.timer); this.sending = true;
    try {
      // Blur can start an autosave in the same gesture as the button.
      // Drain it first. A complete draft must survive a lost queue result.
      if (this.worker && !await this.worker) { return; }
      if (this.modified && !await this.persist()) { return; }
      if (this.paused || !this.active || !this.model!.canQueue()) { return; }
      if (this.model!.fields.serialized().length > 100000) {
        this.error = '正文与引用合计超过 100000 字符，请缩短后存入'; return;
      }
      await this.model!.store(true);
      this.stored = this.version; this.modified = false; this.error = ''; this.openQuote = -1;
      this.sync();
    } catch {
      this.review = this.model!.needsReview();
      this.error = this.review ? '存入结果待确认，请重新打开本机记录核对' : '未能存入待发，请核对本机记录';
      this.ready = this.model!.canQueue();
    } finally { this.sending = false; }
  }
  private async saveLocalBody(clear: boolean): Promise<void> {
    const model = this.model, version = this.version;
    if (!model?.copyOnly() || this.paused || !this.active || this.busy || this.sending || this.editing) { return; }
    if (clear) {
      if (!this.text || !await this.confirm('清除正文？', '只清除此本机草稿的输入正文，保留引用和原对话。', '清除') ||
          !this.active || this.paused || model !== this.model || this.version !== version || this.busy || this.sending) { return; }
      this.text = ''; model.fields.text = ''; model.fields.select(0, 0); this.changed();
    }
    if (await this.flush() && this.active && !this.modified && model === this.model) {
      this.getUIContext().getPromptAction().showToast({ message: clear ? '已清除正文' : '已保存本机草稿' });
    }
  }
  private async confirm(title: string, message: string, action: string): Promise<boolean> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({ title, message,
        buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: action, color: $r('app.color.danger') }] });
      return result.index === 1;
    } catch { return false; }
  }
  private async cancelEdit(): Promise<void> {
    if (this.sending) { return; }
    const id = this.editing, text = this.replacement;
    if (text !== this.original && !await this.confirm('放弃这次修改？', '原待发消息会保留。', '放弃修改')) { return; }
    if (this.active && this.editing === id && this.replacement === text && !this.sending) {
      this.editing = ''; this.replacement = ''; this.original = '';
    }
  }
  private beginEdit(): void {
    if (this.paused) { return; }
    const item = this.outbox[this.outboxIndex];
    if (!this.active || this.sending || this.editing || !item || !this.model!.editable(item)) { return; }
    this.original = (item['body'] as ArchiveObject)['text'] as string;
    this.replacement = this.original; this.editing = item['id'] as string;
  }
  private async amend(remove: boolean): Promise<void> {
    if (this.paused) { return; }
    const item = this.outbox[this.outboxIndex];
    if (!this.active || this.sending || !item || !this.model!.editable(item) ||
        (remove ? !!this.editing : this.editing !== item['id'])) { return; }
    const id = item['id'] as string, text = this.replacement;
    this.sending = true; clearTimeout(this.timer);
    try {
      if (this.worker && !await this.worker) { return; }
      if (this.modified && !await this.persist()) { return; }
      if (remove && !await this.confirm('移除本机待发消息？', '此操作保留输入框里的草稿。', '移除')) { return; }
      if (this.paused || !this.active || this.outbox[this.outboxIndex]?.['id'] !== id) { return; }
      await this.model!.changePending(id, remove ? null : text);
      this.editing = ''; this.replacement = ''; this.original = ''; this.error = ''; this.sync();
    } catch {
      this.review = this.model!.needsReview();
      this.error = this.review ? '修改结果待确认，请重新打开记录核对' : '未能修改，请检查消息长度或重新打开核对';
      this.ready = this.model!.canQueue();
    } finally { this.sending = false; }
  }
  private bindFocusedEditor(): void {
    if (this.active && this.inline && this.model) {
      const fields = this.model.fields;
      if (!this.cursor) { this.cursor = new EditorCursor(); }
      this.cursor.focus(false, fields, this.controller, () => this.active && this.model?.fields === fields &&
        this.text === fields.text && !this.sending && !this.review && !this.editing && !this.busy &&
        !this.commandSheet && !this.board && !this.permissionOpen && !this.toolsOpen && !this.modelOpen &&
        !this.skillsOpen && !this.modeOpen,
        () => this.getUIContext().getFocusController().requestFocus('native-draft'));
    }
  }
  private editorFocused(): void {
    this.bindFocusedEditor();
    this.focus();
  }
  private focus(): void {
    this.focused = true; this.activity();
    if (!this.restoreSelection || !this.model) { return; }
    this.restoreSelection = false;
    const fields = this.model!.fields, revision = this.version;
    const start = fields.start, end = fields.end;
    this.selectionTimer = setTimeout(() => {
      if (this.active && this.focused && revision === this.version && this.model?.fields === fields &&
          (!this.cursor || this.cursor.initialSelection())) {
        this.controller.setTextSelection(Math.min(start, end), Math.max(start, end));
      }
    }, 0);
  }
  private pendingAction(): string {
    if (!this.model?.online() || !this.expanded || this.outboxIndex !== 0 || !this.outbox.length ||
        this.editing || this.sending || this.busy || this.review) { return ''; }
    if (this.outbox[0]['state'] === 'checking') { return 'check'; }
    return this.outbox[0]['state'] === 'pending' && this.model.modes.includes('send') ? 'pending' : '';
  }
  private dispatchPending(action: string): void {
    if (this.paused) { return; }
    const model = this.model;
    if (!this.active || !model || !action || action !== this.pendingAction()) { return; }
    const current = model.pending()[0], shown = this.outbox[0];
    if (!current || !shown['id'] || current['id'] !== shown['id'] || current['state'] !== shown['state'] ||
        JSON.stringify(current['body']) !== JSON.stringify(shown['body'])) {
      this.error = '待发记录已变化，请重新打开核对'; return;
    }
    this.closeSheet(); this.submit(action);
  }
  private showSend(): boolean {
    return !this.editing && this.modes.includes('send') && !(this.text.startsWith('/') && commandName(this.text));
  }
  @Builder
  private drawing() {
    SketchBoard({ initial: this.sourcePng, close: () => this.closeBoard(), back: cb => { this.leaveBoard = cb; },
      attach: async (data: ArrayBuffer): Promise<boolean> => {
        if (this.paused || !this.board || !this.active || !this.model?.canUpload || this.model.files.length >= 10 ||
            data.byteLength > this.model.remainingBytes()) { return false; }
        return this.uploadSketch(data);
      } })
  }
  @Builder
  private skillPicker() {
    Column({ space: PageMetrics.pair }) {
      Search({ value: this.query, placeholder: '搜索技能名称或说明' })
        .width('100%').constraintSize({ minHeight: 48 }).onChange((text: string) => { this.editSearch(text); })
        .onSubmit(() => { this.findSkills(); })
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
        ActionButton({ label: '搜索技能', secondary: true, action: () => { this.findSkills(); } })
        ForEach(this.skills, (id: string) => {
          ActionButton({ label: '移除 ' + (this.names.get(id) || '技能 ' + id.slice(0, 8)), secondary: true,
            available: !this.skillLoading && !!this.result, action: () => this.toggleSkill(id) })
        }, (id: string) => id + (this.names.get(id) || ''))
      }.width('100%')
      if (this.skillLoading || this.skillNotice) {
        Text(this.skillLoading ? '正在核对技能' : this.skillNotice).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
          .fontColor($r('app.color.subtle')).width('100%')
      }
      if (this.result) {
        if (!this.result.rows.length) {
          Text('没有匹配的技能').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.subtle'))
        }
        ForEach(this.result.rows, (row: SkillChoice) => {
          Button({ type: ButtonType.Normal }) {
            Row({ space: PageMetrics.control }) {
              SymbolGlyph(this.skills.includes(row.id) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
                .fontSize(TypeScale.icon).fontColor([this.skills.includes(row.id) ? $r('app.color.accent') : $r('app.color.subtle')])
              Column({ space: 4 }) {
                Text(row.name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight)
                  .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
                if (row.description) {
                  Text(row.description).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                    .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
                }
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            }.width('100%').padding({ top: PageMetrics.pair, bottom: PageMetrics.pair })
          }.width('100%').constraintSize({ minHeight: 48 }).backgroundColor(Color.Transparent)
            .accessibilityText((this.skills.includes(row.id) ? '已选，' : '未选，') + row.name + '，' + row.description)
            .enabled(row.selectable).onClick(() => this.toggleSkill(row.id))
        }, (row: SkillChoice) => row.id)
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8) } }) {
          if (this.result.offset > 0) {
            ActionButton({ label: '上一页', secondary: true, action: () => this.findSkills(this.result!.offset - 20) })
          }
          if (this.result.offset + 20 < this.result.total) {
            ActionButton({ label: '下一页', secondary: true, action: () => this.findSkills(this.result!.offset + 20) })
          }
          ActionButton({ label: '完成', secondary: true, action: () => this.showSkills() })
        }.width('100%')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
  @Builder
  private permissionPicker() {
    Column() {
      if (this.permissionsLoaded && this.permissionCatalog) {
        if (this.permissionCatalog.mode === 'custom') {
          Text('当前使用自定义权限').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
        }
        ForEach(this.permissionCatalog.options, (row: PermissionOption) => {
          Button({ type: ButtonType.Normal }) {
            Row({ space: PageMetrics.control }) {
              Column({ space: PageMetrics.small }) {
                Text((row.label || permissionLabel(row.preset))).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
                  .fontWeight(TypeScale.bodyWeight).fontColor(this.selectedPermission === row.preset ?
                    $r('app.color.accent') : row.available ? $r('app.color.ink') : $r('app.color.subtle'))
                Text(this.permissionDetail(row)).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                  .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              SymbolGlyph(this.selectedPermission === row.preset ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
                .fontSize(TypeScale.icon).fontColor([this.selectedPermission === row.preset ?
                  $r('app.color.accent') : $r('app.color.subtle')]).accessibilityLevel('no')
            }.width('100%')
          }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
            .padding({ left: PageMetrics.control, right: PageMetrics.control, top: PageMetrics.pair, bottom: PageMetrics.pair })
            .backgroundColor(Color.Transparent).borderRadius(PageMetrics.corner).enabled(row.available)
            .accessibilitySelected(this.selectedPermission === row.preset)
            .accessibilityText((row.label || permissionLabel(row.preset)) + '，' + this.permissionDetail(row))
            .onClick(() => { if (row.available) { this.selectedPermission = row.preset; } })
        }, (row: PermissionOption) => JSON.stringify([row.preset, row.available, row.reason]))
      } else {
        Text(this.permissionError || '正在核对权限').width('100%').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
          .fontColor($r('app.color.subtle')).padding(PageMetrics.control)
      }
      if (this.permissionsLoaded || this.permissionError) {
        Divider().color($r('app.color.separator')).margin({ top: PageMetrics.pair, bottom: PageMetrics.pair })
        Row() {
          ActionButton({ label: '刷新', symbol: $r('sys.symbol.arrow_clockwise'), quiet: true,
            action: () => { this.readPermissions(); } })
          Blank()
          ActionButton({ label: '应用', available: !!this.permissionCatalog?.allows(this.selectedPermission),
            action: () => { this.confirmPermission(); } })
        }.width('100%')
      }
    }.width('100%')
  }
  @Builder
  private commandContents() {
    if (this.commandSheet === 'goal') {
      if (this.goalState) {
        Text(goalLabel(this.goalState) || '状态待确认').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
          .fontColor($r('app.color.subtle')).width('100%')
        if (this.goalState !== 'paused') {
          Text(this.goalText).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
            .fontColor($r('app.color.ink')).width('100%').copyOption(CopyOptions.LocalDevice)
        }
      }
      if (!this.goalState || this.goalState === 'complete' || this.goalState === 'paused') {
        TextArea({ text: this.objective, placeholder: '希望 Codex 完成什么目标？' })
          .width('100%').height(112).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
          .backgroundColor($r('app.color.panel')).fontColor($r('app.color.ink')).padding(PageMetrics.control)
          .borderRadius(PageMetrics.corner).accessibilityText('目标内容').enabled(this.goalEditorReady())
          .onChange((text: string) => { if (this.goalEditorReady()) { this.objective = text; } })
        if (this.blockedGoalText()) {
          Text('目标仅支持纯文本。请先处理输入框中的附件、技能或引用。').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.subtle')).width('100%')
        } else if (this.objective.length >= 3900) {
          Text(this.objective.length + ' / 4000').fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine).fontColor(this.objective.length > 4000 ?
            $r('app.color.danger') : $r('app.color.subtle')).width('100%').textAlign(TextAlign.End)
        }
      }
      if (!this.modes.includes('send') && (!this.goalState || this.goalState === 'complete')) {
        Text('当前任务结束后可以设置目标').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      }
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End, space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
        ForEach(goalActions(this.goalState, this.modes.includes('send')), (action: string) => {
          ActionButton({ label: action === 'create' ? '开始执行' : action === 'pause' ? '暂停目标' :
            action === 'resume' ? '继续执行' : action === 'edit' ? '保存修改' : '取消目标',
            danger: action === 'cancel', secondary: action === 'pause',
            available: this.canAct(action), action: () => { this.executeCommand(action); } })
            .flexGrow(1)
        }, (action: string) => action)
      }.width('100%')
    } else {
      if (this.commandSheet === 'status' && this.sessionSummary) {
        Text(this.sessionSummary).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
          .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice).width('100%')
      }
      Text(this.contextSummary ? '上下文 · ' + this.contextSummary : '暂无上下文用量')
        .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).width('100%')
      if (this.commandSheet === 'compact' || this.commandSheet === 'context' && this.model?.canCompact) {
        Text('压缩会将较早的内容整理成摘要，可能遗漏部分细节。').fontSize(TypeScale.body)
          .lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).width('100%')
        ActionButton({ label: '压缩上下文', available: this.canAct('compact'),
          action: () => { this.executeCommand('compact'); } })
      }
    }
    if (this.commandError) {
      Text(this.commandError).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger')).width('100%')
    }
  }
  @Builder
  private localMessages() {
    if (this.canManage) {
      MessageTabs({ selected: 'local', available: !this.sending && !this.editing && !this.paused,
        choose: (name: string) => this.selectMessages(name) })
    }
    Text('只保存在这台设备上。按存入顺序手动发送，重连后不会自动发送。')
      .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
    if (this.error) {
      Text(this.error).fontSize(TypeScale.note).fontColor($r('app.color.danger')).width('100%')
    }
      if (this.outbox.length) {
        Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(8) } }) {
          Text((this.outboxIndex + 1) + ' / ' + this.outbox.length)
            .fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
          if (!this.sending && !this.editing && this.outboxIndex > 0) {
            ActionButton({ label: '上一条', secondary: true, action: () => { this.outboxIndex--; } })
          }
          if (!this.sending && !this.editing && this.outboxIndex + 1 < this.outbox.length) {
            ActionButton({ label: '下一条', secondary: true, action: () => { this.outboxIndex++; } })
          }
        }.width('100%')
        Text(this.outbox[this.outboxIndex]['state'] === 'pending' ? '本机待发' :
          this.outbox[this.outboxIndex]['state'] === 'failed' ? '未送达，请编辑后重新存入待发。' : '发送结果待确认，不会自动重新发送。')
          .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).width('100%')
        if (this.editing) {
          TextArea({ text: this.replacement }).width('100%').constraintSize({ minHeight: 48, maxHeight: 144 })
            .padding(PageMetrics.control).fontSize(TypeScale.body).fontColor($r('app.color.ink'))
            .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
            .enabled(!this.paused && !this.sending && !this.review).enterKeyType(EnterKeyType.NEW_LINE).accessibilityText('编辑待发正文')
            .onChange((text: string) => { if (!this.sending && !this.review) { this.replacement = text; } })
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8) } }) {
            ActionButton({ label: '取消编辑', secondary: true, available: !this.paused && !this.sending, action: () => { this.cancelEdit(); } })
            ActionButton({ label: this.outbox[this.outboxIndex]['state'] === 'failed' ? '重新存入待发' : '保存修改',
              available: !this.paused && !this.sending && !this.review, action: () => { this.amend(false); } })
          }.width('100%')
        } else {
          Text((this.outbox[this.outboxIndex]['body'] as ArchiveObject)['text'] as string || '附件消息')
            .fontSize(TypeScale.body).wordBreak(WordBreak.BREAK_ALL).width('100%').copyOption(CopyOptions.LocalDevice)
            .fontColor($r('app.color.ink'))
          if (this.pendingAction() === 'pending') {
            ActionButton({ label: '发送这条待发', available: !this.paused, action: () => this.dispatchPending('pending') })
          } else if (this.pendingAction() === 'check') {
            ActionButton({ label: '核对回执', secondary: true, available: !this.paused, action: () => this.dispatchPending('check') })
          }
          if (!this.review && this.model!.editable(this.outbox[this.outboxIndex])) {
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8) } }) {
              ActionButton({ label: '编辑待发', secondary: true, available: !this.paused && !this.sending, action: () => this.beginEdit() })
              if (this.model?.canReturnPending(this.outbox[this.outboxIndex])) {
                ActionButton({ label: '转入草稿', secondary: true, available: !this.paused && !this.sending,
                  action: () => { this.takePending(); } })
              }
              ActionButton({ label: '移除待发', danger: true, available: !this.paused && !this.sending, action: () => { this.amend(true); } })
            }.width('100%')
          }
        }
      }
    if (!this.outbox.length) {
      Text('没有本机待发消息').fontSize(TypeScale.body).fontColor($r('app.color.subtle')).width('100%')
    }
    if (!this.editing && !this.review) {
      ActionButton({ label: this.sending ? '正在存入' : '将当前草稿存入待发', secondary: true,
        available: !this.sending && !this.paused && this.ready && this.text !== '/' && !commandName(this.text) &&
          (!!this.text.trim() || !!this.quotes.length), action: () => { this.enqueue(); } })
      if (this.beginFollowing) {
        ActionButton({ label: '撰写下一条', quiet: true, secondary: true, available: !this.sending && !this.paused,
          action: () => { this.closeSheet(); this.beginFollowing?.(); } })
      }
    }
  }
  @Builder
  private addAttachment() {
    Text('每条消息最多 10 个附件，合计不超过 100 MiB。单个文件不能超过 20 MiB。')
      .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
    if (this.files.length >= 10 || !this.model?.remainingBytes()) {
      Text('附件超过限制，请先移除部分附件。').fontSize(TypeScale.note).fontColor($r('app.color.danger')).width('100%')
      ActionButton({ label: '检查附件', secondary: true, action: () => this.closeSheet() })
    } else {
      ActionButton({ label: '选择图片', secondary: true, quiet: true, available: this.uploadAvailable && !this.paused,
        action: () => this.chooseAttachment(true) })
      ActionButton({ label: '选择文件', secondary: true, quiet: true, available: this.uploadAvailable && !this.paused,
        action: () => this.chooseAttachment(false) })
    }
    ForEach(this.files.filter((file: DraftFile) => file.checking), (file: DraftFile) => {
      Text(file.name).fontSize(TypeScale.body).fontColor($r('app.color.ink')).width('100%').wordBreak(WordBreak.BREAK_ALL)
      Text('附件结果待核对，不会自动重传。').fontSize(TypeScale.note).fontColor($r('app.color.subtle')).width('100%')
      Row({ space: PageMetrics.pair }) {
        ActionButton({ label: '核对结果', secondary: true, available: !this.paused && this.uploadAvailable,
          action: () => { this.closeSheet(); this.upload(file.id); } })
        ActionButton({ label: '移除附件', danger: true, available: !this.paused, action: () => this.removeFile(file.id) })
      }
    }, (file: DraftFile) => file.id)
  }
  @Builder
  private composerSheet() {
    Column() {
      ComposerSheetTitle({ available: !this.commandBusy && !this.sending && !this.editing,
        title: this.openQuote >= 0 ? '引用 ' + (this.openQuote + 1) + ' / ' + this.quotes.length :
          this.sendingOptions ? '发送方式' : this.expanded ? (this.canManage ? '消息管理' : '本机待发') : this.attachmentOpen ? '添加附件' : this.commandSheet ? commandLabel(this.commandSheet) : this.permissionOpen ? '对话权限' : this.modelOpen ? (this.effortStep ? '思考强度' : '选择模型') : this.skillsOpen ? '选择技能' :
        this.modeOpen ? '工作模式' : '添加附件与工具', close: () => this.closeSheet() })
      Scroll() {
        Column({ space: PageMetrics.small }) {
          if (this.openQuote >= 0) {
            if (this.quotes[this.openQuote]) {
              Text(this.quotes[this.openQuote]['text'] as string).width('100%').fontSize(TypeScale.body)
                .lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
                .copyOption(CopyOptions.LocalDevice)
            }
          } else if (this.sendingOptions) {
            if (this.modes.includes('steer')) {
              ActionButton({ label: '引导当前任务', secondary: true, quiet: true,
                available: !this.paused && !!this.model?.allows('steer'), action: () => this.deliver('steer') })
            }
            if (this.modes.includes('queue')) {
              ActionButton({ label: '加入消息队列', secondary: true, quiet: true,
                available: !this.paused && !!this.model?.allows('queue'), action: () => this.deliver('queue') })
            }
            if (this.model?.canQueue()) {
              ActionButton({ label: '存入待发', secondary: true, quiet: true,
                available: !this.paused && !!this.model?.canQueue(), action: () => this.deliver('local') })
            }
          } else if (this.expanded) {
            this.localMessages()
          } else if (this.attachmentOpen) {
            this.addAttachment()
          } else if (this.commandSheet) {
            this.commandContents()
          } else if (this.modelOpen && this.model?.readModels) {
            ModelPicker({ onStepChange: (efforts: boolean) => { this.effortStep = efforts; },
              currentModel: this.model.currentModel, currentEffort: this.model.currentEffort,
              effortFirst: this.effortFirst, readModels: this.model.readModels,
              applyModel: (catalog: ModelCatalog, id: string, effort: string) => {
                if (!this.active || this.sending || !this.modelOpen || this.review) { return; }
                this.closeSheet(); this.applyModel(catalog, id, effort);
              } })
          } else if (this.permissionOpen) {
            this.permissionPicker()
          } else if (this.skillsOpen) {
            this.skillPicker()
          } else if (this.modeOpen) {
            ActionButton({ label: '默认', symbol: this.plan ? $r('sys.symbol.circle') : $r('sys.symbol.checkmark_circle_fill'),
              secondary: true, quiet: true, action: () => this.setPlan(false) }).accessibilitySelected(!this.plan)
            ActionButton({ label: '计划', symbol: this.plan ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'),
              secondary: true, quiet: true, action: () => this.setPlan(true) }).accessibilitySelected(this.plan)
            if (this.commands.includes('goal')) {
              ActionButton({ label: this.goalState ? '目标 · ' + goalLabel(this.goalState) : '设置目标',
                secondary: true, quiet: true, available: !this.goalPending, action: () => this.chooseCommand('goal', this.text, false) })
            }
          } else if (this.toolsOpen) {
            if (this.model?.canPlan) {
              ActionButton({ label: this.plan ? '工作模式 · 计划' : '工作模式 · 默认',
                secondary: true, quiet: true, action: () => this.openTool('mode') })
            }
            if (this.model?.canUpload) {
              ActionButton({ label: '草图绘制', secondary: true, quiet: true,
                available: this.files.length < 10 && this.model.remainingBytes() > 0, action: () => this.beginBoard(null) })
              ActionButton({ label: '上传本机文件', secondary: true, quiet: true,
                action: () => this.openTool('upload') })
            }
            if (this.model?.canAttach) {
              ActionButton({ label: '引用项目文件', secondary: true, quiet: true,
                available: this.files.length < 10, action: () => this.openTool('project') })
            }
            if (this.model?.skillsEnabled()) {
              ActionButton({ label: '选择技能' + (this.skills.length ? ' · ' + this.skills.length : ''),
                secondary: true, quiet: true, action: () => this.showSkills() })
            }
          }
          if (this.toolsOpen && this.canManage) {
            ActionButton({ label: '消息管理', secondary: true, quiet: true,
              action: () => this.selectMessages('gateway') })
          }
          if (this.toolsOpen && this.model?.online()) {
            ActionButton({ label: '本机待发', secondary: true, quiet: true, action: () => { this.showLocal(); } })
            if (this.commands.includes('context')) {
              ActionButton({ label: '上下文用量', secondary: true, quiet: true,
                action: () => this.chooseCommand('context', this.text, false) })
            }
          }
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: PageMetrics.inset })
      }.width('100%').layoutWeight(1).align(Alignment.TopStart)
    }.width('100%').height('100%').padding({ left: PageMetrics.group, right: PageMetrics.group })
  }
  @Builder
  private onlineActions() {
    if (this.text.startsWith('/') && commandName(this.text)) {
      ActionButton({ label: '打开', secondary: true, available: !this.sending && !this.review && !this.outbox.length,
        action: () => this.sendOrChoose('send') })
    }
  }
  build() {
    Column() {
      if (this.error) {
        Text(this.error).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger')).width('100%').wordBreak(WordBreak.BREAK_ALL)
      }
      if (this.extra) {
        Text(this.extra + ' · 已保留，当前无法编辑这些内容').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
      }
      if (this.commandError && !this.commandSheet) {
        Text(this.commandError).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger')).width('100%')
      }
      if (this.goalPending && !this.commandSheet && !this.commandError) {
        Row({ space: PageMetrics.pair }) {
          Text('目标结果待核对').fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine)
            .fontColor($r('app.color.subtle')).layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
          ActionButton({ label: '核对原状态', secondary: true, quiet: true,
            available: !this.paused && !this.sending, action: this.recheckGoal })
        }.width('100%').padding({ left: PageMetrics.control }).backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
      }
      if (this.goalLine()) {
        ComposerGoal({ status: this.goalLine(), objective: this.goalText,
          available: !this.sending && !this.paused && !this.goalPending && !this.extra && !this.editing,
          action: () => this.chooseCommand('goal', this.text, false) })
      }
      if (!this.paused && this.commandRows().length) {
        CommandMenu({ names: this.commandRows(), query: this.text, goalPending: this.goalPending, choose: (name, query) => this.chooseCommand(name, query) })
      }
      Column() {
        if (this.quotes.length) {
          Scroll() {
            Row({ space: 6 }) {
              ForEach(this.quotes, (item: ArchiveObject, index: number) => {
                ComposerQuote({ numberLabel: index + 1, text: item['text'] as string, limit: this.quoteLimit,
                  removable: !this.paused && !this.sending && !this.review && !this.editing,
                  toggle: () => this.displayQuote(index, item), remove: () => this.remove(index, item) })
              }, (_item: ArchiveObject, index: number) => String(this.quoteVersion) + ':' + String(index))
            }
          }.width('100%').scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
            .align(Alignment.Start).padding({ top: 4, bottom: 2 })
        }
        TextArea({ text: this.text, controller: this.controller, placeholder: this.inline || this.model?.online() ? '撰写消息' : '撰写本机草稿' })
          .id('native-draft').width('100%').constraintSize({ minHeight: this.shortViewport ? PageMetrics.touch : PageMetrics.editorRest,
            maxHeight: this.shortViewport ? 82 : PageMetrics.editorLimit })
            .animation(Motion.timing(Motion.press))
          .padding({ left: 6, right: 6, top: 11, bottom: 11 })
          .fontSize(TypeScale.body).lineHeight(TypeScale.compactLine).fontColor($r('app.color.ink'))
          .placeholderColor($r('app.color.subtle')).caretColor($r('app.color.accent')).backgroundColor(Color.Transparent)
          .enabled(!this.sending && !this.review).enterKeyType(EnterKeyType.NEW_LINE)
          .accessibilityText(this.model?.online() ? '撰写消息，回车换行' : '本机草稿，回车换行').onFocus(() => this.editorFocused()).onBlur(() => this.inputBlur())
          .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { this.cursor?.touch(); } })
          .onEditChange((editing: boolean) => { if (!editing) { this.cursor?.stopEditing(); } })
          .onChange((text: string, preview?: PreviewText) => {
            if (!this.model) { this.localComposing = !!preview?.value; }
            this.cursor?.edit(this.text !== text, preview);
            if (!this.active || this.review || this.sending || this.text === text) { return; }
            this.text = text;
            if (!this.model) { this.localEdit = true; this.localStart = text.length; this.localEnd = text.length; return; }
            this.model.fields.text = text; this.commandError = ''; this.changed();
          })
          .onTextSelectionChange((start: number, end: number) => {
            if (!this.active || this.review || this.sending || start < 0 || end < 0) { return; }
            if (this.cursor && !this.cursor.selection(start, end)) { return; }
            if (!this.model) { this.localStart = start; this.localEnd = end; return; }
            const fields = this.model.fields;
            if (fields.start !== start || fields.end !== end) { fields.select(start, end); this.changed(); }
          })
        Row() {
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
            if (!this.editing && !this.outbox.length && !this.review) {
              if (this.canManage || this.model?.canPlan || this.model?.canAttach || this.uploadAvailable || this.model?.skillsEnabled()) {
                ReadingAction({ label: '添加附件与工具', icon: $r('sys.symbol.plus'), compact: true,
                  caption: this.skills.length ? '技能 ' + this.skills.length : '', available: !this.sending,
                  action: () => this.openTool('tools') })
              }
              if (this.model?.canPlan && this.plan) {
                ComposerChoice({ label: '工作模式', text: '计划', selected: true,
                  available: !this.sending, action: () => this.openTool('mode') })
              }
              if (this.modelLabel) {
                ComposerChoice({ label: '模型和思考强度', text: this.modelLabel, compactModel: true, effort: this.effortLabel,
                  narrow: this.narrow, available: !this.settingsPending && !this.sending && !!this.model?.readModels, action: () => this.showModels() })
              }
              if (this.permissionText) {
                ComposerChoice({ label: '对话权限', text: this.permissionText, narrow: this.narrow, available: !this.settingsPending && !this.sending && !!this.model?.readPermissions,
                  action: () => this.openTool('permissions') })
              }
            }
            if (this.outbox.length && !this.editing) {
              ActionButton({ label: this.outbox[0]['state'] === 'checking' ? '发送结果待确认' : '待发 ' + this.outbox.length, secondary: true, quiet: true,
                action: () => { this.showLocal(); } })
            }
            if (this.model?.copyOnly()) {
              ActionButton({ label: this.busy ? '正在保存' : this.error ? '重新保存' : '保存草稿', quiet: true, compact: true,
                available: !this.busy && !this.sending, action: () => { this.saveLocalBody(false); } })
              ActionButton({ label: '清除正文', danger: true, compact: true, available: !!this.text && !this.busy && !this.sending,
                action: () => { this.saveLocalBody(true); } })
            } else if (this.modified && this.error) {
              ActionButton({ label: '重新保存', secondary: true, available: !this.busy && !this.sending, action: () => { this.flush(); } })
            } else if (this.model && !this.model.online()) {
              Text(this.busy ? '保存中' : this.modified ? '尚未保存' : '本机草稿')
                .fontSize(TypeScale.caption).fontColor($r('app.color.subtle')).padding({ left: PageMetrics.pair })
            }
            if (this.pendingReview && !this.paused) {
              ActionButton({ label: '查看', quiet: true, secondary: true, action: this.reviewReturned })
                .accessibilityText('查看待回答的问题或审批')
            }
            Blank().flexGrow(1)
            if (!this.paused && this.canStop) {
              ActionButton({ label: '停止', danger: true, quiet: true, compact: true, available: !this.sending, action: this.stop })
            }
            if (!this.inline && !this.model?.copyOnly() && !this.editing && this.ready && !commandName(this.text) && this.text !== '/' && !this.modes.length && (!!this.text.trim() || !!this.quotes.length)) {
              ActionButton({ label: this.sending ? '正在存入' : '存入待发', available: !this.sending,
                action: () => { this.enqueue(); } })
            }
            if (!this.paused && !this.editing && !this.showSend()) { this.onlineActions() }
          }.layoutWeight(1).enabled(!this.paused)
          if (this.paused) {
            if (this.resumeAction) {
              Button(this.resumeAction).fontSize(TypeScale.note).fontColor($r('app.color.accent'))
                .backgroundColor(Color.Transparent).width(PageMetrics.touch).height(PageMetrics.touch)
                .padding(0).onClick(this.resumeTap)
            } else {
              ComposerSend({ available: false, recovering: true })
            }
          } else if (this.showSend()) {
            ComposerSend({ available: !this.settingsPending && this.text !== '/' && !this.sending && !this.review && (!!this.text.trim() || !!this.quotes.length || !!this.files.length),
              action: () => this.sendOrChoose('send') })
              .onVisibleAreaChange([0, 0.9], (visible: boolean, ratio: number) => {
                this.observeSend('send', visible && ratio >= 0.9);
              })
          } else if (this.inline && !this.editing && !(this.text.startsWith('/') && commandName(this.text))) {
            ComposerSend({ label: '发送或排队', available: !this.settingsPending && !this.sending && !this.review &&
              (!!this.text.trim() || !!this.quotes.length || !!this.files.length) &&
              this.modes.some((mode: string) => this.model?.allows(mode) === true),
              action: () => this.chooseDelivery() })
          }
        }.width('100%')
      }.width('100%').padding({ left: 12, top: PageMetrics.composerTop, right: 8, bottom: PageMetrics.composerBottom })
        .backgroundColor($r('app.color.composer')).borderRadius(26)
        .borderWidth(PageMetrics.composerBorder).borderColor('#669296AA')
        .onAreaChange((_old, area) => {
          this.narrow = Number(area.width) <= 376;
          this.quoteLimit = Math.max(108, Math.floor((Number(area.width) - 22) * 0.65));
        })
        .bindContentCover(this.board, this.drawing(), {
          enableSafeArea: true, backgroundColor: $r('app.color.paper'), transition: Motion.enter(Motion.cover, 0, 18),
            onWillDismiss: () => this.leaveBoard(), onDisappear: () => this.closeBoard()
          })
          .bindSheet(this.openQuote >= 0 || this.sendingOptions || this.expanded || this.attachmentOpen || !!this.commandSheet || this.permissionOpen || this.toolsOpen || this.skillsOpen || this.modeOpen || this.modelOpen, this.composerSheet(), {
          height: this.openQuote >= 0 ? '54%' : this.sendingOptions ? 108 + 56 * (this.modes.length + Number(!!this.model?.canQueue())) : this.expanded ? '77%' : this.attachmentOpen ? (this.files.some((file: DraftFile) => file.checking) ? 420 : 276) : this.commandSheet ? (this.commandSheet === 'goal' ? this.goalSheetHeight() : 328) : this.modelOpen ? (this.effortStep ? 448 : 324) : this.permissionOpen ? 404 : this.skillsOpen ? '78%' : this.modeOpen ? (this.commands.includes('goal') ? 268 : 212) : 112 + 56 * (2 * Number(!!this.model?.canUpload) + Number(!!this.model?.canAttach) +
            Number(!!this.model?.skillsEnabled()) + Number(this.canManage) + Number(!!this.model?.canPlan) +
            Number(!!this.model?.online()) + Number(this.commands.includes('context'))),
          showClose: false, dragBar: false, backgroundColor: $r('app.color.paper'),
          onWillDismiss: (request: DismissSheetAction) => { if (this.editing) { this.cancelEdit(); } else if (!this.commandBusy && !this.sending) { this.closeSheet(); request.dismiss(); } }
        })
      ForEach(this.files, (file: DraftFile) => {
        Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(8) } }) {
          Column({ space: 4 }) {
            Text(file.path || file.name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
              .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
            Text(file.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          }.alignItems(HorizontalAlign.Start).flexGrow(1).flexBasis(160).constraintSize({ maxWidth: '100%' })
          if (file.preview && this.model?.canUpload) {
              ActionButton({ label: '预览与标注', quiet: true, available: !this.paused, action: () => this.beginBoard(file.preview) })
            }
            if (file.checking && this.model?.canUpload) {
            ActionButton({ label: '核对结果', secondary: true, available: !this.paused && !this.sending && !this.review && !this.editing,
              action: () => this.upload(file.id) }).accessibilityText('核对上传结果 ' + file.name)
          }
          ActionButton({ label: '移除', secondary: true, available: !this.paused && !this.sending && !this.review && !this.editing,
            action: () => this.removeFile(file.id) }).accessibilityText('移除附件 ' + file.name)
        }.width('100%')
      }, (file: DraftFile) => file.id + file.detail)
    }.width('100%').alignItems(HorizontalAlign.Start)
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
}
