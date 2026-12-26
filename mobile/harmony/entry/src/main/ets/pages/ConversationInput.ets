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
import { ComposerSheetTitle } from './ComposerControls';
import { PageMetrics, TypeScale } from './TypeScale';

// Lives in the reader, including while the keyboard is closed. Session changes
// invalidate outstanding callbacks before another editor can be displayed.
@Component
export struct ConversationInput {
  side: boolean = false;
  reader: () => OnlineReader | null = () => null;
  @State previewOwner: string = '';
  @Prop previewNote: string = '';
  private adoptPreview: (model: NativeDraft, take: (text: string) => boolean, sameOwner: boolean) => void = () => {};
  metrics: ReadingMetrics | null = null;
  current: () => ReaderSnapshot | null = () => null;
  workspaceCurrent: () => boolean = () => false;
  openComposer: (proof: ReaderSnapshot) => Promise<DraftTransfer | null> = async () => null;
  openSide: (proof: ReaderSnapshot) => Promise<SideTransfer | null> = async () => null;
  registerInstall: (flush: () => Promise<boolean>) => void = () => {};
  registerProjectReference: (use: (proof: ReaderSnapshot, path: string, directory: boolean,
    active: () => boolean) => Promise<boolean>) => void = () => {};
  register: (update: () => void, quote: (text: string, key: string) => boolean, back: () => boolean) => void = () => {};
  writing: (active: boolean) => void = () => {};
  manage: (section?: string) => void = () => {};
  registerOutbox: (open: () => boolean) => void = () => {};
  stop: () => void = () => {};
  refresh: () => void = () => {};
  reject: () => void = () => {};
  @Prop @Watch('resumeChanged') paused: boolean = false;
  private resumeChanged(): void { if (!this.paused && this.active) { this.update(); } }
  @Prop resumeAction: string = '';
  @Prop pendingReview: boolean = false;
  @Prop sideQuestions: boolean = false;
  @Prop sideApprovals: boolean = false;
  sideAction: (action: string) => void = () => {};
  returnMain: () => void = () => {};
  @State receiptSheet: boolean = false;
  private receiptOwner: ReaderSnapshot | null = null;
  private showReceipt(): void {
    const live = this.current();
    if (!this.side || !this.canManage || !this.active || !this.workspaceCurrent() || this.paused ||
        !live?.sideParent || !live.sideEditable || !live.queueVersion || live.denied) { return; }
    this.receiptOwner = live; this.receiptSheet = true;
  }
  private resolveReceipt(review: boolean): void {
    const owner = this.receiptOwner, live = this.current();
    this.receiptOwner = null; this.receiptSheet = false;
    if (!owner || !live || !this.active || !this.side || !this.workspaceCurrent() || this.paused ||
        !sameWriter(owner, live) || !live.sideParent || live.denied) { return; }
    if (!review) { this.returnMain(); return; }
    if (this.canManage && live.sideEditable && live.queueVersion && owner.queueVersion === live.queueVersion) {
      this.manage('review');
    } else { this.toast('侧聊已变化，请重新核对'); }
  }
  reviewReturned: () => void = () => {};
  resumeTap: () => void = () => {};
  @Prop ready: boolean = false;
  @Prop connecting: boolean = false;
  @Prop connectAvailable: boolean = false;
  recover: () => void = () => {};
  @Prop shortViewport: boolean = false;
  @Prop canManage: boolean = false;
  @Prop canStop: boolean = false;
  private generation: number = 0;
  private active: boolean = false;
  private transferDraft: DraftTransfer | null = null;
  private editorAttempt: string = '';
  private filesChanged: (dirty: boolean) => void = () => {};
  private flushEditor: () => Promise<boolean> = async () => true;
  private quote: (text: string, key: string) => boolean = () => false;
  private back: () => boolean = () => false;
  @State editingDraft: NativeDraft | null = null;
  @State sideEditor: SideTransfer | null = null;
  @State openingDraft: boolean = false;
  @State choosingReference: boolean = false;
  @State fileProgress: string = '';
  @State submitStatus: string = '';
  @State desktopReview: string = '';
  private recheckDesktop(): void {
    const model = this.editingDraft, proof = this.current();
    if (!this.desktopReview || !this.active || this.side || this.paused || this.openingDraft || !model ||
        !this.transferDraft || !this.workspaceCurrent() || !proof || proof.denied) { return; }
    // A status read must neither re-activate the desktop nor send the input.
    this.refresh();
    if (model === this.editingDraft && model.desktopConflict) { this.toast('请先复制当前输入，再打开原对话核对草稿。'); }
  }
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
  @State followingOpen: boolean = false;
  @State followingRoom: boolean = true;
  private followingStart: number = -1;
  private followingEnd: number = -1;
  private adoptFollowing: (take: () => boolean) => boolean = () => false;
  private followingOwner: ReaderSnapshot | null = null;
  private prefilled: boolean = false;
  private showPending(proof: ReaderSnapshot | null, preview: string, count: number): void {
    const live = this.current();
    if (!this.active || !proof || !live || !this.workspaceCurrent() || !sameWriter(proof, live)) { return; }
    if (this.followingOwner && !sameWriter(this.followingOwner, live)) {
      this.following = ''; this.followingStart = -1; this.followingEnd = -1;
    }
    this.followingOpen = true;
    this.followingOwner = proof; this.checkingPreview = ''; this.checkingOwner = null;
    this.pendingPreview = preview.replace(/[\ud800-\udbff]$/, '') + (count ? ' · 附件 ' + count : '') || '正在提交';
  }
  private takeFollowing(proof: ReaderSnapshot, editor: NativeDraft | SideTransfer): boolean {
    const live = this.current();
    if (!this.followingOwner || !this.following) { return false; }
    if (!live || !sameWriter(this.followingOwner, proof) || !sameWriter(proof, live)) {
      this.followingOwner = null; this.following = ''; this.followingOpen = false; return false;
    }
    // Never overwrite an existing draft, its attachments or a conflicting edit.
    if (editor.fields.text || editor.fields.quotes.length || editor.files.length ||
        (editor instanceof NativeDraft && (editor.needsReview() ||
          editor.skillIds.length || editor.plan || editor.extras()))) { return false; }
    editor.fields.text = this.following;
    editor.fields.select(this.followingStart >= 0 ? this.followingStart : this.following.length,
      this.followingEnd >= 0 ? this.followingEnd : this.following.length);
    this.followingOwner = null; this.following = ''; this.followingOpen = false;
    this.followingStart = -1; this.followingEnd = -1;
    return true;
  }
  @State error: string = '';
  private followingActive(): boolean {
    const live = this.current();
    return this.active && !this.paused && this.ready && this.workspaceCurrent() && !!live && !live.denied &&
      !!this.followingOwner && sameWriter(this.followingOwner, live);
  }
  private startFollowing(): void {
    const live = this.current();
    if (!live || live.denied || !this.active || !this.workspaceCurrent() || !this.ready || this.paused ||
        this.openingDraft || this.checkingPreview || this.choosingReference || this.side ||
        !this.editingDraft || !this.transferDraft?.refresh(live) ||
        this.followingOwner && !sameWriter(this.followingOwner, live)) { return; }
    this.followingOwner = live; this.followingOpen = true;
  }
  private mergeAvailable(): boolean {
    const editor = this.side ? this.sideEditor : this.editingDraft;
    return !!this.following.trim() && this.followingRoom && this.followingActive() &&
      !this.openingDraft && !this.pendingPreview && !this.checkingPreview && !this.choosingReference &&
      !!editor && !editor.fields.text && !editor.fields.quotes.length && !editor.files.length &&
      (!(editor instanceof NativeDraft) || !editor.needsReview() && !editor.pending().length &&
        !editor.skillIds.length && !editor.plan && !editor.extras());
  }
  private mergeFollowing(): void {
    const live = this.current(), editor = this.side ? this.sideEditor : this.editingDraft;
    if (!live || !editor || !this.mergeAvailable()) { return; }
    if (!(this.side ? this.sideEditor?.refresh(live) : this.transferDraft?.refresh(live)) ||
        !this.adoptFollowing(() => this.mergeAvailable() && this.takeFollowing(live, editor))) {
      this.toast('当前草稿会保留，请先处理输入框内容');
    }
  }
  private async discardFollowing(): Promise<void> {
    const owner = this.followingOwner, text = this.following, ticket = this.generation;
    if (!text || !owner || !this.followingActive()) { return; }
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '丢弃下一条？', message: '当前草稿会保留。',
        buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '丢弃', color: $r('app.color.danger') }]
      });
      if (result.index !== 1 || owner !== this.followingOwner || ticket !== this.generation ||
          text !== this.following || !this.followingActive()) { return; }
      this.following = ''; this.followingOpen = false; this.followingStart = -1; this.followingEnd = -1;
      if (!this.pendingPreview) { this.followingOwner = null; }
    } catch { /* Dismissal preserves both editors. */ }
  }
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
    if (!this.side) {
      this.registerProjectReference((proof, path, directory, active) =>
        this.attachReference(proof, path, directory, active));
    }
    this.register(() => this.update(), (text, key) => {
      const proof = this.current();
      if (!this.active || this.paused || !this.ready || !this.workspaceCurrent() || this.openingDraft ||
          this.pendingPreview || this.checkingPreview || !proof || proof.denied) { return false; }
      if (this.side ? !proof.sideEditable || !this.sideEditor?.refresh(proof) :
          !proof.canCompose || !this.editingDraft || !this.transferDraft?.refresh(proof)) { return false; }
      return this.quote(text, key);
    }, () => {
      if (this.choosingReference) { this.referenceBack(); return true; }
      return this.openingDraft || this.back();
    });
    this.update();
  }
  aboutToDisappear(): void {
    this.active = false;
    if (!this.side) { this.registerProjectReference(async () => false); }
    this.register(() => {}, () => false, () => false);
    this.reset();
  }
  private toast(message: string): void {
    if (!this.active || !message) { return; }
    try { this.getUIContext().getPromptAction().showToast({ message, duration: 2200 }); }
    catch { /* The window can disappear while saving a draft. */ }
  }
  private reset(preserveFollowing: boolean = false): void {
    this.receiptSheet = false; this.receiptOwner = null;
    this.clearSettingsReview();
    this.checkingPreview = ''; this.checkingOwner = null; this.pendingPreview = ''; this.prefilled = false;
    if (!preserveFollowing || !this.following) {
      this.following = ''; this.followingOwner = null; this.followingOpen = false;
      this.followingStart = -1; this.followingEnd = -1;
    }
    this.followingRoom = true; this.adoptFollowing = () => false;
    this.previewOwner = ''; this.adoptPreview = () => {};
    this.generation++; this.hideReferences(); this.fileProgress = ''; this.submitStatus = ''; this.desktopReview = '';
    this.transferDraft?.release(); this.sideEditor?.release();
    this.transferDraft = null; this.editingDraft = null; this.sideEditor = null; this.openingDraft = false;
    this.quote = () => false; this.back = () => false; this.flushEditor = async () => true; this.filesChanged = () => {};
    if (this.active) { this.writing(false); }
  }
  private update(): void {
    const proof = this.current();
    if (this.settingsOwner && proof && !this.paused) { this.inspectSettings(proof); }
    if (this.receiptOwner && (!proof || !this.workspaceCurrent() || !sameWriter(this.receiptOwner, proof) ||
        proof.denied || this.receiptOwner.queueVersion !== proof.queueVersion)) {
      this.receiptSheet = false; this.receiptOwner = null;
    }
    if (this.checkingOwner && (!proof || !this.workspaceCurrent() || !sameWriter(this.checkingOwner, proof))) {
      this.checkingPreview = ''; this.checkingOwner = null;
    }
    if (proof && this.followingOwner && !sameWriter(this.followingOwner, proof) &&
        (proof.verifiedSession !== this.followingOwner.verifiedSession || proof.binding !== this.followingOwner.binding ||
         proof.writerScope !== this.followingOwner.writerScope || proof.directory !== this.followingOwner.directory ||
         proof.draftGateway !== this.followingOwner.draftGateway ||
         proof.draftAccount !== this.followingOwner.draftAccount || proof.parentAccount !== this.followingOwner.parentAccount ||
         proof.sideParent !== this.followingOwner.sideParent || proof.temporary !== this.followingOwner.temporary || proof.denied)) {
      this.following = ''; this.followingOwner = null; this.pendingPreview = ''; this.followingOpen = false;
      this.followingStart = -1; this.followingEnd = -1;
    }
    if (!this.active || this.openingDraft) { return; }
    if (!proof || this.paused) { this.hideReferences(); return; }
    if (this.error === '无法打开输入框') { this.error = ''; }
    if (!this.transferDraft && !this.sideEditor) {
      if (!this.error) { this.prepare(proof); }
      return;
    }
    if (this.transferDraft?.refresh(proof) || this.sideEditor?.refresh(proof)) {
      if (this.desktopReview && proof.canCompose && !this.editingDraft?.desktopConflict) { this.desktopReview = ''; }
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
          const sameOwner = !!owner && owner === this.previewOwner;
          this.adoptPreview(model, (text: string): boolean => {
            if (!text || !sameOwner) { return false; }
            this.followingOwner = proof; this.following = text; this.followingOpen = true;
            this.followingStart = -1; this.followingEnd = -1;
            return this.takeFollowing(proof, model);
          }, sameOwner);
          this.previewOwner = ''; this.adoptPreview = () => {};
        } else { this.prefilled = !!model && this.takeFollowing(proof, model); }
        this.transferDraft = session;
        this.editingDraft = model;
        this.metrics?.mark('编辑权已核对', this.editorAttempt);
      }
    } catch (error) {
      if (ticket === this.generation) {
        const message = (error as Error).message || '';
        this.error = proof.prepareDesktop && message === '草稿已变化' ? '原桌面草稿已变化，请重新核对原会话' :
          message.includes('本机待发') ? '本机待发记录无法读取，已保留原记录并暂停发送。' :
          message.includes('消息管理') ? (this.side ? '侧聊发送结果待核对' : '请在消息管理中核对上次发送结果') : '无法打开输入框';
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
  private async draftUpload(id: string, png: ArrayBuffer | null = null, imageOnly: boolean = false): Promise<boolean> {
    const session = this.transferDraft, editor = this.editingDraft;
    if (this.paused || !session || !editor?.canUpload || this.openingDraft || this.choosingReference || !this.workspaceCurrent()) { return false; }
    const current = (): boolean => this.active && !this.paused && session === this.transferDraft && editor === this.editingDraft &&
      this.workspaceCurrent() && !!session.projectProof();
    this.openingDraft = true;
    try {
      if (!await this.flushEditor() || !current()) { return false; }
      let name = '', data: ArrayBuffer | null = null;
      if (!id) {
        if (editor.files.length >= 10 || editor.remainingBytes() < 1) {
          this.toast('附件已达上限，请先移除部分附件'); return false;
        }
        while (current()) {
          const file = png ? SelectedAttachment.sketch(png) : await SelectedAttachment.pick(getContext(this) as common.UIAbilityContext,
            editor.remainingBytes(), current, () => { this.fileProgress = '正在读取文件'; }, imageOnly);
          if (!file || !current()) { return false; }
          if (file.data) { name = file.name; data = file.data; break; }
          this.fileProgress = '';
          const type = file.issue === 'type';
          const choice = await this.getUIContext().getPromptAction().showDialog({
            title: type ? '文件类型错误' : '附件超过限制',
            message: type ? '请选择 PNG、JPEG、GIF 或 WebP 图片。' :
              '单个文件需为 1 字节至 20 MiB。每条消息最多 10 个附件，合计不超过 100 MiB。',
            buttons: [{ text: '返回', color: $r('app.color.subtle') },
              { text: type ? '重新选择' : '检查附件', color: $r('app.color.accent') }] });
          if (choice.index !== 1 || !type || png || !current()) { return false; }
        }
        if (!data) { return false; }
      }
      if (!current()) { return false; }
      this.fileProgress = id ? '正在核对上传结果' : '正在上传 ' + name;
      const status = await session.uploadFile(name, data, id);
      if (!current()) { return false; }
      this.filesChanged(status === 'unsaved');
      if (status === 'checkExisting') { this.toast('此文件已有待确认的上传，请先核对原记录'); }
      if (status === 'unknown') { this.toast('附件结果待核对，请点按附件查询。不会自动重传。'); }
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
    const proof = this.transferDraft?.projectProof();
    if (!proof || !this.workspaceCurrent() || !this.choosingReference) { return; }
    if (await this.attachReference(proof, path, directory, () => this.choosingReference && this.workspaceCurrent())) {
      this.hideReferences();
    }
  }
  private async attachReference(proof: ReaderSnapshot, path: string, directory: boolean,
    active: () => boolean): Promise<boolean> {
    const session = this.transferDraft, editor = this.editingDraft, opened = session?.projectProof();
    if (!session || !editor || !opened || !sameWriter(proof, opened) || this.side || this.openingDraft ||
        !editor.canAttach || editor.needsReview() || editor.pending().length || editor.extras()) { return false; }
    const current = (): boolean => {
      const live = this.current();
      return this.active && !this.paused && this.ready && active() && !!live && sameWriter(proof, live) &&
        this.transferDraft === session && this.editingDraft === editor && !this.pendingPreview && !this.checkingPreview;
    };
    if (!current()) { return false; }
    this.openingDraft = true;
    try {
      if (!await this.flushEditor() || !current()) { return false; }
      await session.attachProject(path, directory, current);
      if (session !== this.transferDraft || editor !== this.editingDraft) { return false; }
      this.filesChanged(true);
      if (!await this.flushEditor()) { this.toast('已放入原对话，草稿尚未确认保存'); }
      return current();
    } catch (error) {
      if (session === this.transferDraft && this.choosingReference) {
        this.toast((error as Error).message === '已经添加了此附件' ? '已经添加了此附件' : '无法引用，请核对项目、文件和连接');
      }
      return false;
    } finally { if (session === this.transferDraft) { this.openingDraft = false; this.update(); } }
  }
  @State settingsReview: string = '';
  private settingsOwner: ReaderSnapshot | null = null;
  private settingsPermission: boolean = false;
  private settingsTarget: string = '';
  private settingsEffort: string = '';
  private settingsChecked: ReaderSnapshot | null = null;
  private clearSettingsReview(): void {
    this.settingsReview = ''; this.settingsOwner = null; this.settingsChecked = null;
    this.settingsTarget = ''; this.settingsEffort = ''; this.settingsPermission = false;
  }
  private inspectSettings(live: ReaderSnapshot): void {
    const owner = this.settingsOwner;
    if (!owner || !sameWriter(owner, live)) { this.clearSettingsReview(); return; }
    if (owner === live) { return; }
    const permission = this.settingsPermission, value = permission ? live.permissionMode || live.displayedPermission : live.model;
    if (!value || !permission && this.settingsEffort && !live.effort) { return; }
    const reached = this.settingsTarget === value && (permission || !this.settingsEffort || this.settingsEffort === live.effort);
    if (reached || (this.settingsChecked && this.settingsChecked !== live)) {
      this.clearSettingsReview();
      this.toast(reached ? (permission ? '已核对当前权限' : '已核对当前模型') : '当前设置与上次请求不同，请核对原会话');
    }
  }
  private recheckSettings(): void {
    const proof = this.current();
    if (this.paused || !this.active || !proof || !this.workspaceCurrent() || this.openingDraft ||
        !this.settingsOwner || !sameWriter(this.settingsOwner, proof)) { return; }
    this.settingsChecked = proof;
    this.refresh();
  }
  private async changeSetting(permission: boolean, target: string, effort: string,
    apply: (session: DraftTransfer) => Promise<string>): Promise<void> {
    const session = this.transferDraft, proof = this.current();
    if (!session || !proof || !this.active || this.openingDraft || this.paused || !this.workspaceCurrent()) { return; }
    if (this.settingsOwner) { this.recheckSettings(); return; }
    this.openingDraft = true;
    try {
      let status = 'unknown';
      try { status = await apply(session); } catch { /* Never repeat a setting change after a lost response. */ }
      if (!this.active || session !== this.transferDraft) { return; }
      const current = this.current();
      if (current && !sameWriter(proof, current)) { return; }
      if (status === 'applied') {
        this.toast(permission ? '已更新对话权限' : '已更新模型');
      } else if (status === 'blocked') {
        this.toast(permission ? '权限或会话已变化，请重新核对' : '当前无法更改模型，请重新选择');
      } else {
        this.settingsOwner = proof; this.settingsPermission = permission; this.settingsTarget = target;
        this.settingsEffort = effort; this.settingsChecked = null;
        this.settingsReview = permission ? '权限结果待核对' : '模型结果待核对';
      }
      this.refresh();
    } finally { if (session === this.transferDraft) { this.openingDraft = false; this.update(); } }
  }
  private async changePermission(catalog: PermissionCatalog, preset: string, confirmed: boolean): Promise<void> {
    await this.changeSetting(true, preset, '', (session: DraftTransfer) => session.applyPermission(catalog, preset, confirmed));
  }
  private async changeEditorModel(catalog: ModelCatalog, model: string, effort: string): Promise<void> {
    await this.changeSetting(false, model, effort, (session: DraftTransfer) => session.applyModel(catalog, model, effort));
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
    if (this.settingsOwner && mode !== 'check') { this.recheckSettings(); return; }
    const operation = GatewayHttp.begin(mode === 'check' ? 'check' : 'main');
    this.openingDraft = true;
    this.desktopReview = '';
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
      if (status === 'connection' || (status === 'blocked' && this.editingDraft?.desktopConflict)) {
        const conflict = this.editingDraft?.desktopConflict;
        this.desktopReview = conflict ? conflict + '，未发送，请核对当前输入。' : '原桌面连接未确认，消息未发送，输入已保留。';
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
  @Builder
  private nextAction(label: string, available: boolean, danger: boolean, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Text(label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
        .fontColor(danger ? $r('app.color.danger') : $r('app.color.link'))
    }.constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch })
      .backgroundColor(Color.Transparent).accessibilityText(label).enabled(available)
      .onClick(() => { if (available) { action(); } })
  }
  @Builder
  private nextDraft() {
    Scroll() {
      Column() {
        Row() {
          Text(!this.followingOpen && this.following ? '已保留下一条草稿' : '可先写下一条')
            .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).layoutWeight(1)
          this.nextAction(this.followingOpen ? '收起' : '继续撰写', true, false, () => {
            this.getUIContext().animateTo(Motion.timing(Motion.selection), () => { this.followingOpen = !this.followingOpen; });
          })
        }.width('100%')
        if (this.followingOpen) {
          TextArea({ text: this.following, placeholder: '撰写下一条' }).width('100%').maxLength(100000)
            .constraintSize({ minHeight: 60, maxHeight: PageMetrics.editorLimit })
            .fontSize(TypeScale.body).fontColor($r('app.color.ink')).backgroundColor($r('app.color.composer'))
            .accessibilityText('撰写下一条，等待确认期间不会发送').enterKeyType(EnterKeyType.NEW_LINE)
            .enabled(this.ready && !this.paused)
            .onChange((text: string) => {
              if (this.followingActive()) {
                this.following = text; this.followingStart = -1; this.followingEnd = -1;
              }
            }).onTextSelectionChange((start: number, end: number) => {
              if (this.followingActive() && start >= 0 && end >= 0 && start <= this.following.length &&
                  end <= this.following.length) { this.followingStart = start; this.followingEnd = end; }
            })
          Flex({ wrap: FlexWrap.Wrap }) {
            this.nextAction('放入空白输入框', this.mergeAvailable(), false, () => this.mergeFollowing())
            this.nextAction('丢弃下一条', !!this.following && this.followingActive(), true, () => { this.discardFollowing(); })
          }.width('100%')
        }
      }.padding({ left: PageMetrics.control, right: PageMetrics.control }).width('100%').alignItems(HorizontalAlign.Start)
    }.width('100%').constraintSize({ maxHeight: this.pendingPreview ? 208 : 168 })
      .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.inset)
  }
  @Builder
  private receiptReview() {
    Column() {
      ComposerSheetTitle({ title: '查询侧聊发送回执', close: () => { this.receiptSheet = false; this.receiptOwner = null; } })
      Scroll() {
        Column({ space: PageMetrics.control }) {
          Text(this.error ? '仍未确认送达，请稍后再查或在电脑上核对。' : '核对原侧聊的送达记录，不会重复发送。')
            .fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).width('100%')
          Flex({ wrap: FlexWrap.Wrap }) {
            ActionButton({ label: '核对上次侧聊操作', secondary: true, available: this.canManage && !this.paused,
              action: () => this.resolveReceipt(true) })
            ActionButton({ label: '返回主聊', quiet: true, action: () => this.resolveReceipt(false) })
          }.width('100%')
        }.width('100%')
      }.width('100%').layoutWeight(1).align(Alignment.TopStart)
    }.width('100%').height('100%').padding({ left: PageMetrics.group, right: PageMetrics.group })
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      if (!this.editingDraft && !this.sideEditor && !this.previewOwner && (!this.ready || this.openingDraft || this.paused)) {
        Row({ space: PageMetrics.pair }) {
          Text(this.previewNote || (this.paused ? '只读' : this.connecting ? '正在连接电脑端会话…' : this.ready ? '正在准备输入框…' :
            this.connectAvailable ? '已载入历史，尚未连接原会话' : '正在核对发送权限'))
            .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).layoutWeight(1)
          if (this.paused && this.resumeAction) {
            ActionButton({ label: this.resumeAction, quiet: true, secondary: true, action: this.resumeTap })
          } else if (!this.paused && !this.connecting && !this.ready) {
            ActionButton({ label: this.connectAvailable ? '连接原会话' : '重新核对', quiet: true, secondary: true,
              action: this.recover })
          }
        }.width('100%').constraintSize({ minHeight: this.side ? PageMetrics.touch : PageMetrics.composerRest(this.shortViewport) })
          .padding({ left: PageMetrics.group, right: PageMetrics.pair })
          .backgroundColor($r('app.color.composer')).borderRadius(PageMetrics.inset)
          .borderWidth(1).borderColor($r('app.color.separator'))
      } else if (this.error) {
        Row({ space: PageMetrics.pair }) {
          Text(this.error).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).layoutWeight(1)
          if (this.canManage) {
            if (this.side) {
              ActionButton({ label: '查询侧聊发送回执', quiet: true, secondary: true, action: () => this.showReceipt() })
            } else {
              ActionButton({ label: '消息管理', quiet: true, secondary: true, action: this.manage })
            }
          }
          ActionButton({ label: '重试', quiet: true, secondary: true,
            action: () => { this.error = ''; this.update(); } })
        }.width('100%')
      }
      if (this.desktopReview && !this.paused && !this.side && this.editingDraft) {
        Row({ space: PageMetrics.pair }) {
          Text(this.desktopReview).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.subtle')).layoutWeight(1)
          ActionButton({ label: '核对原桌面会话', quiet: true, compact: true, available: !this.openingDraft,
            action: () => this.recheckDesktop() })
        }.width('100%')
      }
      if (this.settingsReview && !this.paused && this.ready && !this.side) {
        Row({ space: PageMetrics.pair }) {
          Text(this.settingsReview).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.subtle')).layoutWeight(1)
          ActionButton({ label: '核对设置', quiet: true, secondary: true, available: !this.openingDraft,
            action: () => this.recheckSettings() })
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
      if (this.pendingPreview || (this.following || this.followingOpen) && !this.openingDraft && !this.checkingPreview) {
        this.nextDraft()
      }
      if (this.fileProgress) {
          LoadingProgress().width(18).height(18).color($r('app.color.accent')).accessibilityLevel('no')
            .transition(Motion.enter(Motion.selection))
        Text(this.fileProgress).width('100%').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      }
      if (this.editingDraft || this.previewOwner) {
        Scroll() {
          DraftPanel({ paused: this.paused || !this.ready || !this.editingDraft, settingsPending: !!this.settingsReview, shortViewport: this.shortViewport,
            registerPreview: adopt => { this.adoptPreview = adopt; }, resumeAction: this.paused ? this.resumeAction : '重试',
            beginFollowing: () => this.startFollowing(), registerFollowing: adopt => { this.adoptFollowing = adopt; },
            followingRoom: empty => { if (this.followingRoom !== empty) { this.followingRoom = empty; } },
            resumeTap: () => { if (this.resumeAction) { this.resumeTap(); } else if (!this.paused) { this.recover(); } },
            pendingReview: this.pendingReview, reviewReturned: this.reviewReturned, model: this.editingDraft, inline: true, prefilled: this.prefilled, writing: this.writing, newChat: this.newChat,
            canManage: this.canManage, canStop: this.canStop, manage: this.manage, stop: this.stop,
            measureSend: (model, visible) => { this.measureEditor(model, visible); },
            uploadSketch: data => this.draftUpload('', data),
            registerOutbox: open => this.registerOutbox(() => this.active && !this.paused && !this.openingDraft &&
              !this.choosingReference && !!this.editingDraft && this.workspaceCurrent() && open()),
            chooseProject: () => { this.chooseReference(); },
            upload: (id: string, imageOnly: boolean = false) => { this.draftUpload(id, null, imageOnly); },
            registerFiles: (changed) => { this.filesChanged = changed; },
            registerBack: (back) => { this.back = back; },
            applyPermission: (catalog, preset, confirmed) => { this.changePermission(catalog, preset, confirmed); },
            applyModel: (catalog, model, effort) => { this.changeEditorModel(catalog, model, effort); },
            composerAction: (version, action, objective) => this.composerAction(version, action, objective),
            recheckGoal: () => {
              if (this.active && !this.openingDraft && !this.paused && this.workspaceCurrent() && this.editingDraft?.unconfirmedGoal) {
                this.refresh();
              }
            },
            submit: (mode: string) => { this.submitEditor(mode); },
            register: (_save, quote, flush) => { this.quote = quote; this.flushEditor = flush; } })
        }.width('100%').constraintSize({ maxHeight: '48%' }).enabled(!!this.previewOwner || !this.openingDraft)
          .visibility(this.pendingPreview || this.checkingPreview ? Visibility.None : Visibility.Visible)
      } else if (this.sideEditor) {
        SideComposer({ paused: this.paused || !this.ready, resumeAction: this.paused ? this.resumeAction : '重试',
            registerFlush: flush => { this.flushEditor = flush; },
            questions: this.sideQuestions, approvals: this.sideApprovals, sideAction: this.sideAction,
            queryReceipt: () => this.showReceipt(),
            registerFollowing: adopt => { this.adoptFollowing = adopt; },
            followingRoom: empty => { if (this.followingRoom !== empty) { this.followingRoom = empty; } },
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
      .bindSheet(this.receiptSheet, this.receiptReview(), {
        height: 224, showClose: false, dragBar: false, backgroundColor: $r('app.color.paper'),
        onWillDismiss: (request: DismissSheetAction) => { this.receiptOwner = null; this.receiptSheet = false; request.dismiss(); }
      })
  }
}
