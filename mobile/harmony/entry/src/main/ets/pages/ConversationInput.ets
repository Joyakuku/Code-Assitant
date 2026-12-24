import { LocalChat } from '../services/StartupReading';
import { Motion } from './Motion';
import { GatewayHttp } from '../services/GatewayHttp';
import { sameWriter } from '../services/NativeCommands';
import { common } from '@kit.AbilityKit';
import { DraftTransfer } from '../services/DraftTransfer';
import { ModelCatalog, NativeDraft, PermissionCatalog } from '../services/NativeDraft';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
import { ReadingMetrics } from '../services/ReadingMetrics';
import { SelectedAttachment } from '../services/SelectedAttachment';
import { SideTransfer } from '../services/SideTransfer';
import { ActionButton } from './ActionButton';
import { DraftPanel } from './DraftPanel';
import { ProjectPanel } from './ProjectPanel';
import { SideComposer } from './SideComposer';
import { PageMetrics, TypeScale } from './TypeScale';

// Lives in the reader, including while the keyboard is closed. Session changes
// invalidate outstanding callbacks before another editor can be displayed.
@Component
export struct ConversationInput {
  side: boolean = false;
  reader: () => OnlineReader | null = () => null;
  @State previewOwner: string = '';
  @Prop previewNote: string = '';
  private adoptPreview: (model: NativeDraft, take: (text: string) => boolean) => void = () => {};
  metrics: ReadingMetrics | null = null;
  current: () => ReaderSnapshot | null = () => null;
  workspaceCurrent: () => boolean = () => false;
  openComposer: (proof: ReaderSnapshot) => Promise<DraftTransfer | null> = async () => null;
  openSide: (proof: ReaderSnapshot) => Promise<SideTransfer | null> = async () => null;
  registerInstall: (flush: () => Promise<boolean>) => void = () => {};
  register: (update: () => void, quote: (text: string, key: string) => void, back: () => boolean) => void = () => {};
  writing: (active: boolean) => void = () => {};
  manage: () => void = () => {};
  stop: () => void = () => {};
  refresh: () => void = () => {};
  reject: () => void = () => {};
  @Prop @Watch('resumeChanged') paused: boolean = false;
  private resumeChanged(): void { if (!this.paused && this.active) { this.update(); } }
  @Prop resumeAction: string = '';
  @Prop pendingReview: boolean = false;
  reviewReturned: () => void = () => {};
  resumeTap: () => void = () => {};
  @Prop ready: boolean = false;
  @Prop connecting: boolean = false;
  @Prop connectAvailable: boolean = false;
  recover: () => void = () => {};
  @Prop canManage: boolean = false;
  @Prop canStop: boolean = false;
  private generation: number = 0;
  private active: boolean = false;
  private transferDraft: DraftTransfer | null = null;
  private editorAttempt: string = '';
  private filesChanged: (dirty: boolean) => void = () => {};
  private flushEditor: () => Promise<boolean> = async () => true;
  private quote: (text: string, key: string) => void = () => {};
  private back: () => boolean = () => false;
  @State editingDraft: NativeDraft | null = null;
  @State sideEditor: SideTransfer | null = null;
  @State openingDraft: boolean = false;
  @State choosingReference: boolean = false;
  @State fileProgress: string = '';
  @State submitStatus: string = '';
  @State pendingPreview: string = '';
  @State checkingPreview: string = '';
  private checkingOwner: ReaderSnapshot | null = null;
  private checkInput(model: NativeDraft | SideTransfer, mode: string): void {
    this.checkingPreview = ''; this.checkingOwner = null;
    if (!['send', 'queue', 'steer'].includes(mode) || !this.active || !this.workspaceCurrent() ||
        (model !== this.editingDraft && model !== this.sideEditor)) { return; }
    // This is the disabled draft, before the durable claim. Do not serialize
    // long quotes, change the draft, or permit typing over it at this stage.
    const owner = this.current();
    if (!owner || owner.denied) { return; }
    this.checkingOwner = owner;
    const fields = model.fields;
    const words = fields.text.slice(0, 160).replace(/[\ud800-\udbff]$/, '').trim();
    const parts: string[] = [];
    if (fields.quotes.length) { parts.push('引用 ' + fields.quotes.length); }
    if (model.files.length) { parts.push('附件 ' + model.files.length); }
    if (words) { parts.push(words); }
    this.checkingPreview = parts.join(' · ');
  }
  @State following: string = '';
  private followingOwner: ReaderSnapshot | null = null;
  private prefilled: boolean = false;
  private showPending(proof: ReaderSnapshot | null, preview: string, count: number): void {
    const live = this.current();
    if (!this.active || !proof || !live || !this.workspaceCurrent() || !sameWriter(proof, live)) { return; }
    if (this.followingOwner && !sameWriter(this.followingOwner, live)) { this.following = ''; }
    this.followingOwner = proof; this.checkingPreview = ''; this.checkingOwner = null;
    this.pendingPreview = preview.replace(/[\ud800-\udbff]$/, '') + (count ? ' · 附件 ' + count : '') || '正在提交';
  }
  private takeFollowing(proof: ReaderSnapshot, editor: NativeDraft | SideTransfer): boolean {
    const live = this.current();
    if (!this.followingOwner || !this.following) { return false; }
    if (!live || !sameWriter(this.followingOwner, proof) || !sameWriter(proof, live)) {
      this.followingOwner = null; this.following = ''; return false;
    }
    // Never overwrite an existing draft, its attachments or a conflicting edit.
    if (editor.fields.text || editor.fields.quotes.length || editor.files.length ||
        (editor instanceof NativeDraft && (editor.needsReview() || editor.skillIds.length || editor.extras()))) { return false; }
    editor.fields.text = this.following;
    editor.fields.select(this.following.length, this.following.length);
    this.followingOwner = null; this.following = '';
    return true;
  }
  @State error: string = '';
  acceptFrame: (use: (data: ArrayBuffer) => Promise<boolean>) => void = () => {};
  acceptPng: (use: (data: ArrayBuffer) => Promise<boolean>) => void = () => {};
  private referenceReader: OnlineReader | null = null;
  private referenceBack: () => void = () => {};

  aboutToAppear(): void {
    this.active = true;
    this.registerInstall(async () => {
      if (!this.active || this.openingDraft || this.choosingReference || this.fileProgress || this.following ||
          this.pendingPreview || this.checkingPreview || this.editingDraft?.pending().length ||
          this.editingDraft?.files.some(file => file.checking)) { return false; }
      return await this.flushEditor() && this.active && !this.openingDraft && !this.following;
    });
    if (!this.side) { this.acceptFrame(data => this.draftUpload('', data)); this.acceptPng(data => this.draftUpload('', data)); }
    this.register(() => this.update(), (text, key) => {
      if (this.active && this.workspaceCurrent() && !this.openingDraft) { this.quote(text, key); }
    }, () => {
      if (this.choosingReference) { this.referenceBack(); return true; }
      return this.openingDraft || this.back();
    });
    this.update();
  }
  aboutToDisappear(): void {
    this.active = false;
    this.register(() => {}, () => {}, () => false);
    this.reset();
  }
  private toast(message: string): void {
    if (this.active && message) { this.getUIContext().getPromptAction().showToast({ message, duration: 2200 }); }
  }
  private reset(preserveFollowing: boolean = false): void {
    this.checkingPreview = ''; this.checkingOwner = null; this.pendingPreview = ''; this.prefilled = false;
    if (!preserveFollowing || !this.following) { this.following = ''; this.followingOwner = null; }
    this.previewOwner = ''; this.adoptPreview = () => {};
    this.generation++; this.hideReferences(); this.fileProgress = ''; this.submitStatus = '';
    this.transferDraft?.release(); this.sideEditor?.release();
    this.transferDraft = null; this.editingDraft = null; this.sideEditor = null; this.openingDraft = false;
    this.quote = () => {}; this.back = () => false; this.flushEditor = async () => true; this.filesChanged = () => {};
    if (this.active) { this.writing(false); }
  }
  private update(): void {
    const proof = this.current();
    if (this.checkingOwner && (!proof || !this.workspaceCurrent() || !sameWriter(this.checkingOwner, proof))) {
      this.checkingPreview = ''; this.checkingOwner = null;
    }
    if (proof && this.followingOwner && !sameWriter(this.followingOwner, proof) &&
        (proof.verifiedSession !== this.followingOwner.verifiedSession || proof.binding !== this.followingOwner.binding ||
         proof.writerScope !== this.followingOwner.writerScope || proof.directory !== this.followingOwner.directory ||
         proof.draftGateway !== this.followingOwner.draftGateway ||
         proof.draftAccount !== this.followingOwner.draftAccount || proof.parentAccount !== this.followingOwner.parentAccount ||
         proof.sideParent !== this.followingOwner.sideParent || proof.temporary !== this.followingOwner.temporary || proof.denied)) {
      this.following = ''; this.followingOwner = null; this.pendingPreview = '';
    }
    if (!this.active || this.openingDraft) { return; }
    if (!proof || this.paused) { this.hideReferences(); return; }
    if (this.error === '无法打开输入框') { this.error = ''; }
    if (!this.transferDraft && !this.sideEditor) {
      if (!this.error) { this.prepare(proof); }
      return;
    }
    if (this.transferDraft?.refresh(proof) || this.sideEditor?.refresh(proof)) {
      this.filesChanged(false);
    } else {
      this.reset(); this.error = '会话已变化，请重新核对';
    }
  }
  private async prepare(proof: ReaderSnapshot): Promise<void> {
    const ticket = ++this.generation;
    this.openingDraft = true; this.error = '';
    try {
      if (this.side) {
        const side = await this.openSide(proof);
        if (ticket !== this.generation) { side?.release(); return; }
        if (!side) { throw new Error('侧聊已变化'); }
        this.takeFollowing(proof, side);
        this.sideEditor = side;
      } else {
        this.editorAttempt = this.metrics?.begin('打开编辑器') || '';
        const session = await this.openComposer(proof);
        if (ticket !== this.generation) { session?.release(); return; }
        if (!session) { throw new Error('会话已变化'); }
        const model = session.input();
        if (this.previewOwner) {
          const owner = await LocalChat.editorScope(proof).catch(() => '');
          const live = this.current();
          if (!model || ticket !== this.generation || !live || this.paused || !this.workspaceCurrent() || !sameWriter(proof, live)) {
            await session.release();
            if (ticket !== this.generation || !live || this.paused) { return; }
            if (!sameWriter(proof, live)) { this.previewOwner = ''; }
            throw new Error('会话已变化');
          }
          // Keep a conflicting preview in the existing follow-up editor.
          // Only an empty draft can accept it. A pending receipt owns its
          // original outbox entry independently of the next draft.
          this.adoptPreview(model, (text: string): boolean => {
            if (!text || !owner || owner !== this.previewOwner) { return false; }
            this.followingOwner = proof; this.following = text;
            return this.takeFollowing(proof, model);
          });
          this.previewOwner = ''; this.adoptPreview = () => {};
        } else { this.prefilled = !!model && this.takeFollowing(proof, model); }
        this.transferDraft = session;
        this.editingDraft = model;
        this.metrics?.mark('编辑权已核对', this.editorAttempt);
      }
    } catch (error) {
      if (ticket === this.generation) {
        this.error = (error as Error).message.includes('消息管理') ? '请在消息管理中核对上次发送结果' : '无法打开输入框';
      }
    } finally {
      if (ticket === this.generation) {
        this.openingDraft = false;
        if (!this.error) { this.update(); }
      }
    }
  }
  private async measureEditor(model: NativeDraft, visible: () => boolean): Promise<void> {
    const session = this.transferDraft, attempt = this.editorAttempt;
    const current = (): boolean => session === this.transferDraft && model === this.editingDraft && this.workspaceCurrent() &&
      !this.openingDraft && !this.choosingReference && visible();
    if (session && current() && await session.initialSendReady() && current()) {
      this.metrics?.mark('原生草稿允许发送', attempt);
    }
  }
  private async draftUpload(id: string, png: ArrayBuffer | null = null): Promise<boolean> {
    const session = this.transferDraft, editor = this.editingDraft;
    if (this.paused || !session || !editor?.canUpload || this.openingDraft || this.choosingReference || !this.workspaceCurrent()) { return false; }
    const current = (): boolean => session === this.transferDraft && this.workspaceCurrent() && !!session.projectProof();
    this.openingDraft = true;
    try {
      if (!await this.flushEditor() || !current()) { return false; }
      let name = '', data: ArrayBuffer | null = null;
      if (!id) {
        if (editor.files.length >= 10 || editor.remainingBytes() < 1) {
          this.toast('附件已达上限，请先移除部分附件'); return false;
        }
        const file = png ? SelectedAttachment.sketch(png) : await SelectedAttachment.pick(getContext(this) as common.UIAbilityContext,
          editor.remainingBytes(), current, () => { this.fileProgress = '正在读取文件'; });
        if (!file) { return false; }
        if (!file.data) { this.toast('单个文件需为 1 字节至 20 MB，附件合计不超过 100 MB'); return false; }
        name = file.name; data = file.data;
      }
      if (!current()) { return false; }
      this.fileProgress = id ? '正在核对上传结果' : '正在上传 ' + name;
      const status = await session.uploadFile(name, data, id);
      if (!current()) { return false; }
      this.filesChanged(status === 'unsaved');
      if (status === 'checkExisting') { this.toast('此文件已有待确认的上传，请先核对原记录'); }
      if (status === 'unknown') { this.toast('上传结果待确认，稍后可按原编号核对'); }
      if (status === 'blocked') { this.toast('未能处理附件，请核对文件与当前会话'); }
      if (status === 'unsaved') { await this.flushEditor(); }
      return status === 'ready' || (status === 'unsaved' || status === 'unknown') && !!data && editor.files.some(file => file.preview === data);
    } catch {
      if (current()) { this.toast('无法读取所选文件，请检查访问权限'); }
      return false;
    } finally {
      if (session === this.transferDraft) { this.fileProgress = ''; this.openingDraft = false; this.update(); }
    }
  }
  private async chooseReference(): Promise<void> {
    const session = this.transferDraft;
    if (!session || !this.workspaceCurrent() || this.openingDraft || this.choosingReference || !this.editingDraft || !this.reader()) { return; }
    this.openingDraft = true;
    try {
      if (!await this.flushEditor() || session !== this.transferDraft || !session.projectProof() || !this.reader()) { return; }
      const online = this.reader();
      if (!online) { return; }
      this.referenceReader = online.projectReader();
      this.choosingReference = true;
    } finally { if (session === this.transferDraft) { this.openingDraft = false; this.update(); } }
  }
  private hideReferences(): void {
    this.choosingReference = false; this.referenceReader?.cancel(); this.referenceReader = null;
    this.referenceBack = () => {};
  }
  private async addReference(path: string, directory: boolean): Promise<void> {
    const session = this.transferDraft;
    if (!session || !this.workspaceCurrent() || !this.choosingReference || this.openingDraft || !this.editingDraft) { return; }
    this.openingDraft = true;
    try {
      await session.attachProject(path, directory);
      if (session !== this.transferDraft) { return; }
      this.hideReferences(); this.filesChanged(true); await this.flushEditor();
    } catch (error) {
      if (session === this.transferDraft) {
        this.toast((error as Error).message === '已经添加了此附件' ? '已经添加了此附件' : '无法引用，请核对项目、文件和连接');
      }
    } finally { if (session === this.transferDraft) { this.openingDraft = false; this.update(); } }
  }
  private async changePermission(catalog: PermissionCatalog, preset: string, confirmed: boolean): Promise<void> {
    const session = this.transferDraft;
    if (!session || this.openingDraft || !this.workspaceCurrent()) { return; }
    this.openingDraft = true;
    try {
      const status = await session.applyPermission(catalog, preset, confirmed);
      if (session !== this.transferDraft) { return; }
      this.toast(status === 'applied' ? '已更新对话权限' : status === 'blocked' ?
        '权限或会话已变化，请重新核对' : '权限修改结果待确认，请核对当前设置');
      this.refresh();
    } finally { if (session === this.transferDraft) { this.openingDraft = false; this.update(); } }
  }
  private async changeEditorModel(catalog: ModelCatalog, model: string, effort: string): Promise<void> {
    const session = this.transferDraft;
    if (!session || this.openingDraft || !this.workspaceCurrent()) { return; }
    this.openingDraft = true;
    try {
      const status = await session.applyModel(catalog, model, effort);
      if (session !== this.transferDraft) { return; }
      if (status !== 'applied') {
        this.toast(status === 'blocked' ? '当前无法更改模型，请重新选择' : '模型设置待确认，请查看会话');
      }
      this.refresh();
    } finally { if (session === this.transferDraft) { this.openingDraft = false; this.update(); } }
  }
  private completed(message: string): void {
    if (!this.active) { return; }
    this.toast(message); this.reset(true);
    // Release the old editor before refresh callbacks can mount another
    // model on the same ArkUI component with its previous selection.
    this.openingDraft = true;
    this.refresh();
    const ticket = this.generation;
    setTimeout(() => { if (ticket === this.generation && this.active) { this.openingDraft = false; this.update(); } }, 0);
  }
  newChat: (() => void) | null = null;
  private async composerAction(version: string, action: string, objective: string): Promise<string> {
    const session = this.transferDraft;
    if (!session || this.openingDraft || !this.editingDraft || !this.workspaceCurrent()) { return 'blocked'; }
    this.openingDraft = true;
    try {
      const result = await session.composerAction(version, action, objective);
      if (session !== this.transferDraft || !this.workspaceCurrent()) { return 'unknown'; }
      this.refresh();
      if (result === 'submitted') { this.toast(action === 'compact' ? '已提交上下文压缩' : '目标已更新'); }
      return result;
    } finally { if (session === this.transferDraft) { this.openingDraft = false; this.update(); } }
  }
  private async submitEditor(mode: string): Promise<void> {
    const session = this.transferDraft;
    if (!session || this.openingDraft || !this.editingDraft || !this.workspaceCurrent()) { return; }
    const operation = GatewayHttp.begin(mode === 'check' ? 'check' : 'main');
    this.openingDraft = true;
    this.submitStatus = mode === 'check' ? '正在核对回执' : mode === 'queue' ? '正在核对排队条件' :
      mode === 'steer' ? '正在核对补充条件' : this.current()?.prepareDesktop ? '正在连接原桌面会话' : '正在核对发送条件';
    this.checkInput(this.editingDraft, mode);
    operation?.mark('feedback');
    try {
      if (!await this.flushEditor() || session !== this.transferDraft || !this.workspaceCurrent()) { return; }
      operation?.mark('saved');
      const proof = this.current();
      const status = await session.submit(mode, (preview, count) => {
        operation?.mark('claimed');
        if (session === this.transferDraft) {
          this.submitStatus = mode === 'queue' ? '正在请求排队' : mode === 'steer' ? '正在提交补充' : '发送中，等待电脑确认';
          this.showPending(proof, preview, count);
        }
      }, operation);
      operation?.mark(status);
      if (session !== this.transferDraft) { return; }
      if (status === 'connection') {
        this.toast('未连接到原桌面会话，消息未发送，输入已保留');
        this.refresh(); return;
      }
      if (status === 'blocked' || status === 'waiting') {
        this.toast(status === 'waiting' ? '会话暂时无法接收新消息。输入已保留，请稍后再发' :
          '未能核实发送条件，输入已保留');
        this.refresh(); return;
      }
      this.completed(status === 'submitted' ? (mode === 'queue' ? '已排队' : mode === 'steer' ? '已补充' :
        mode === 'check' ? '已核对回执' : '电脑已受理') : status === 'unknown' ?
        '发送结果待确认，请查看会话记录' : '请核对待发消息');
    } finally {
      if (session === this.transferDraft) {
        this.checkingOwner = null; this.checkingPreview = ''; this.submitStatus = ''; this.openingDraft = false; this.update();
      }
    }
  }
  @Builder
  private projectPicker() {
    if (this.choosingReference && this.referenceReader && this.transferDraft) {
      ProjectPanel({ choosing: true, reader: this.referenceReader, proof: this.transferDraft.projectProof(),
        registerBack: (back: () => void) => { this.referenceBack = back; },
        close: () => this.hideReferences(), reject: this.reject,
        expired: () => { this.hideReferences(); this.toast('项目或登录身份已变化，请重新核对'); },
        choose: (path, directory) => { this.addReference(path, directory); } })
        .enabled(!this.openingDraft)
    }
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      if (!this.editingDraft && !this.sideEditor && !this.previewOwner && (!this.ready || this.openingDraft || this.paused)) {
        Row({ space: PageMetrics.pair }) {
          Text(this.previewNote || (this.connecting ? '正在连接电脑端会话…' : this.ready ? '正在准备输入框…' :
            this.connectAvailable ? '已载入历史，尚未连接原会话' : '正在核对发送权限'))
            .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).layoutWeight(1)
          if (this.paused && this.resumeAction) {
            ActionButton({ label: this.resumeAction, quiet: true, secondary: true, action: this.resumeTap })
          } else if (!this.paused && !this.connecting && !this.ready) {
            ActionButton({ label: this.connectAvailable ? '连接原会话' : '重新核对', quiet: true, secondary: true,
              action: this.recover })
          }
        }.width('100%').constraintSize({ minHeight: this.side ? PageMetrics.touch : PageMetrics.composerRest })
          .padding({ left: PageMetrics.group, right: PageMetrics.pair })
          .backgroundColor($r('app.color.composer')).borderRadius(PageMetrics.inset)
          .borderWidth(1).borderColor($r('app.color.separator'))
      } else if (this.error) {
        Row({ space: PageMetrics.pair }) {
          Text(this.error).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).layoutWeight(1)
          if (this.canManage) {
            ActionButton({ label: '消息管理', quiet: true, secondary: true, action: this.manage })
          }
          ActionButton({ label: '重试', quiet: true, secondary: true,
            action: () => { this.error = ''; this.update(); } })
        }.width('100%')
      }
      if (this.submitStatus) {
        Text(this.submitStatus).width('100%').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.ink'))
          .accessibilityText(this.submitStatus)
      }
      if (this.pendingPreview || (this.ready && this.checkingPreview)) {
        Text((this.side ? (this.pendingPreview ? '侧聊发送中，等待电脑确认 · ' : '正在核对侧聊发送条件 · ') : '') +
          (this.pendingPreview || this.checkingPreview)).width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor($r('app.color.ink')).fontSize(TypeScale.note).padding(PageMetrics.control)
          .backgroundColor($r('app.color.composer')).borderRadius(PageMetrics.inset)
      }
      if (this.pendingPreview || (this.following && !this.openingDraft && !this.checkingPreview)) {
        if (!this.pendingPreview) {
          Text('下一条尚未合并，请先核对原稿。可在这里复制文字。')
            .fontSize(TypeScale.note).fontColor($r('app.color.ink'))
        }
        TextArea({ text: this.following, placeholder: '撰写下一条' }).width('100%').maxLength(100000)
          .constraintSize({ minHeight: PageMetrics.touch, maxHeight: PageMetrics.editorLimit })
          .fontSize(TypeScale.body).fontColor($r('app.color.ink')).backgroundColor($r('app.color.composer'))
          .accessibilityText('撰写下一条，等待确认期间不会发送').enterKeyType(EnterKeyType.NEW_LINE)
          .onChange((text: string) => {
            const live = this.current();
            if (this.active && this.followingOwner && live && sameWriter(this.followingOwner, live)) { this.following = text; }
          })
      }
      if (this.fileProgress) {
          LoadingProgress().width(18).height(18).color($r('app.color.accent')).accessibilityLevel('no')
            .transition(Motion.enter(Motion.selection))
        Text(this.fileProgress).width('100%').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      }
      if (this.editingDraft || this.previewOwner) {
        Scroll() {
          DraftPanel({ paused: this.paused || !this.ready || !this.editingDraft,
            registerPreview: adopt => { this.adoptPreview = adopt; }, resumeAction: this.resumeAction || (this.paused ? '核对' : '重试'),
            resumeTap: () => { if (this.resumeAction) { this.resumeTap(); } else if (!this.paused) { this.recover(); } },
            pendingReview: this.pendingReview, reviewReturned: this.reviewReturned, model: this.editingDraft, inline: true, prefilled: this.prefilled, writing: this.writing, newChat: this.newChat,
            canManage: this.canManage, canStop: this.canStop, manage: this.manage, stop: this.stop,
            measureSend: (model, visible) => { this.measureEditor(model, visible); },
            uploadSketch: data => this.draftUpload('', data),
            chooseProject: () => { this.chooseReference(); }, upload: (id: string) => { this.draftUpload(id); },
            registerFiles: (changed) => { this.filesChanged = changed; },
            registerBack: (back) => { this.back = back; },
            applyPermission: (catalog, preset, confirmed) => { this.changePermission(catalog, preset, confirmed); },
            applyModel: (catalog, model, effort) => { this.changeEditorModel(catalog, model, effort); },
            composerAction: (version, action, objective) => this.composerAction(version, action, objective),
            submit: (mode: string) => { this.submitEditor(mode); },
            register: (_save, quote, flush) => { this.quote = quote; this.flushEditor = flush; } })
        }.width('100%').constraintSize({ maxHeight: '48%' }).enabled(!!this.previewOwner || !this.openingDraft)
          .visibility(this.pendingPreview || this.checkingPreview ? Visibility.None : Visibility.Visible)
      } else if (this.sideEditor) {
        SideComposer({ paused: this.paused || !this.ready, resumeAction: this.resumeAction || (this.paused ? '核对' : '重试'),
            resumeTap: () => { if (this.resumeAction) { this.resumeTap(); } else if (!this.paused) { this.recover(); } },
            pendingReview: this.pendingReview, reviewReturned: this.reviewReturned, model: this.sideEditor, acceptPng: this.acceptPng, visible: this.workspaceCurrent, writing: this.writing,
          canManage: this.canManage, canStop: this.canStop, manage: this.manage, stop: this.stop,
          done: (message: string) => this.completed(message), refresh: this.refresh,
          preparing: (model, mode) => {
            if (model === this.sideEditor) { this.checkInput(model, mode); }
          },
          claimed: (model, preview, count) => {
            const proof = this.current();
            if (this.sideEditor === model && proof && model.refresh(proof)) { this.showPending(proof, preview, count); }
          },
          registerInput: (update, quote, back) => { this.filesChanged = update; this.quote = quote; this.back = back; } }).enabled(!this.openingDraft)
          .visibility(this.pendingPreview || this.checkingPreview ? Visibility.None : Visibility.Visible)
      }
    }.width('100%').constraintSize({ maxHeight: '48%' })
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
      .bindContentCover(this.choosingReference, this.projectPicker(), {
        enableSafeArea: true, backgroundColor: $r('app.color.paper'), transition: Motion.enter(Motion.cover, 0, 18),
        onDisappear: () => { if (this.choosingReference) { this.hideReferences(); } }
      })
  }
}
