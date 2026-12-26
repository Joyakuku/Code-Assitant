import { reducedMotion } from './MessageArrival';
import { SurfaceMessage } from './VisualFrame';
import { SideTransfer } from '../services/SideTransfer';
import { TerminalPanel } from './TerminalPanel';
import { SidePanel } from './SidePanel';
import { GitReview } from './GitReview';
import { ProjectGit } from '../services/ProjectGit';
import { ArchiveObject } from '../services/OfflineArchive';
import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { ProjectFile, ProjectUpload } from '../services/ProjectUpload';
import { image } from '@kit.ImageKit';
import { PicturePreview } from '../services/PicturePreview';
import { LengthMetrics } from '@kit.ArkUI';
import { OnlineReader, ReaderSnapshot, ReadingHint, SessionTarget } from '../services/OnlineReader';
import { projectDestination, ProjectDownload, ProjectBookmark, ProjectRequest, ProjectView, ProjectItem } from '../services/ProjectTools';
import { DocumentLines, ReadingDocument, ProjectFileActions } from './ReadingDocument';
import { ReadingPicture } from './ReadingPicture';
import { ReadingMessage } from './ReadingMessage';
import { ReadingRow } from '../services/ArchiveReader';
import { ActionButton, ReadingAction } from './ActionButton';
import { TypeScale, PageMetrics } from './TypeScale';

class ProjectSource implements IDataSource {
  private items: ProjectItem[] = [];
  private listeners: DataChangeListener[] = [];
  private generation: number = 0;
  totalCount(): number { return this.items.length; }
  contains(item: ProjectItem): boolean { return this.items.includes(item); }
  getData(index: number): ProjectItem { return this.items[index]; }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) { this.listeners.push(listener); }
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }
  key(index: number): string { return this.generation + '-' + index; }
  replace(rows: ProjectItem[]): void {
    this.items = rows; this.generation++;
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded());
  }
}

@Component
struct TaskOutput {
  item: ProjectItem = new ProjectItem('');
  @State expanded: boolean = false;
  build() {
    Column({ space: PageMetrics.pair }) {
      ActionButton({ label: (this.expanded ? '收起 ' : '展开 ') + this.item.detail, secondary: true,
        action: () => { this.expanded = !this.expanded; } })
      if (this.expanded) {
        Text(this.item.title).fontFamily('monospace').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
          .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice).fontColor($r('app.color.ink'))
      }
    }.width('100%').padding(PageMetrics.pair).alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct ProjectPanel {
  @Prop resumeAction: string = '';
  resumeTap: () => void = () => {};
  @Prop readingOnly: boolean = false;
  @Prop liveSideVersion: string = '';
  watchQueue: (proof: ReaderSnapshot, hint: (valid: boolean) => void) => () => void = () => () => {};
  journal: (proof: ReaderSnapshot, operation: string, attempt: string, previous: ArchiveObject | null,
    next: ArchiveObject | null) => Promise<string> = async () => '';
  reader: OnlineReader | null = null;
  choosing: boolean = false;
  @Prop streamFocused: boolean = false;
  @Prop presented: boolean = true;
  @State terminalMounted: boolean = false;
  webAction: (proof: ReaderSnapshot, action: string, fields: ArchiveObject) => Promise<string> = async () => 'blocked';
  terminalSlot: (route: ArchiveObject) => Promise<string> = async () => '';
  @Prop display: Record<string, string> = {};
  editableRoot: (session: string) => boolean = () => false;
  sideLifecycle: (proof: ReaderSnapshot, action: string, child: string, closeVersion: string,
    visible: () => boolean) => Promise<string> = async () => 'blocked';
  sideTransfer: (reader: OnlineReader, proof: ReaderSnapshot) => SideTransfer | null = () => null;
  followSide: (session: string, changed: ReadingHint, proof: ReaderSnapshot,
    reader: OnlineReader, unavailable: () => void, latest: () => ReaderSnapshot | null) => () => void = () => () => {};
  private sideBack: () => void = () => {};
  @State private directoryRevision: number = 0;
  private directoryMode: string = '';
  private directoryCommand: () => void = () => {};
  private setDirectoryAction(mode: string, command: () => void): void {
    this.directoryMode = mode; this.directoryCommand = command;
    this.directoryRevision++;
  }
  private invokeDirectoryAction(revision: number): void {
    if (this.active === 'side' && this.presented && this.visible() && revision === this.directoryRevision &&
        (this.directoryMode === 'refresh' || this.directoryMode === 'cancel')) { this.directoryCommand(); }
  }
  @Prop @Watch('adaptTools') landscape: boolean = false;
  @State private foldedForSpace: boolean = false;
  private availableHeight: number = 0;
  private textScale: number = 1;
  private selectedTool: boolean = false;
  private keepExpanded: boolean = false;
  private inputFocused: boolean = false;
  private blurTimer: number = -1;
  private inputFocus(focused: boolean): void {
    clearTimeout(this.blurTimer);
    if (focused) { this.inputFocused = true; return; }
    // Keep both fields mounted while focus moves between search and path.
    this.blurTimer = setTimeout(() => {
      this.blurTimer = -1; this.inputFocused = false;
      if (this.presented && this.visible() && !this.filters) { this.adaptTools(); }
    }, 16);
  }
  private measureTools(height: number, scale: number): void {
    if (!Number.isFinite(height) || height <= 0 || !Number.isFinite(scale) || scale <= 0) { return; }
    this.availableHeight = height; this.textScale = Math.max(1, scale);
    this.adaptTools();
  }
  private adaptTools(): void {
    if (!this.tight()) { this.foldedForSpace = false; this.keepExpanded = false; return; }
    if (!this.selectedTool || this.choosing || this.compact || this.keepExpanded || this.inputFocused ||
        this.picking || this.uploadOpen || this.gitAction || this.gitTask) { return; }
    this.foldedForSpace = true; this.filters = false; this.gitMenu = false;
  }
  private tight(): boolean {
    return this.landscape || (this.availableHeight > 0 && this.availableHeight < 600 * this.textScale);
  }
  private toolsHidden(): boolean { return this.compact || this.foldedForSpace; }
  private toggleTools(): void {
    const hidden = this.toolsHidden();
    this.keepExpanded = hidden && this.tight();
    this.foldedForSpace = false; this.compact = !hidden;
    if (this.compact) { this.filters = false; this.gitMenu = false; }
  }
  private selectTool(tool: string): void {
    if (this.choosing || !this.presented || !this.visible()) { return; }
    this.switchTool(tool);
    if (this.active !== tool) { return; }
    this.selectedTool = true; this.keepExpanded = false;
    if (tool !== 'files') { clearTimeout(this.blurTimer); this.inputFocused = false; }
    this.adaptTools();
  }
  private sideReader: OnlineReader | null = null;
  @State sideMounted: boolean = false;
  download: (proof: ReaderSnapshot, file: ProjectDownload) => void = () => {};
  visible: () => boolean = () => false;
  @State @Watch('syncLock') preparing: boolean = false;
  @State @Watch('syncLock') attachingReference: boolean = false;
  attachReference?: (proof: ReaderSnapshot, path: string, directory: boolean, active: () => boolean) => Promise<boolean>;
  registerSuspend: (callback: () => void) => void = () => {};
  registerLock: (reader: OnlineReader | null, locked: () => boolean) => (retire: boolean) => void = () => () => {};
  private updateLock: (retire: boolean) => void = () => {};
  private syncLock(): void { this.updateLock(false); }
  private uploadReader: OnlineReader | null = null;
  private upload: ProjectUpload | null = null;
  private file: ProjectFile | null = null;
  @State @Watch('syncLock') picking: boolean = false;
  @State @Watch('syncLock') uploadOpen: boolean = false;
  @State uploading: boolean = false;
  @State uncertain: boolean = false;
  @State verifying: boolean = false;
  @State fileLabel: string = '';
  @State fileName: string = '';
  @State fileLimit: number = 0;
  @State uploadError: string = '';
  @State percent: number = 0;
  @State @Watch('syncLock') gitAction: string = '';
  @State gitChoices: string[] = [];
  @State gitMenu: boolean = false;
  private gitVersion: string = '';
  private gitTask: ProjectGit | null = null;
  private downloadReader: OnlineReader | null = null;
  choose: (path: string, directory: boolean) => void = () => {};
  returnMain: () => void = () => {};
  proof: ReaderSnapshot | null = null;
  close: () => void = () => {};
  reject: () => void = () => {};
  expired: () => void = () => {};
  registerBack: (callback: () => void) => void = () => {};
  private source: ProjectSource = new ProjectSource();
  private scroll: Scroller = new Scroller();
  private pending: ProjectRequest | null = null;
  private first: number = 0;
  private generation: number = 0;
  private restoreTimer: number = -1;
  private trail: ProjectRequest[] = [];
  bookmark: ProjectBookmark = new ProjectBookmark();
  private tools: string[] = ['files', 'git-status', 'git-history', 'git-branches'];
  private names: string[] = ['文件', '变更', '历史', '分支'];
  private orders: string[] = ['名称升序', '名称降序', '最近修改', '最早修改', '从大到小', '从小到大'];
  @State active: string = 'files';
  @State route: ProjectRequest = new ProjectRequest();
  @State loading: boolean = false;
  @State error: string = '';
  @State roomyHeader: boolean = false;
  @State heading: string = '';
  @State note: string = '';
  @State search: string = '';
  @State filters: boolean = false;
  @State compact: boolean = false;
  @State pathInput: string = '';
  @State previous: ProjectRequest | null = null;
  @State next: ProjectRequest | null = null;
  @State canBack: boolean = false;
  @State code: boolean = false;
  private documentBack: () => boolean = () => false;
  private documentRoot: () => number = () => -1;
  @State document: DocumentLines | null = null;
  @State picture: image.PixelMap | null = null;
  private releasePicture(): void {
    const previous = this.picture;
    this.picture = null; previous?.release().catch(() => {});
  }
  initialTool: string = '';
  initialTask: string = '';
  registerTool: (show: (tool: string, task: string) => void) => void = () => {};
  private openTool(tool: string, task: string): void {
    if (this.choosing || !this.reader || !this.proof || this.proof.denied || this.gitTask ||
        this.uploadOpen || this.picking || this.preparing || (tool === 'agents' && !this.proof.tasks)) { return; }
    if (tool === 'agents') {
      if (this.active !== 'agents' && this.active !== 'side' && this.active !== 'terminal' &&
          (this.pending || this.heading || this.source.totalCount() || this.error)) {
        this.remember(); this.bookmark.remember(this.active, this.trail, this.route);
      }
      // Task detail always goes through OnlineReader's current root and list check.
      const next = new ProjectRequest('agents'); next.task = task;
      this.trail = task ? [new ProjectRequest('agents')] : [];
      this.active = tool; this.load(next);
    } else {
      this.switchTool(tool);
    }
    if (this.active === tool) { this.selectedTool = true; this.keepExpanded = false; this.adaptTools(); }
  }
  aboutToAppear(): void {
    this.registerTool((tool: string, task: string) => this.openTool(tool, task));
    this.registerBack(() => this.back());
    this.updateLock = this.registerLock(this.reader,
      () => this.choosing || this.uploadOpen || this.picking || this.preparing || this.attachingReference || !!this.gitTask);
    this.registerSuspend(() => { this.stopPreparing(); this.stopUpload(); this.stopGit(); });
    if (!this.choosing && this.initialTool) {
      this.compact = this.bookmark.compact;
      this.active = '';
      this.openTool(this.initialTool, this.initialTask);
      return;
    }
    if (this.choosing) { this.bookmark.active = 'files'; }
    if (!this.proof?.tasks && this.bookmark.active === 'agents') { this.bookmark.active = 'files'; }
    if (this.bookmark.active === 'terminal') {
      this.compact = this.bookmark.compact;
      if (this.proof?.terminal && !this.choosing && this.reader) {
        this.switchTool('terminal'); this.selectedTool = true; this.adaptTools(); return;
      }
      this.bookmark.active = 'files';
    }
    const side = this.bookmark.active === 'side' && !!this.proof?.sideChats;
    this.active = this.bookmark.active === 'side' ? 'files' : this.bookmark.active;
    this.compact = this.bookmark.compact;
    if (side && this.reader) { this.switchTool('side'); }
    this.selectedTool = !this.choosing && (this.active !== 'files' ||
      (this.bookmark.active === 'files' && this.bookmark.selectedTool));
    this.adaptTools();
    if (this.active === 'side') { return; }
    const stack = this.bookmark.restore(this.active);
    const route = stack.pop() || new ProjectRequest(this.active);
    this.trail = stack; this.load(route);
  }
  aboutToDisappear(): void {
    clearTimeout(this.blurTimer);
    this.registerTool(() => {});
    this.updateLock(true); this.updateLock = () => {};
    this.bookmark.active = this.active; this.bookmark.compact = this.compact;
    if (!this.choosing) { this.bookmark.selectedTool = this.selectedTool; }
    if (this.active !== 'side' && this.active !== 'terminal') { this.remember(); this.bookmark.remember(this.active, this.trail, this.route); }
    this.sideReader?.cancel(); this.sideReader = null; this.sideMounted = false;
    this.stopGit(); this.stopUpload(); this.registerSuspend(() => {});
    this.generation++; this.stopPreparing(); this.releasePicture(); clearTimeout(this.restoreTimer); this.reader?.cancel(); this.registerBack(() => {});
  }
  private remember(): void {
    if (!this.loading && !this.error) {
      this.route.first = this.first;
      try {
        const rect = this.scroll.getItemRect(this.first);
        if (rect.height > 0) { this.route.inset = Math.max(0, Math.min(rect.height, -rect.y)); }
      } catch { /* The list can be detached during a root change. */ }
    }
  }
  private back(): void {
    if (this.active === 'terminal') { this.close(); return; }
    if (this.active === 'side') { this.sideBack(); return; }
    if (this.gitTask) { this.stopGit(); return; }
    if (this.gitMenu) { this.gitMenu = false; return; }
    if (this.uploadOpen || this.picking) { this.stopUpload(); return; }
    if (this.filters) { this.filters = false; return; }
    if (this.document && this.documentBack()) { return; }
    if (this.trail.length) { this.load(this.trail.pop()!); return; }
    if (this.route.action === 'files' && this.route.path) {
      this.directory(this.route.path.split('/').slice(0, -1).join('/')); return;
    }
    this.close();
  }
  private switchTool(tool: string): void {
    if (tool === this.active) { return; }
    if (tool === 'terminal' && (this.choosing || !this.reader || !this.proof?.terminal)) { return; }
    if (tool === 'side' && (this.choosing || !this.reader || !this.proof?.sideChats)) { return; }
    if (this.active !== 'side' && this.active !== 'terminal' && (this.pending || this.heading || this.source.totalCount() || this.error)) {
      this.remember(); this.bookmark.remember(this.active, this.trail, this.route);
    }
    if (tool === 'side' || tool === 'terminal') {
      this.generation++; this.reader?.cancel(); this.pending = null;
      this.stopGit(); this.stopUpload(); this.stopPreparing(); this.releasePicture(); clearTimeout(this.restoreTimer);
      this.loading = false; this.error = ''; this.filters = false;
      if (tool === 'terminal') { this.terminalMounted = true; this.active = tool; return; }
      if (!this.sideMounted) { this.sideReader = this.reader!.projectReader(); this.sideMounted = true; }
      this.active = 'side'; return;
    }
    const stack = this.bookmark.restore(tool);
    this.active = tool;
    const route = stack.pop() || new ProjectRequest(tool);
    this.trail = stack; this.load(route);
  }
  private directory(path: string): void {
    const next = new ProjectRequest('files', path);
    next.hidden = this.route.hidden; next.sort = this.route.sort;
    this.trail = []; this.load(next);
  }
  private apply(search: string, sort: number, hidden: boolean): void {
    const next = this.route.copy();
    next.offset = 0; next.first = 0; next.inset = 0; next.search = search;
    next.sort = sort; next.hidden = hidden;
    this.load(next);
  }
  private openEntry(item: ProjectItem): void {
    if (!item.next || this.loading || this.error) { return; }
    if (this.choosing && item.next.action === 'preview') {
      if (this.route.action === 'files' && this.source.contains(item)) { this.choose(item.next.path, false); }
      return;
    }
    this.remember(); this.trail.push(this.route); this.load(item.next);
  }
  private refresh(): void {
    this.remember();
    const next = this.route.copy();
    if (next.action === 'git-status') { next.offset = 0; next.version = ''; next.first = 0; next.inset = 0; }
    this.load(next);
  }
  private stopGit(): void {
    if (this.gitTask?.posted) {
      this.error = 'Git 操作结果待核对，请刷新变更和历史';
      this.gitChoices = []; this.source.replace([]); this.next = null; this.previous = null;
    }
    this.gitTask?.cancel(); this.gitTask = null; this.gitAction = ''; this.gitMenu = false;
  }
  private prepareGit(request: ProjectRequest, data: ArchiveObject): void {
    if (this.choosing || !this.proof?.directory || !this.proof.draftGateway || !this.proof.page) { return; }
    if (request.action === 'git-diff') {
      this.gitVersion = request.version;
      this.gitChoices = [request.section === 'staged' ? 'unstage' : 'stage'];
    } else if (request.action === 'git-status' && data['available'] === true && data['operation'] !== 'other') {
      const counts = data['counts'] as ArchiveObject;
      if (!counts) { return; }
      const choices: string[] = [], merge = data['operation'] === 'merge', root = data['scope'] === '.';
      if (root && (counts['staged'] || merge) && !counts['conflict'] && data['branch'] !== '(detached)') { choices.push('commit'); }
      if (counts['unstaged'] || counts['untracked'] || counts['conflict']) { choices.push('stage-all'); }
      if (counts['staged']) { choices.push('unstage-all'); }
      if (root && merge) { choices.push('abort-merge'); }
      this.gitVersion = data['version'] as string;
      this.gitChoices = choices;
    } else if (request.action === 'git-branches') {
      this.gitChoices = ['create-branch'];
    }
  }
  private gitLabel(action: string): string {
    switch (action) {
      case 'stage': return '暂存文件';
      case 'unstage': return '取消暂存';
      case 'stage-all': return '全部暂存';
      case 'unstage-all': return '全部取消暂存';
      case 'commit': return '提交';
      case 'create-branch': return '创建分支';
      case 'abort-merge': return '中止合并';
      default: return '';
    }
  }
  private reviewGit(action: string, item?: ProjectItem): void {
    if (this.gitTask || !this.visible() || !this.reader || !this.proof?.page || !this.proof.draftGateway ||
        this.choosing || this.loading || this.error || this.proof.denied || !this.proof.directory) { return; }
    if (item ? this.route.action !== 'git-branches' || !this.source.contains(item) || item.style !== 'branch' ||
        !['merge', 'switch-branch'].includes(action) : !this.gitChoices.includes(action)) { return; }
    const proof = this.proof, generation = this.generation;
    const current = (): boolean => generation === this.generation && this.proof === proof &&
      this.visible() && this.gitAction === action && !this.choosing;
    try {
      this.gitTask = new ProjectGit(this.reader.projectReader(), proof, current, action, this.route.copy(),
        this.gitVersion, item?.title || '', item?.next?.revision || '');
      this.gitAction = action; this.gitMenu = false;
    } catch { this.error = '无法核对操作，请刷新仓库'; }
  }
  private finishGit(task: ProjectGit, message: string): void {
    if (this.gitTask !== task || !this.visible()) { return; }
    this.gitTask = null; this.gitAction = ''; task.cancel();
    if (!message) { return; }
    if (message !== 'refresh') { this.getUIContext().getPromptAction().showToast({ message }); }
    this.active = 'git-status'; this.trail = []; this.load(new ProjectRequest('git-status'));
  }
  private stopUpload(): void {
    if (this.upload?.publishing) {
      this.error = '保存结果未确认，请刷新原目录核对文件';
      this.source.replace([]); this.next = null; this.previous = null;
    }
    this.upload?.cancel(); this.upload = null;
    this.uploadReader?.cancel(); this.uploadReader = null;
    this.file = null; this.fileName = ''; this.fileLabel = ''; this.fileLimit = 0;
    this.uncertain = false; this.verifying = false;
    this.picking = false; this.uploading = false; this.uploadOpen = false; this.uploadError = '';
  }
  private acceptsUpload(): boolean {
    return this.visible() && !this.choosing && !this.loading && !this.error && !this.preparing &&
      this.active === 'files' && this.route.action === 'files' && !!this.reader && !!this.proof?.directory &&
      !!this.proof.draftGateway && !this.proof.denied && this.proof.verifiedSession === this.proof.page?.session;
  }
  private async selectUpload(): Promise<void> {
    if (this.picking || this.uploadOpen || !this.acceptsUpload()) { return; }
    const generation = this.generation, proof = this.proof!, reader = this.reader!.projectReader();
    this.picking = true; this.uploadReader = reader;
    const current = (): boolean => this.uploadReader === reader && this.generation === generation &&
      proof === this.proof && this.acceptsUpload();
    let message = '无法核对当前项目和上传限额，请刷新后重试';
    try {
      const limit = (await reader.projectAccess(proof)).limit;
      if (!current()) { return; }
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      message = '文件选择已取消或不可用';
      const files = await new picker.DocumentViewPicker(context).select(options);
      if (!current() || files?.length !== 1) { return; }
      message = '无法读取所选文件，请重新选择';
      const file = await ProjectFile.inspect(files[0]);
      if (!current()) { return; }
      if (file.size > limit * 1048576) {
        this.getUIContext().getPromptAction().showToast({ message: '单个文件最多 ' + limit + ' MiB，请选择较小的文件' });
        return;
      }
      this.file = file; this.fileName = file.name; this.fileLimit = limit;
      this.fileLabel = file.name + ' · ' + (file.size < 1048576 ? file.size + ' 字节' : (file.size / 1048576).toFixed(2) + ' MiB');
      this.filters = false; this.uploadOpen = true; this.uploadError = '';
    } catch {
      if (current()) { this.getUIContext().getPromptAction().showToast({ message }); }
    } finally {
      if (this.uploadReader === reader) { this.picking = false; this.uploadReader = null; reader.cancel(); }
    }
  }
  private async confirmUpload(): Promise<void> {
    if (!this.uploadOpen || !this.file || this.uploading || this.uncertain || !this.acceptsUpload()) { return; }
    const file = this.file, proof = this.proof!, path = this.route.path, name = this.fileName;
    try { projectDestination(path, name); } catch {
      this.uploadError = '请填写有效的文件名，不含路径或保留名称'; return;
    }
    const current = (): boolean => this.uploadOpen && this.file === file && proof === this.proof &&
      this.route.path === path && this.acceptsUpload();
    const task = new ProjectUpload(this.reader!.projectReader(), proof, current);
    this.upload = task; this.uploading = true; this.uploadError = ''; this.percent = 0;
    try {
      const existing = await task.send(file, path, name, (value: number) => {
        if (this.upload === task && current()) { this.percent = value; }
      });
      if (this.upload !== task || !current()) { return; }
      this.stopUpload();
      this.getUIContext().getPromptAction().showToast({ message: existing ? '已核对，同名文件内容一致' : '文件已保存到当前目录' });
      this.refresh();
    } catch (error) {
      if (this.upload !== task) { return; }
      if (task.unknown) {
        this.uncertain = true; this.uploadError = '保存结果未确认，可核对目标文件的完整内容。'; return;
      }
      const reason = (error as Error).message;
      this.uploadError = ['同名文件已存在，请修改上传文件名', '本机文件已变化，请重新选择', '文件超过上传大小设置',
        '上传目标或限额已变化'].includes(reason) ? reason : '上传未完成，请检查连接和文件后重试';
    } finally {
      if (this.upload === task) {
        if (!this.uncertain) { this.upload = null; }
        this.uploading = false;
      }
    }
  }
  private async verifyUpload(): Promise<void> {
    const task = this.upload;
    if (!task || !this.uncertain || this.verifying || !this.acceptsUpload()) { return; }
    this.verifying = true;
    try {
      const matches = await task.verify().catch(() => false);
      if (this.upload !== task || !this.acceptsUpload()) { return; }
      if (!matches) { this.uploadError = '暂未核对到相同内容，请稍后再核对或返回目录查看。'; return; }
      this.stopUpload(); this.getUIContext().getPromptAction().showToast({ message: '已核对，目标文件内容一致' });
      this.refresh();
    } finally { if (this.upload === task) { this.verifying = false; } }
  }
  private stopPreparing(): void {
    this.downloadReader?.cancel(); this.downloadReader = null; this.preparing = false;
  }
  private previewFile(): boolean {
    return !this.choosing && this.active === 'files' && !!this.proof?.directory &&
      this.route.action === 'preview' && !!this.route.path && !this.loading;
  }
  private mayReference(): boolean {
    const proof = this.proof;
    if (!this.attachReference || this.choosing || this.active !== 'files' || this.readingOnly ||
        !this.presented || this.error || this.loading || !proof?.canCompose || proof.denied ||
        !proof.directory || proof.sideParent || proof.temporary || !this.route.path) { return false; }
    try { return !!proof.webVersion || new SessionTarget(proof.verifiedSession).provider === 'codex'; }
    catch { return false; }
  }
  private async useReference(directory: boolean): Promise<void> {
    const proof = this.proof, attach = this.attachReference, path = this.route.path;
    if (!proof || !attach || this.preparing || this.attachingReference) { return; }
    const ticket = this.generation, root = this.document ? this.documentRoot() : 0;
    const current = (): boolean => this.generation === ticket && this.proof === proof && this.visible() &&
      this.mayReference() && !this.uploadOpen && !this.gitTask && this.route.path === path && root >= 0 &&
      (!this.document || this.documentRoot() === root) && (directory ?
        this.route.action === 'files' && this.pathInput === path : this.previewFile());
    if (!current()) { return; }
    this.attachingReference = true;
    try {
      const added = await attach(proof, path, directory, current);
      if (!added && current()) {
        this.getUIContext().getPromptAction().showToast({ message: '请核对当前对话的草稿、附件和项目目录，避免重复引用' });
      }
    } catch { /* The native toast may outlive its window. Never retry a reference automatically. */ }
    finally { this.attachingReference = false; }
  }
  private async prepareDownload(): Promise<void> {
    if (this.preparing || this.attachingReference || this.choosing || !this.visible() || !this.reader || !this.proof || this.loading ||
        !this.proof.directory || !this.route.path || !['files', 'preview'].includes(this.route.action)) { return; }
    const request = this.route.copy(), proof = this.proof, generation = this.generation;
    const root = this.document ? this.documentRoot() : 0;
    if (root < 0) { return; }
    const reader = this.reader.projectReader();
    this.downloadReader = reader; this.preparing = true;
    const current = (): boolean => this.visible() && this.generation === generation && this.downloadReader === reader &&
      this.proof === proof && request.path === this.route.path && request.action === this.route.action &&
      (!this.document || this.documentRoot() === root);
    const prompt = this.getUIContext().getPromptAction();
    const inspect = async (): Promise<ProjectDownload | null> => {
      const result = await reader.project(proof, new ProjectRequest('download-info', request.path));
      if (!current()) { return null; }
      if (result?.denied) {
        if (result.identityRejected) { this.reject(); } else { this.expired(); }
        return null;
      }
      if (!result?.data) { prompt.showToast({ message: result?.message || '无法核对文件' }); return null; }
      return new ProjectDownload(request, result.data);
    };
    try {
      const file = await inspect();
      if (!file || !current()) { return; }
      if (file.directory || file.large) {
        const confirmed = await prompt.showDialog({
          title: file.directory ? '下载文件夹？' : '下载大文件？',
          message: file.path + '\n' + (file.directory ? '将打包为 ZIP，准备完成后显示大小。' :
            '文件大小 ' + (file.size / 1048576).toFixed(1) + ' MiB，超过当前一键下载限额。'),
          buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '下载', color: $r('app.color.accent') }]
        }).then(result => result.index === 1).catch(() => false);
        if (!confirmed || !current()) { return; }
        const fresh = await inspect();
        if (!fresh || !current()) { return; }
        if (!file.matches(fresh)) { prompt.showToast({ message: '文件已变化，请重新选择' }); return; }
      }
      if (current()) { this.download(proof, file); }
    } catch {
      if (current()) { prompt.showToast({ message: '文件已变化、不可读或超过 1 GiB，请在电脑上核对' }); }
    } finally { if (this.downloadReader === reader) { this.stopPreparing(); } }
  }
  private async load(request: ProjectRequest): Promise<void> {
    const ticket = ++this.generation;
    this.stopGit(); this.gitChoices = []; this.gitVersion = '';
    this.stopUpload(); this.stopPreparing(); this.releasePicture();
    clearTimeout(this.restoreTimer);
    this.document = null;
    this.reader?.cancel(); this.pending = request; this.loading = true;
    this.source.replace([]); this.first = 0; this.code = false; this.heading = request.path;
    this.search = request.search; this.pathInput = request.path; this.route = request; this.filters = false;
    this.canBack = this.trail.length > 0 || (request.action === 'files' && !!request.path);
    this.previous = null; this.next = null; this.error = ''; this.note = '';
    try {
      const response = await this.reader!.project(this.proof!, request);
      if (ticket !== this.generation || this.pending !== request) { return; }
      if (!response || response.denied) {
        if (response?.identityRejected) { this.reject(); } else { this.expired(); }
        return;
      }
      if (response.image) {
        const current = (): boolean => ticket === this.generation && this.pending === request;
        const picture = await PicturePreview.decode(response.image.data, current, response.image.mime);
        if (!current()) { picture?.release().catch(() => {}); return; }
        if (!picture) { this.error = '图片格式或尺寸不支持预览。'; return; }
        this.picture = picture; return;
      }
      if (!response.data) { this.error = response.message; return; }
      const result = response.tasks || new ProjectView(request, response.data);
      if (result.imageMime) {
        const current = (): boolean => ticket === this.generation && this.pending === request;
        const picture = await PicturePreview.project(result.imageData, result.imageSize, result.imageMime, current);
        if (!current()) { picture?.release().catch(() => {}); return; }
        if (!picture) { this.error = '暂时无法安全预览此图片，请在电脑上查看'; return; }
        this.picture = picture;
      }
      if (request.action.startsWith('git-')) { this.prepareGit(request, response.data); }
      this.heading = result.heading; this.note = result.note; this.code = !!result.source;
      if (request.action === 'preview' && /\.md$/i.test(request.path) && response.data['kind'] === 'text') {
        this.document = new DocumentLines(result.source, 0, request.path.split('/').pop() || '', request.path);
        return;
      }
      this.previous = result.previous; this.next = result.next; this.source.replace(result.items);
      const first = Math.min(result.items.length - 1 + (result.previous ? 1 : 0), request.first);
      if (first >= 0) {
        this.restoreTimer = setTimeout(() => {
          if (ticket === this.generation && !this.loading) { this.scroll.scrollToIndex(first, false, ScrollAlign.START,
            { extraOffset: LengthMetrics.vp(first === request.first ? request.inset : 0) }); }
        }, 0);
      }
    } catch {
      if (ticket === this.generation) { this.error = '项目内容已变化或位置无效，请返回刷新'; }
    } finally {
      if (ticket === this.generation) { this.loading = false; this.pending = null; }
    }
  }
  @Builder
  private toolButton(tool: string, title: string) {
    Button({ type: ButtonType.Normal }) {
      Text(title).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontWeight(tool === this.active ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(tool === this.active ? $r('app.color.accent') : $r('app.color.ink'))
    }.backgroundColor(tool === this.active ? $r('app.color.selection') : Color.Transparent)
      .padding({ left: PageMetrics.control, right: PageMetrics.control }).borderRadius(PageMetrics.corner)
      .constraintSize({ minHeight: PageMetrics.touch, minWidth: 60 }).onClick(() => this.selectTool(tool))
      .accessibilitySelected(tool === this.active)
      .accessibilityText((tool.startsWith('git-') ? 'Git ' : '') + title + (this.active === tool ? '，已选择' : ''))
  }
  @Builder
  private uploadForm() {
    Scroll() {
      Column({ space: PageMetrics.group }) {
        Text('上传文件').fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
        Text(this.fileLabel).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ink'))
        Column({ space: PageMetrics.pair }) {
          Text('保存到').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          Text((this.proof?.directory || '') + (this.route.path ? '/' + this.route.path : ''))
            .fontSize(TypeScale.body).wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ink'))
        }.width('100%').alignItems(HorizontalAlign.Start)
        Column({ space: PageMetrics.pair }) {
          Text('保存文件名').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          TextInput({ text: this.fileName }).constraintSize({ minHeight: 48 }).fontSize(TypeScale.body)
            .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
            .enabled(!this.uploading && !this.uncertain).accessibilityText('保存文件名')
            .onChange((name: string) => { this.fileName = name; this.uploadError = ''; })
          Text('单个文件最多 ' + this.fileLimit + ' MiB。同名文件不会被覆盖。')
            .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        }.width('100%').alignItems(HorizontalAlign.Start)
        if (this.uploading) {
          Progress({ value: this.percent, total: 100, type: ProgressType.Linear }).style({ enableSmoothEffect: !reducedMotion() }).width('100%').color($r('app.color.accent'))
          Text(this.percent === 100 ? '正在核对保存结果' : '正在上传 ' + this.percent + '%')
            .fontSize(TypeScale.body).fontColor($r('app.color.ink'))
        } else if (this.uploadError) {
          Text(this.uploadError).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.danger'))
        }
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
          if (this.uncertain) {
            ActionButton({ label: this.verifying ? '正在核对' : '核对文件', available: !this.verifying,
              action: () => { this.verifyUpload(); } })
          } else if (!this.uploading) {
            ActionButton({ label: '上传到此目录', available: !!this.fileName.trim(), action: () => { this.confirmUpload(); } })
          }
          ActionButton({ label: this.uncertain ? '返回目录' : this.percent === 100 && this.uploading ? '停止等待' : '取消', secondary: true,
            action: () => this.stopUpload() })
        }.width('100%')
      }.width('100%').alignItems(HorizontalAlign.Start).padding(PageMetrics.pair)
    }.width('100%').height('100%').align(Alignment.TopStart)
  }
  @Builder
  private options() {
    Column({ space: PageMetrics.pair }) {
      TextInput({ text: this.pathInput, placeholder: '项目内的相对目录' }).fontSize(TypeScale.body).constraintSize({ minHeight: 48 })
        .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
        .onFocus(() => this.inputFocus(true)).onBlur(() => this.inputFocus(false))
        .onChange((text: string) => { this.pathInput = text; }).onSubmit(() => this.directory(this.pathInput))
        .accessibilityText('项目内的相对目录')
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
        ActionButton({ label: '前往', secondary: true, action: () => this.directory(this.pathInput) })
        if (!this.choosing && this.proof?.directory && this.route.path && !this.error) {
          if (this.route.action === 'files' && this.mayReference()) {
            ActionButton({ label: this.attachingReference ? '正在核对引用' : '引用此文件夹', secondary: true,
              available: !this.attachingReference && !this.preparing && this.pathInput === this.route.path,
              action: () => { this.useReference(true); } })
          }
          ActionButton({ label: this.preparing ? '正在核对' : '下载当前文件夹', secondary: true,
            available: !this.loading && !this.preparing && !this.attachingReference && this.pathInput === this.route.path,
            action: () => { this.prepareDownload(); } })
        }
        ActionButton({ label: '项目根目录', secondary: true, action: () => this.directory('') })
        ActionButton({ label: this.route.hidden ? '不显示隐藏项' : '显示隐藏项', secondary: true,
          action: () => this.apply(this.search, this.route.sort, !this.route.hidden) })
        ForEach(this.orders, (name: string, index: number) => {
          ActionButton({ label: name, secondary: index !== this.route.sort,
            action: () => this.apply(this.search, index, this.route.hidden) })
        })
      }.width('100%')
    }.width('100%')
  }
  @Builder
  private header() {
    Column({ space: 4 }) {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(4) } }) {
        if (this.active !== 'side' && this.active !== 'terminal' && this.canBack) { ActionButton({ label: '返回', quiet: true, secondary: true, action: () => this.back() }) }
        if (!this.choosing || this.route.action === 'files') {
          ActionButton({ label: this.toolsHidden() ? '展开工具栏' : '工作区', quiet: true, secondary: true,
            symbol: this.toolsHidden() ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_up'),
            focusKey: 'project-toolbar', action: () => this.toggleTools() })
            .accessibilityText(this.toolsHidden() ? '展开工具栏' : '收起工作区工具栏')
            .onAreaChange(() => {
              const ui = this.getUIContext();
              this.measureTools(this.availableHeight, ui.px2vp(ui.fp2px(TypeScale.body)) / TypeScale.body);
            })
        }
        Blank().height(48).flexGrow(1).flexBasis(0)
          .gesture(TapGesture({ count: 2 }).onAction(() => { if (this.toolsHidden()) { this.toggleTools(); } }))
        if (this.active === 'side') {
          ForEach([this.directoryRevision], (revision: number) => {
            if (this.directoryMode) {
              if (this.directoryMode === 'cancel') {
                ActionButton({ label: '取消打开', quiet: true, secondary: true, focusKey: 'project-refresh-side',
                  action: () => this.invokeDirectoryAction(revision) })
              } else {
                ReadingAction({ label: this.directoryMode === 'loading' ? '正在读取侧聊' : '刷新侧聊',
                  icon: $r('sys.symbol.arrow_clockwise'), available: this.directoryMode !== 'loading',
                  action: () => this.invokeDirectoryAction(revision) }).id('project-refresh-side')
              }
            }
          }, (revision: number) => String(revision))
        }
        if (this.active !== 'side' && this.active !== 'terminal') {
          ReadingAction({ label: '刷新', icon: $r('sys.symbol.arrow_clockwise'), available: !this.loading, action: () => this.refresh() })
        }
        if (this.choosing) {
          ActionButton({ label: '取消', quiet: true, secondary: true, action: () => this.close() })
        }
      }.width('100%')
      if (this.choosing) {
        if (this.route.path && !this.loading && !this.error) {
          ActionButton({ label: '引用此文件夹', secondary: true, action: () => this.choose(this.route.path, true) })
        } else if (!this.route.path) {
          Text('选择要引用的项目文件，或打开文件夹后引用整个目录。')
            .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).width('100%')
        }
      } else if (!this.toolsHidden()) {
        Scroll() {
          Row({ space: 4 }) {
            this.toolButton('files', '文件')
            if (this.proof?.terminal) { this.toolButton('terminal', '终端') }
            if (this.proof?.sideChats) { this.toolButton('side', '侧聊') }
            if (this.proof?.tasks) { this.toolButton('agents', this.proof?.webVersion ? '后台任务' : '子智能体') }
            Divider().vertical(true).height(18).color($r('app.color.separator')).margin({ left: PageMetrics.pair, right: PageMetrics.pair })
            Text('Git').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.subtle'))
              .margin({ right: PageMetrics.small })
            ForEach(this.tools.slice(1), (tool: string, i: number) => { this.toolButton(tool, this.names[i + 1]) })
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
          .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
      }
      if (this.active !== 'side' && this.active !== 'terminal') { this.toolHeader() }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
  private inlineGit(): boolean {
    return this.roomyHeader && !this.toolsHidden() && !this.loading && !this.error && !!this.heading &&
      (this.route.action === 'git-history' || this.gitChoices.length > 0);
  }
  @Builder
  private gitActionButton() {
    if (this.route.action === 'git-history') {
      ActionButton({ label: this.route.currentBranch ? '查看全部分支' : '仅看当前分支', secondary: true, quiet: true,
        action: () => {
          const next = new ProjectRequest('git-history'); next.currentBranch = !this.route.currentBranch; this.load(next);
        } })
    } else if (this.gitChoices.length > 1) {
      ActionButton({ label: this.gitMenu ? '收起操作' : 'Git 操作', secondary: true, quiet: true,
        action: () => { this.gitMenu = !this.gitMenu; } })
    } else if (this.gitChoices.length === 1) {
      ForEach(this.gitChoices, (action: string) => {
        ActionButton({ label: this.gitLabel(action), secondary: true, quiet: true, danger: action === 'abort-merge',
          action: () => this.reviewGit(action) })
      })
    }
  }
  @Builder
  private toolHeader() {
    Column({ space: 4 }) {
      if (this.heading && (this.toolsHidden() || this.active !== 'agents' || this.heading !== '子智能体')) {
        Row({ space: PageMetrics.pair }) {
          Text(this.heading).layoutWeight(1).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight)
            .wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ink'))
          if (this.inlineGit()) { this.gitActionButton() }
          if (this.route.action === 'files' && this.source.totalCount() > 0 && this.note) {
            Text(this.note).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontFeature('tnum').fontColor($r('app.color.subtle'))
              .constraintSize({ maxWidth: '40%' }).wordBreak(WordBreak.BREAK_ALL).textAlign(TextAlign.End)
          }
        }.width('100%').padding({ left: PageMetrics.pair, right: PageMetrics.pair, top: 4, bottom: 4 })
          .gesture(TapGesture({ count: 2 }).onAction(() => { if (!this.inlineGit()) { this.toggleTools(); } }))
      }
      if (!this.toolsHidden() && this.route.action === 'files') {
        Row({ space: PageMetrics.small }) {
          Search({ value: this.search, placeholder: '搜索当前目录' }).layoutWeight(1).constraintSize({ minHeight: 48 })
            .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
            .onFocus(() => this.inputFocus(true)).onBlur(() => this.inputFocus(false))
            .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner).accessibilityText('搜索当前目录')
            .maxLength(200).onChange((text: string) => { this.search = text; })
            .onSubmit(() => this.apply(this.search, this.route.sort, this.route.hidden))
          if (!this.choosing && this.proof?.directory && this.proof?.draftGateway && !this.error) {
            Button({ type: ButtonType.Normal }) {
              if (this.picking && this.presented) {
                LoadingProgress().width(20).height(20).color($r('app.color.accent'))
              } else {
                Text('上传').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ink'))
              }
            }.constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch, maxWidth: '26%' })
              .padding(PageMetrics.small).backgroundColor(Color.Transparent).borderRadius(PageMetrics.corner)
              .enabled(!this.picking && !this.preparing && !this.loading)
              .accessibilityText(this.picking ? '正在选择文件' : '上传文件').onClick(() => { this.selectUpload(); })
          }
          Button({ type: ButtonType.Normal }) {
            if (this.filters) {
              Text('完成').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.accent'))
            } else {
              Image($r('app.media.rail_filter')).width(22).height(22).accessibilityLevel('no')
                .fillColor(this.route.sort || this.route.hidden ? $r('app.color.accent') : $r('app.color.ink'))
            }
          }.constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch, maxWidth: '26%' })
            .padding(PageMetrics.small).backgroundColor(Color.Transparent).borderRadius(PageMetrics.corner)
            .accessibilityText(this.filters ? '完成筛选' : '筛选和排序').onClick(() => {
              this.filters = !this.filters;
              if (this.filters && this.tight()) { this.keepExpanded = true; }
            })
        }.width('100%')
        if (this.filters) { this.options() }
      }
      if (!this.toolsHidden() && !this.loading && !this.error) {
        if (!this.inlineGit() && (this.route.action === 'git-history' || this.gitChoices.length > 0)) {
          this.gitActionButton()
        }
        if (this.gitMenu && this.gitChoices.length > 1) {
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
            ForEach(this.gitChoices, (action: string) => {
              ActionButton({ label: this.gitLabel(action), secondary: true, danger: action === 'abort-merge',
                action: () => this.reviewGit(action) })
            })
          }.width('100%')
        }
      }
      if (this.note && (!this.heading || this.route.action !== 'files' || !this.source.totalCount())) {
        Text(this.note).fontSize(TypeScale.note).width('100%').lineHeight(TypeScale.noteLine)
          .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
  @State stoppingJob: boolean = false;
  private async stopJob(item: ProjectItem): Promise<void> {
    const proof = this.proof, generation = this.generation;
    if (this.stoppingJob || !proof?.webVersion || !item.stoppable || !this.visible()) { return; }
    this.stoppingJob = true;
    try {
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: '停止后台任务？', message: item.title,
        buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '停止', color: $r('app.color.danger') }] });
      if (choice.index !== 1 || generation !== this.generation || !this.visible() || this.proof !== proof) { return; }
      const result = await this.webAction(proof, 'stop-task', { 'taskId': item.stoppable });
      if (generation !== this.generation || !this.visible()) { return; }
      this.note = result === 'submitted' ? '已请求停止，请刷新核对任务状态' :
        result === 'blocked' ? '任务已变化，请刷新' : '结果待核对，请在电脑端查看';
    } catch { /* dialog closed */ }
    finally { this.stoppingJob = false; }
  }
  @Builder
  private entry(item: ProjectItem) {
    if (item.stoppable && this.proof?.webVersion && !this.choosing) {
      ActionButton({ label: '停止任务', secondary: true, danger: true, action: () => { this.stopJob(item); } })
    }
    if (item.style === 'output') {
      TaskOutput({ item: item })
    } else if (item.style === 'assistant' || item.style === 'user' || item.style === 'info') {
      Column({ space: 4 }) {
        Text(item.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        if (item.style === 'info') {
          Text(item.title).wordBreak(WordBreak.BREAK_ALL).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.subtle')).copyOption(CopyOptions.LocalDevice)
        } else {
          ReadingMessage({ item: new ReadingRow({ 'role': item.style, 'text': item.title }) })
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding(PageMetrics.pair)
    } else if (this.code) {
      Text(item.title.endsWith('\n') ? item.title.slice(0, -1) || ' ' : item.title)
        .fontFamily('monospace').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).width('100%')
        .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
        .fontColor(item.style === 'remove' ? $r('app.color.danger') : item.style === 'add' ? $r('app.color.diff_add') :
          item.style === 'hunk' ? $r('app.color.accent') : $r('app.color.ink'))
    } else if (item.next) {
      Column() {
        Button({ type: ButtonType.Normal }) {
          if (this.route.action === 'files') {
            Row({ space: PageMetrics.pair }) {
              Image(item.style === 'directory' ? $r('app.media.rail_folder') : $r('app.media.rail_file'))
                .width(20).height(20).fillColor(item.style === 'directory' ? $r('app.color.accent') : $r('app.color.subtle'))
                .accessibilityLevel('no')
              Text(item.title).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).layoutWeight(1).wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ink'))
              if (item.style !== 'directory') {
                Text(item.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).fontFeature('tnum')
                  .constraintSize({ maxWidth: '34%' }).wordBreak(WordBreak.BREAK_ALL)
              }
            }.width('100%')
          } else {
            Column({ space: 4 }) {
              Text(item.title).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ink'))
              Text(item.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.subtle'))
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
        }.width('100%').constraintSize({ minHeight: 48 }).borderRadius(PageMetrics.corner)
          .padding({ top: PageMetrics.pair, bottom: PageMetrics.pair, right: PageMetrics.pair,
            left: PageMetrics.pair + Math.min(5, item.next?.depth || 0) * 12 })
          .accessibilityText(item.title + (item.detail ? '，' + item.detail : ''))
          .backgroundColor(Color.Transparent).onClick(() => this.openEntry(item))
        if (item.style === 'branch' && this.gitChoices.length && !this.error) {
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
            ActionButton({ label: '切换', secondary: true, action: () => this.reviewGit('switch-branch', item) })
            ActionButton({ label: '合并到当前分支', secondary: true, action: () => this.reviewGit('merge', item) })
          }.width('100%').padding(PageMetrics.pair)
        }
      }.width('100%')
    } else {
      Column({ space: 4 }) {
        Text(item.title).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
        Text(item.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
      }.width('100%').alignItems(HorizontalAlign.Start).padding(PageMetrics.pair)
    }
  }
  @Builder
  private gitForm(task: ProjectGit) {
    GitReview({ task: task, action: this.gitAction, dismiss: (message: string) => this.finishGit(task, message) })
  }
  build() {
    Stack() {
      if (this.gitAction && this.gitTask) { this.gitForm(this.gitTask) }
      if (this.uploadOpen) { this.uploadForm() }
      this.browser()
    }.width('100%').height('100%').padding(PageMetrics.control).backgroundColor($r('app.color.paper'))
      .onAreaChange((_previous, area) => {
        const ui = this.getUIContext();
        const scale = ui.px2vp(ui.fp2px(TypeScale.body)) / TypeScale.body;
        this.roomyHeader = Number(area.width) >= 408 * Math.max(1, scale);
        this.measureTools(Number(area.height), scale);
      })
  }
  @Builder
  private browser() {
    Column({ space: PageMetrics.pair }) {
      Scroll() { this.header() }.enabled(!this.readingOnly).width('100%').constraintSize({ maxHeight: this.filters ? '72%' : '48%' })
      Divider().color($r('app.color.separator'))
      if (this.terminalMounted && this.reader && this.proof) {
        TerminalPanel({ reader: this.reader, proof: this.proof, bookmark: this.bookmark, slot: this.terminalSlot,
          shown: this.active === 'terminal' && this.presented,
          visible: () => this.active === 'terminal' && this.visible() })
          .layoutWeight(1).width('100%').visibility(this.active === 'terminal' ? Visibility.Visible : Visibility.None)
          .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
          .enabled(!this.readingOnly && this.active === 'terminal').accessibilityLevel(this.active === 'terminal' ? 'auto' : 'no-hide-descendants')
      }
      if (this.sideMounted && this.sideReader && this.proof) {
        SidePanel({ readingOnly: this.readingOnly, resumeAction: this.resumeAction, resumeTap: this.resumeTap, streamFocused: this.streamFocused, liveSideVersion: this.liveSideVersion, watchQueue: this.watchQueue, journal: this.journal, presented: this.active === 'side' && this.presented, reader: this.sideReader, root: this.proof, lifecycle: this.sideLifecycle, follow: this.followSide, sideTransfer: this.sideTransfer, editableRoot: this.editableRoot, bookmark: this.bookmark,
          display: this.display,
          visible: () => this.active === 'side' && this.visible(), close: this.close, reject: this.reject,
          directoryAction: (mode, command) => this.setDirectoryAction(mode, command),
            returnMain: this.returnMain,
          registerBack: (callback: () => void) => { this.sideBack = callback; } })
          .layoutWeight(1).width('100%').visibility(this.active === 'side' ? Visibility.Visible : Visibility.None)
          .enabled(this.active === 'side').accessibilityLevel(this.active === 'side' ? 'auto' : 'no-hide-descendants')
      }
      if (this.active !== 'side' && this.active !== 'terminal') { this.contents() }
    }.width('100%').height('100%').visibility(this.uploadOpen || this.gitAction ? Visibility.None : Visibility.Visible)
      .enabled((!this.readingOnly || this.active === 'side') && !this.uploadOpen && !this.gitAction).accessibilityLevel(this.uploadOpen || this.gitAction ? 'no-hide-descendants' : 'auto')
  }
  @Builder
  private contents() {
      if (this.document) {
        ReadingDocument({ content: this.document, reader: () => this.reader?.projectReader() || null,
          access: () => this.presented && !this.loading && this.active === 'files' ? this.proof : null,
          projectFile: this.previewFile(), projectWritable: this.mayReference(), checkingFile: this.preparing,
          attachingFile: this.attachingReference, referenceFile: () => { this.useReference(false); },
          downloadFile: () => { this.prepareDownload(); },
          register: (back, root) => { this.documentBack = back; this.documentRoot = root; } }).width('100%').layoutWeight(1)
      } else if (this.picture) {
        ReadingPicture({ picture: this.picture, label: '项目图片 ' + this.heading })
          .width('100%').layoutWeight(1)
      } else {
        List({ scroller: this.scroll }) {
          if (this.loading) {
            ListItem() { SurfaceMessage({ loading: this.presented, message: '正在读取' }) }
          } else if (this.error) {
            ListItem() {
              Column({ space: PageMetrics.pair }) {
                SurfaceMessage({ message: this.error, error: true })
                ActionButton({ label: '重新读取', secondary: true, action: () => this.refresh() })
              }.width('100%')
            }
          }
          if (this.previous) {
            ListItem() { ActionButton({ label: '上一页', secondary: true, action: () => { if (this.previous) { this.load(this.previous); } } }) }
          }
          LazyForEach(this.source, (item: ProjectItem) => {
            ListItem() { this.entry(item) }
          }, (_item: ProjectItem, index: number) => this.source.key(index))
          if (this.next) {
            ListItem() {
              ActionButton({ label: this.active === 'git-history' ? '载入更早提交' : '下一页', secondary: true, action: () => {
                if (this.next) {
                  if (this.active === 'git-history') { this.remember(); this.next.first = this.first; this.next.inset = this.route.inset; }
                  this.load(this.next);
                }
              } })
            }
          }
        }.layoutWeight(1).width('100%').cachedCount(3)
          .onScrollIndex((first: number) => { if (!this.loading && first >= 0) { this.first = first; } })
          .onTouch((event: TouchEvent) => {
            if (event.type === TouchType.Down) {
              clearTimeout(this.restoreTimer);
              if (this.code) { event.stopPropagation(); }
            }
          })
      }
      if (!this.document && this.previewFile()) {
        ProjectFileActions({ writable: this.mayReference(), checking: this.preparing, attaching: this.attachingReference,
          reference: () => { this.useReference(false); }, download: () => { this.prepareDownload(); } })
          .enabled(!this.readingOnly)
      }
  }
}
