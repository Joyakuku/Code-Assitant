import { SurfaceMessage } from './VisualFrame';
import { ComposerSheetTitle } from './ComposerControls';
import { SideChoice } from './SideChoice';
import { Approval } from '../services/Approval';
import { ArchiveObject } from '../services/OfflineArchive';
import { SessionSubscription } from '../services/SessionSubscription';
import { SideTransfer } from '../services/SideTransfer';
import { OnlineReader, ReaderSnapshot, ReadingHint, SessionTarget, SideDirectory, SideThread } from '../services/OnlineReader';
import { ProjectBookmark, SidePosition } from '../services/ProjectTools';
import { NativeReadingPage } from './ReadingPage';
import { ActionButton, ReadingAction } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

class SideSource implements IDataSource {
  private items: SideThread[] = [];
  private listeners: DataChangeListener[] = [];
  private epoch: number = 0;
  private structure: number = 0;
  group(item: SideThread): string {
    return item.archived ? '已归档' : item.temporary ? '临时侧聊' : '已保存';
  }
  heading(index: number): string {
    if (!this.items[index]) { return ''; }
    const name = this.group(this.items[index]);
    if (index && this.group(this.items[index - 1]) === name) { return ''; }
    return name === '已保存' && !index && !this.items.some((item: SideThread) => item.archived) ? '' : name;
  }
  key(item: SideThread): string {
    // Even a visually unchanged refresh owns new close-version evidence.
    // Rebind the row action to exactly that directory instance.
    return JSON.stringify([this.structure, item.parent, item.session, item.temporary ? this.epoch : 0,
      item.archived, item.title, item.directory]);
  }
  totalCount(): number { return this.items.length; }
  getData(index: number): SideThread { return this.items[index]; }
  findSession(session: string, temporary: boolean): SideThread | undefined {
    return this.items.find((item: SideThread) => item.session === session && item.temporary === temporary && !item.archived);
  }
  temporary(): SideThread | undefined { return this.items.find((item: SideThread) => item.temporary); }
  available(temporary: boolean): SideThread[] {
    return this.items.filter((item: SideThread) => !item.archived && item.temporary === temporary);
  }
  current(thread: SideThread): SideThread | undefined {
    return this.items.find((item: SideThread) => item.matches(thread));
  }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) { this.listeners.push(listener); }
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }
  replace(items: SideThread[]): void {
    const old = this.items;
    this.epoch++;
    this.items = items.filter((item: SideThread) => item.temporary && !item.archived)
      .concat(items.filter((item: SideThread) => !item.temporary && !item.archived))
      .concat(items.filter((item: SideThread) => item.archived));
    // Headings depend on neighbours and on the presence of archived rows.
    // A structural change must also invalidate cached keys at group boundaries.
    const reset = old.length !== this.items.length || old.some((row: SideThread, i: number) =>
      row.parent !== this.items[i].parent || row.session !== this.items[i].session ||
      row.archived !== this.items[i].archived || row.temporary !== this.items[i].temporary);
    if (reset) { this.structure++; }
    this.listeners.forEach((listener: DataChangeListener) => {
      if (reset) { listener.onDataReloaded(); return; }
      for (let i = 0; i < old.length; i++) {
        const fresh = this.items[i];
        if (fresh.temporary || fresh.title !== old[i].title || fresh.directory !== old[i].directory) {
          listener.onDataChange(i);
        }
      }
    });
  }
}

@Component
export struct SidePanel {
  @Prop resumeAction: string = '';
  resumeTap: () => void = () => {};
  @Prop @Watch('presentationChanged') readingOnly: boolean = false;
  watchQueue: (proof: ReaderSnapshot, hint: (valid: boolean) => void) => () => void = () => () => {};
  journal: (proof: ReaderSnapshot, operation: string, attempt: string, previous: ArchiveObject | null,
    next: ArchiveObject | null) => Promise<string> = async () => '';
  reader: OnlineReader | null = null;
  root: ReaderSnapshot | null = null;
  bookmark: ProjectBookmark = new ProjectBookmark();
  @Prop streamFocused: boolean = false;
  @Prop @Watch('presentationChanged') presented: boolean = true;
  @Prop display: Record<string, string> = {};
  visible: () => boolean = () => false;
  close: () => void = () => {};
  returnMain: () => void = () => {};
  reject: () => void = () => {};
  editableRoot: (session: string) => boolean = () => false;
  sideTransfer: (reader: OnlineReader, proof: ReaderSnapshot) => SideTransfer | null = () => null;
  follow: (session: string, changed: ReadingHint, proof: ReaderSnapshot,
    reader: OnlineReader, unavailable: () => void, latest: () => ReaderSnapshot | null) => () => void = () => () => {};
  registerBack: (callback: () => void) => void = () => {};
  lifecycle: (proof: ReaderSnapshot, action: string, child: string, closeVersion: string,
    visible: () => boolean) => Promise<string> = async () => 'blocked';
  @State @Watch('publishAction') changing: string = '';
  @State hasTemporary: boolean = false;
  @State multipleTemporary: boolean = false;
  @State private endingSession: string = '';
  @Prop liveSideVersion: string = '';
  @State directoryVerified: boolean = false;
  private canManage(): boolean {
    return !this.readingOnly && this.directoryVerified && !!this.liveSideVersion && !!this.root && this.editableRoot(this.root.verifiedSession);
  }
  @State private options: string = '';
  @State private issue: string = '';
  @State private switching: boolean = false;
  private flushChild: () => Promise<boolean> = async () => true;
  @State private confirmedEnd: boolean = false;
  private available(): boolean {
    return this.presented && this.canManage() && !this.proof && !this.opening && !this.loading && !this.changing;
  }
  private chooseCreation(): void {
    if (!this.available() || !this.visible()) { return; }
    this.options = this.options === 'new' ? '' : 'new';
  }
  private creationChoice(temporary: boolean): void {
    if (this.proof) {
      if (this.options !== 'new' || !this.canManage() || !this.presented || !this.visible() || this.switching) { return; }
      this.options = '';
      this.navigate(temporary ? 'create-temporary' : 'create'); return;
    }
    if (this.options !== 'new' || !this.available() || !this.visible()) { return; }
    this.options = '';
    if (temporary && this.hasTemporary && !this.multipleTemporary) {
      const current = this.threads.temporary();
      if (current) { this.open(current); }
      return;
    }
    this.manage(temporary ? 'create-temporary' : 'create');
  }
  private temporaryOptions(thread: SideThread): void {
    if (!this.available() || !this.visible() || !thread.temporary || thread.archived || !thread.closeVersion ||
        this.threads.current(thread) !== thread) { return; }
    this.options = this.options === thread.session ? '' : thread.session;
  }
  private requestEnd(thread: SideThread): void {
    if (this.options !== thread.session || !this.available() || !this.visible() ||
        thread.archived || !thread.temporary || !thread.closeVersion || this.threads.current(thread) !== thread) { return; }
    this.options = '';
    this.manage('end-temporary', thread);
  }
  private async manage(action: string, thread?: SideThread): Promise<void> {
    const root = this.root, reader = this.reader, ticket = this.generation, version = this.liveSideVersion;
    const ending = action === 'end-temporary', temporary = action === 'create-temporary';
    const current = (): boolean => version === this.liveSideVersion && ticket === this.generation && this.presented && this.visible() && !this.opening && !this.loading &&
      this.reader === reader && !this.proof && this.root === root && !!root && this.editableRoot(root.verifiedSession);
    if (!root || !reader || !version || this.changing || !this.canManage() || !current() ||
        (!ending && !temporary && action !== 'create') || (temporary && this.hasTemporary && !this.multipleTemporary) ||
        (ending && (!thread?.temporary || !thread.closeVersion || this.threads.current(thread) !== thread))) { return; }
    this.endingSession = ending ? thread?.session || '' : '';
    this.options = ''; this.confirmedEnd = false; this.changing = action; this.error = '';
    let outcome = 'blocked';
    try {
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: ending ? '结束临时侧聊？' : temporary ? '新建临时侧聊？' : '新建普通侧聊？',
        message: (ending ? thread?.title || '临时侧聊' : root.page?.title || '主聊') + '\n' + (ending ?
          '将清除这条临时侧聊的记录、附件和草稿。主聊不受影响。' :
          temporary ? '沿用主聊的工作目录和模型。结束或网关重启后，临时记录会被清除。' :
          '沿用主聊的工作目录和模型。记录与电脑端共享，可在同一主聊的「摘要」中查看。'),
        buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: ending ? '结束并清除' : '新建',
          color: ending ? $r('app.color.danger') : $r('app.color.accent') }] });
      if (choice.index !== 1 || !current()) { return; }
      const fresh = await reader.recent(root.verifiedSession, root.listOffset);
      if (!current()) { return; }
      if (!fresh?.sideChats || !fresh.canCompose || fresh.denied || fresh.sideVersion !== version ||
          fresh.writerScope !== root.writerScope || fresh.verifiedSession !== root.verifiedSession || fresh.draftGateway !== root.draftGateway ||
          fresh.draftAccount !== root.draftAccount || fresh.directory !== root.directory) {
        this.error = '主聊设置或连接已变化，请重新打开主聊。'; return;
      }
      if (temporary || ending) {
        const list = await reader.sideDirectory(fresh);
        if (!current()) { return; }
        const found = list?.items.find((item: SideThread) => item.temporary && (!ending || item.session === thread?.session));
        if (!list || list.message || list.denied || (ending ? !found || !thread ||
            !thread.matches(found) || thread.closeVersion !== found.closeVersion : !!found && !list.multipleTemporary)) {
          this.error = '临时侧聊已变化，请刷新列表。'; return;
        }
      }
      outcome = await this.lifecycle(fresh, action, thread ? new SessionTarget(thread.session).id : '',
        thread?.closeVersion || '', current);
    } catch { return; }
    finally { if (ticket === this.generation) { this.changing = ''; this.endingSession = ''; this.refreshDirectory(); } }
    if (ticket !== this.generation) { return; }
    if (outcome === 'blocked') { this.error = '未执行，请核对连接和待确认消息。'; return; }
    await this.list();
    if (this.proof || this.error || this.root !== root || this.generation !== ticket + 1) { return; }
    if (outcome === 'unknown') { this.error = '结果待确认，请核对侧聊列表。未自动重试。'; return; }
    if (ending) {
      this.confirmedEnd = outcome === 'closed' && !!thread && !this.threads.findSession(thread.session, true);
      this.error = this.confirmedEnd ? '临时侧聊已结束。' : '请刷新并核对临时侧聊。';
      return;
    }
    const created = this.threads.findSession(outcome, temporary);
    if (created && this.visible()) { await this.open(created); }
    else if (!created) { this.error = '已收到创建回执，列表尚未同步，请稍后刷新。'; }
  }
  private controlling: boolean = false;
  private async control(proof: ReaderSnapshot, card: Approval | null = null, reply: ArchiveObject | null = null): Promise<string> {
    const child = this.child, ticket = this.generation;
    const visible = (): boolean => ticket === this.generation && this.visible() && child === this.child &&
      this.editableRoot(proof.sideParent) &&
      this.root?.verifiedSession === proof.sideParent && this.proof?.verifiedSession === proof.verifiedSession &&
      this.proof.writerScope === proof.writerScope && this.proof.draftAccount === proof.draftAccount && this.proof.temporary === proof.temporary;
    if (this.controlling || !child || !visible()) { return 'blocked'; }
    this.controlling = true;
    let sender: SideTransfer | null = null;
    try {
      sender = this.sideTransfer(child, proof);
      if (!sender) { return 'blocked'; }
      return await sender.control(visible, card, reply);
    } catch { return 'blocked'; }
    finally { this.controlling = false; sender?.release(); }
  }
  private async openSide(proof: ReaderSnapshot): Promise<SideTransfer | null> {
    const child = this.child, ticket = this.generation;
    if (!child || !this.proof || proof.verifiedSession !== this.proof.verifiedSession ||
        proof.sideParent !== this.root?.verifiedSession || !proof.sideEditable ||
        proof.writerScope !== this.proof.writerScope || proof.temporary !== this.proof.temporary || proof.draftAccount !== this.proof.draftAccount) { return null; }
    const editor = this.sideTransfer(child, proof);
    if (!editor) { return null; }
    await editor.open('', '', true);
    if (ticket === this.generation && child === this.child) { return editor; }
    await editor.release(); return null;
  }
  private childBack: () => void = () => {};
  private manageChild(): boolean {
    const proof = this.proof;
    return !!proof && !this.switching && this.canManage() && (!proof.temporary ||
      !!this.threads.findSession(proof.verifiedSession, true)?.closeVersion);
  }
  private async navigate(action: string): Promise<void> {
    const proof = this.proof, child = this.child, root = this.root, reader = this.reader, ticket = this.generation;
    const current = (): boolean => ticket === this.generation && this.presented && this.visible() &&
      this.proof === proof && this.child === child && this.root === root && this.reader === reader;
    const create = action === 'create' || action === 'create-temporary';
    if (!proof || !child || !root || !reader || !current() || this.switching || this.changing || this.loading ||
        this.opening || this.controlling || (action !== 'list' && this.readingOnly)) { return; }
    if (action === 'new') {
      if (this.manageChild() && !proof.temporary) { this.options = 'new'; }
      return;
    }
    if (action !== 'list' && action !== 'temporary' && action !== 'saved' && action !== 'end' && !create) { return; }
    if ((action === 'end' || create) && !this.manageChild()) { return; }
    const prior = this.threads.findSession(proof.verifiedSession, proof.temporary);
    const hadTemporary = this.hasTemporary;
    if (action === 'end' && (!proof.temporary || !prior?.closeVersion)) { return; }
    this.switching = true;
    try {
      if (!await this.flushChild().catch(() => false)) {
        if (current()) {
          try { this.getUIContext().getPromptAction().showToast({ message: '请先处理侧聊中的草稿或待确认操作' }); }
          catch { /* Keep the current editor even if its window is hidden. */ }
        }
        return;
      }
      if (!current() || this.controlling || this.readingOnly && action !== 'list') { return; }
      this.leave('', false);
      const directoryTicket = this.generation + 1;
      await this.list();
      if (action === 'list' || !this.visible() || !this.presented || this.readingOnly || !this.directoryVerified ||
          this.generation !== directoryTicket || this.reader !== reader || this.root !== root || this.proof || this.error) { return; }
      if (action === 'end' && prior) {
        const fresh = this.threads.current(prior);
        if (!fresh || fresh.closeVersion !== prior.closeVersion) {
          this.error = '临时侧聊已变化，请刷新列表。'; return;
        }
        await this.manage('end-temporary', fresh); return;
      }
      if (create) {
        if (this.available()) { this.options = 'new'; this.creationChoice(action === 'create-temporary'); }
        return;
      }
      const matches = this.threads.available(action === 'temporary');
      if (matches.length === 1) { await this.open(matches[0]); }
      else if (!matches.length && action === 'temporary' && hadTemporary) {
        this.error = '原临时侧聊已失效，未重新创建。'; this.issue = 'expired';
      }
      else if (!matches.length && this.available()) { this.chooseCreation(); }
    } finally { this.switching = false; }
  }
  private child: OnlineReader | null = null;
  private generation: number = 0;
  @State @Watch('publishAction') proof: ReaderSnapshot | null = null;
  private threads: SideSource = new SideSource();
  @State @Watch('publishAction') loading: boolean = false;
  @State @Watch('publishAction') opening: string = '';
  @State error: string = '';
  directoryAction: (mode: string, command: () => void) => void = () => {};
  private attached: boolean = false;
  private directoryStream: SessionSubscription | null = null;
  private refreshReader: OnlineReader | null = null;
  private refreshPending: boolean = false;
  private directoryVisible(): boolean {
    return this.attached && this.presented && !this.readingOnly && this.visible() && !this.proof && !this.opening;
  }
  private stopDirectory(): void {
    this.directoryStream?.cancel(); this.directoryStream = null;
    this.refreshReader?.cancel(); this.refreshReader = null; this.refreshPending = false;
  }
  private presentationChanged(): void {
    if (!this.presented || this.readingOnly) {
      this.issue = ''; this.options = '';
      this.stopDirectory();
      if (this.readingOnly && !this.proof) {
        this.options = ''; this.directoryVerified = false;
        if (this.loading || this.opening) {
          this.generation++; this.reader?.cancel(); this.child?.cancel(); this.child = null;
          this.loading = false; this.opening = '';
        }
      }
      return;
    }
    if (!this.directoryVisible()) { return; }
    if (this.loading || this.changing) { this.refreshPending = true; return; }
    this.list();
  }
  private watchDirectory(): void {
    const root = this.root, reader = this.reader;
    if (!root || !reader || !this.directoryVisible() || !reader.allowsStream(root) || this.directoryStream) { return; }
    const active = (): boolean => this.directoryVisible() && this.root === root && this.reader === reader &&
      this.directoryStream === stream;
    const stream: SessionSubscription = new SessionSubscription(reader, root, active, (valid: boolean) => {
      if (!active() || !valid) { return; }
      // The first frame also closes the gap between the read and subscription.
      this.refreshPending = true; this.refreshDirectory();
    }, (denied: boolean, rejected: boolean) => {
      if (!active()) { return; }
      this.stopDirectory();
      if (rejected) { this.reject(); }
      else if (denied) { this.directoryVerified = false; this.threads.replace([]); this.error = '请重新核对主聊连接'; }
    }, () => {}, () => {}, true);
    this.directoryStream = stream;
    stream.start();
  }
  private showDirectory(result: SideDirectory): void {
    this.threads.replace(result.items);
    this.hasTemporary = !!this.threads.temporary();
    this.multipleTemporary = result.multipleTemporary;
    this.directoryVerified = !result.message;
  }
  private async refreshDirectory(): Promise<void> {
    if (!this.refreshPending || !this.directoryVisible() || this.loading || this.changing ||
        this.refreshReader || !this.reader || !this.root) { return; }
    this.refreshPending = false;
    const reader = this.reader.projectReader(), ticket = this.generation;
    this.refreshReader = reader;
    try {
      const result = await reader.sideDirectory(this.root);
      if (this.refreshReader !== reader || !this.directoryVisible() || ticket !== this.generation) { return; }
      if (this.changing) { this.refreshPending = true; return; }
      if (result?.identityRejected) { this.stopDirectory(); this.reject(); return; }
      if (result?.denied) {
        this.stopDirectory(); this.threads.replace([]); this.directoryVerified = false;
        this.error = '无法核对主聊，请返回会话列表重新打开'; return;
      }
      if (!result || result.message) { this.interruptedDirectory(); return; }
      if (this.error === '侧聊列表未更新，请刷新后重试') { this.error = ''; }
      if (this.issue === 'interrupted') { this.issue = ''; }
      if (this.options !== 'new') { this.options = ''; }
      this.showDirectory(result); this.watchDirectory();
    } catch {
      if (this.refreshReader === reader && ticket === this.generation) { this.interruptedDirectory(); }
    } finally {
      if (this.refreshReader === reader) { this.refreshReader = null; this.refreshDirectory(); }
    }
  }
  private publishAction(): void {
    if (!this.attached) { return; }
    const opening = this.opening, ticket = this.generation;
    const mode = this.proof || this.changing ? '' : this.loading ? 'loading' : opening ? 'cancel' : 'refresh';
    this.directoryAction(mode, () => {
      if (!this.attached || !this.visible() || ticket !== this.generation || this.proof || this.changing ||
          this.loading || opening !== this.opening) { return; }
      if (mode === 'cancel') { this.leave(''); } else if (mode === 'refresh') { this.list(); }
    });
  }
  aboutToAppear(): void {
    this.attached = true;
    this.registerBack(() => this.back());
    if (this.presented) { this.list(true); }
  }
  aboutToDisappear(): void {
    this.stopDirectory(); this.attached = false; this.directoryAction('', () => {});
    this.generation++; this.reader?.cancel(); this.child?.cancel(); this.child = null;
    this.registerBack(() => {});
  }
  private back(): void {
    if (this.issue || this.options === 'new') { this.issue = ''; this.options = ''; return; }
    if (this.proof) { this.childBack(); return; }
    if (this.opening) { this.leave(''); return; }
    if (this.options) { this.options = ''; return; }
    this.close();
  }
  private leave(reason: string, refresh: boolean = true): void {
    this.generation++; this.child?.cancel(); this.child = null; this.childBack = () => {};
    this.flushChild = async () => true; this.issue = '';
    this.bookmark.side = new SidePosition();
    this.options = ''; this.confirmedEnd = false;
    this.proof = null; this.opening = ''; this.error = reason;
    if (reason) { this.directoryVerified = false; this.hasTemporary = false; this.threads.replace([]); }
    else if (refresh) { this.list(); }
  }
  private interruptedDirectory(): void {
    const first = this.error !== '侧聊列表未更新，请刷新后重试';
    this.directoryVerified = false; this.options = '';
    this.error = '侧聊列表未更新，请刷新后重试';
    if (first && this.directoryVisible()) { this.issue = 'interrupted'; }
  }
  private async list(resume: boolean = false): Promise<void> {
    if (this.readingOnly || !this.reader || !this.root || this.loading || this.changing || this.opening || this.proof) { return; }
    const ticket = ++this.generation;
    this.refreshReader?.cancel(); this.refreshReader = null; this.refreshPending = false;
    this.options = ''; this.confirmedEnd = false; this.loading = true; this.error = ''; this.directoryVerified = false;
    this.issue = '';
    try {
      const result = await this.reader.sideDirectory(this.root);
      if (ticket !== this.generation) { return; }
      if (result?.identityRejected) { this.threads.replace([]); this.stopDirectory(); this.reject(); return; }
      if (!result || result.denied) {
        this.threads.replace([]); this.stopDirectory(); this.error = '无法核对主聊，请返回会话列表重新打开'; return;
      }
      if (result.message) { this.interruptedDirectory(); return; }
      this.showDirectory(result); this.error = result.message;
      const position = this.bookmark.side;
      if (resume && position.session && !result.message) {
        const thread = result.items.find((item: SideThread) => !item.archived && item.session === position.session &&
          item.temporary === position.temporary && item.directory === position.directory);
        if (thread) {
          this.loading = false;
          await this.open(thread, true);
        } else {
          this.bookmark.side = new SidePosition();
          this.error = position.temporary ? '原临时侧聊已失效，未重新创建。' : '原侧聊已变化，请重新选择。';
          if (position.temporary && this.presented) { this.issue = 'expired'; }
        }
      }
      if (!result.message && ticket === this.generation) { this.watchDirectory(); }
    } catch {
      if (ticket === this.generation) { this.interruptedDirectory(); }
    } finally { if (ticket === this.generation) { this.loading = false; this.refreshDirectory(); } }
  }
  private async open(selected: SideThread, resume: boolean = false): Promise<void> {
    const thread = this.threads.current(selected);
    if (this.readingOnly || !this.directoryVerified || !this.visible() || !this.reader || !this.root || this.proof || this.opening || this.changing || this.loading ||
        !thread || thread.archived) { return; }
    const ticket = ++this.generation;
    this.stopDirectory();
    this.options = ''; this.confirmedEnd = false; this.opening = thread.session; this.error = '';
    try {
      const child = this.reader.sideReader(this.root, thread);
      this.child = child;
      const result = await child.recent(thread.session, this.root.listOffset);
      if (ticket !== this.generation || child !== this.child) { return; }
      if (result?.identityRejected) { this.reject(); return; }
      if (result?.denied) { this.expire(thread.temporary); return; }
      if (!result?.page || result.sideParent !== this.root.verifiedSession || result.verifiedSession !== thread.session ||
          result.temporary !== thread.temporary) {
        this.error = result?.message || '暂时无法读取此侧聊'; return;
      }
      const previous = this.bookmark.side;
      if (resume && (previous.account !== result.draftAccount || previous.writerScope !== result.writerScope)) {
        this.bookmark.side = new SidePosition(); this.error = '侧聊账号已变化，请重新选择。'; return;
      }
      if (!resume) {
        const position = new SidePosition();
        position.session = thread.session; position.temporary = thread.temporary;
        position.directory = thread.directory; position.account = result.draftAccount; position.writerScope = result.writerScope;
        this.bookmark.side = position;
      }
      this.proof = result;
      if (!resume && result.sideEditable === false && this.presented && this.visible()) { this.issue = 'readonly'; }
    } catch {
      if (ticket === this.generation) { this.error = '无法打开侧聊，请重新核对目录'; }
    } finally {
      if (ticket === this.generation) {
        this.opening = '';
        if (!this.proof) { this.child?.cancel(); this.child = null; this.watchDirectory(); }
      }
    }
  }
  private listen(session: string, changed: ReadingHint, proof: ReaderSnapshot,
    latest: () => ReaderSnapshot | null): () => void {
    const child = this.child;
    if (!child || this.proof !== proof || proof.sideParent !== this.root?.verifiedSession ||
        proof.verifiedSession !== session) { changed(false); return () => {}; }
    return this.follow(session, changed, proof, child, () => {
      if (this.child === child && this.proof === proof) { this.expire(proof.temporary); }
    }, () => this.attached && this.presented && this.visible() && this.proof === proof && this.child === child ? latest() : null);
  }
  private expire(temporary: boolean): void {
    this.leave(temporary ? '临时侧聊已结束或无法核对，未重新创建。' : '侧聊已变化，请刷新列表重新核对。');
    if (this.presented && this.visible()) { this.issue = 'expired'; }
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      if (this.proof && this.child) {
        NativeReadingPage({ readingOnly: this.readingOnly, resumeAction: this.resumeAction, resumeTap: this.resumeTap, streamFocused: this.streamFocused, watchQueue: this.watchQueue, journal: this.journal, presented: this.presented, editable: this.editableRoot, stopTask: (proof: ReaderSnapshot) => this.control(proof),
          respond: (proof, card, reply) => this.control(proof, card, reply), openSide: (proof) => this.openSide(proof),
          initialProof: this.proof, online: this.child, side: true,
          follow: (session, changed, proof, _attempt, latest) => this.listen(session, changed, proof, latest), sidePosition: this.bookmark.side,
          display: this.display,
          registerBack: (back: () => void) => { this.childBack = back; },
          registerInstall: flush => { this.flushChild = flush; }, returnMain: this.returnMain,
          sideManaged: this.manageChild(), sideNavigate: action => { this.navigate(action); },
          openSessions: () => { this.navigate('list'); }, close: () => { this.navigate('list'); }, reject: this.reject,
          unavailable: () => this.expire(!!this.proof?.temporary) })
          .layoutWeight(1).width('100%')
      } else {
        List() {
          if (this.root?.page?.title) {
            ListItem() {
              Text('主聊 · ' + this.root?.page?.title).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                .fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.subtle')).maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis }).padding(PageMetrics.control)
            }
          }
          if (this.error) {
            ListItem() {
              SurfaceMessage({ message: this.error, error: !this.confirmedEnd }).padding(PageMetrics.control)
            }
          }
          if (!this.loading && !this.error && !this.threads.totalCount() && !this.options && !this.changing) {
            ListItem() {
              Column({ space: PageMetrics.small }) {
                Text('还没有侧聊').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
                  .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
                Text(this.canManage() ? '侧聊沿用主聊的工作目录和模型，消息各自独立。' : '当前主聊仅可阅读。')
                  .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                  .wordBreak(WordBreak.BREAK_ALL)
              }.width('100%').alignItems(HorizontalAlign.Start)
                .padding({ top: PageMetrics.inset, left: PageMetrics.control, right: PageMetrics.control })
            }
          }
          LazyForEach(this.threads, (thread: SideThread, index: number) => {
            ListItem() {
              Column() {
                if (this.threads.heading(index)) {
                  Text(this.threads.heading(index)).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                    .fontColor($r('app.color.subtle')).fontWeight(TypeScale.bodyWeight).width('100%')
                    .padding({ left: PageMetrics.control, right: PageMetrics.control, top: PageMetrics.control, bottom: PageMetrics.small })
                }
                Row() {
                  SideChoice({ singleLine: true, title: thread.title.replace(/\s+/g, ' ').trim(), icon: $r('sys.symbol.ellipsis_bubble'),
                    detail: this.opening === thread.session ? '正在核对侧聊' : thread.archived ? '已归档' :
                      thread.temporary ? '结束或网关重启后清除记录' : '已保存',
                    available: !this.readingOnly && this.directoryVerified && !thread.archived && !this.loading &&
                      !this.opening && !this.changing && !this.switching,
                    action: () => { this.open(thread); } }).layoutWeight(1)
                  if (this.canManage() && thread.temporary && !thread.archived && thread.closeVersion) {
                    ReadingAction({ label: this.options === thread.session ? '收起临时侧聊操作' : '临时侧聊操作',
                      icon: this.options === thread.session ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'), available: this.available(),
                      action: () => this.temporaryOptions(thread) })
                  }
                }.width('100%')
                if (this.canManage() && thread.temporary && !thread.archived && thread.closeVersion &&
                    (this.options === thread.session || this.endingSession === thread.session)) {
                  ActionButton({ label: this.changing === 'end-temporary' ? '正在结束' : '结束临时侧聊',
                    danger: true, quiet: true, available: this.available(), action: () => this.requestEnd(thread) })
                }
              }.width('100%').alignItems(HorizontalAlign.Start)
            }
          }, (thread: SideThread) => this.threads.key(thread))
          if (this.canManage()) {
            ListItem() {
              SideChoice({ title: this.changing === 'create' ? '正在新建侧聊' : this.changing === 'create-temporary' ?
                '正在新建临时侧聊' : '新建侧聊', icon: $r('sys.symbol.plus'), available: this.available() && !this.switching,
                action: () => this.chooseCreation() })
            }
          }
        }.width('100%').layoutWeight(1)
      }
    }.width('100%').height('100%').alignItems(HorizontalAlign.Start)
      .bindSheet(this.options === 'new' || !!this.issue, this.sideSheet(), {
        height: this.issue ? 224 : 240, showClose: false, dragBar: false, backgroundColor: $r('app.color.paper'),
        onWillDismiss: (request: DismissSheetAction) => { this.options = ''; this.issue = ''; request.dismiss(); }
      })
  }
  @Builder
  private sideSheet() {
    Column() {
      ComposerSheetTitle({ title: this.issue === 'readonly' ? '侧聊只读' : this.issue === 'interrupted' ?
        '侧聊列表中断' : this.issue === 'expired' ? '侧聊已失效' : '新建侧聊',
        close: () => { this.options = ''; this.issue = ''; } })
      Scroll() {
        Column() {
          if (this.issue) {
            Text(this.issue === 'readonly' ? '此侧聊当前仅可阅读。' : this.error)
              .fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).width('100%')
              .padding({ top: PageMetrics.control, bottom: PageMetrics.control })
            Flex({ wrap: FlexWrap.Wrap }) {
              ActionButton({ label: this.issue === 'readonly' ? '查看侧聊记录' : '刷新侧聊', secondary: true,
                action: () => {
                  const refresh = this.issue !== 'readonly';
                  this.issue = ''; if (refresh && this.directoryVisible()) { this.list(); }
                } })
              ActionButton({ label: '返回', quiet: true, action: () => {
                this.issue = '';
                if (this.proof) { this.navigate('list'); } else { this.close(); }
              } })
            }.width('100%')
          } else if (this.options === 'new') {
            SideChoice({ title: '普通侧聊', detail: '与电脑端共享，保留对话记录', icon: $r('sys.symbol.ellipsis_bubble'),
              available: this.canManage() && !this.switching, action: () => this.creationChoice(false) })
            SideChoice({ title: '临时侧聊', detail: this.hasTemporary && !this.multipleTemporary ?
              '当前网关仅支持一条，打开已有临时侧聊' : '结束或网关重启后清除记录',
              icon: $r('sys.symbol.arrow_clockwise'), available: this.canManage() && !this.switching,
              action: () => this.creationChoice(true) })
          }
        }.alignItems(HorizontalAlign.Start).width('100%')
      }.width('100%').layoutWeight(1).align(Alignment.TopStart)
    }.width('100%').height('100%').padding({ left: PageMetrics.group, right: PageMetrics.group })
  }
}
