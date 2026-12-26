import { ArchiveObject } from '../services/OfflineArchive';
import { LengthMetrics } from '@kit.ArkUI';
import { LocalReceipt, MessageQueue, QueuePage, QueuedMessage, queueTextFits } from '../services/MessageQueue';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
import { MessageTabs } from './MessageTabs';
import { ActionButton } from './ActionButton';
import { TypeScale, PageMetrics } from './TypeScale';

@Component
export struct QueuePanel {
  watchQueue: (proof: ReaderSnapshot, hint: (valid: boolean) => void) => () => void = () => () => {};
  journal: (proof: ReaderSnapshot, operation: string, attempt: string, previous: ArchiveObject | null,
    next: ArchiveObject | null) => Promise<string> = async () => '';
  proof: ReaderSnapshot | null = null;
  initialSection: string = 'gateway';
  openLocal: () => void = () => {};
  @State section: string = 'gateway';
  private selectSection(name: string): void {
    if (!this.active || !this.current() || !this.connected || !this.presented || this.editing ||
        this.busy || this.dirty || this.saving) { return; }
    if (name === 'local') {
      if (!this.proof?.sideParent) { this.openLocal(); }
      return;
    }
    if (name !== 'gateway' && name !== 'review') { return; }
    this.section = name; this.expanded = '';
    this.scroll.scrollEdge(Edge.Top);
  }
  reader: OnlineReader | null = null;
  current: () => boolean = () => false;
  close: () => void = () => {};
  private model: MessageQueue | null = null;
  private active: boolean = false;
  private snapshot: QueuePage | null = null;
  private scroll: Scroller = new Scroller();
  @Prop @Watch('visibilityChanged') connected: boolean = true;
  @Prop @Watch('visibilityChanged') presented: boolean = true;
  @State updatesPaused: boolean = false;
  private stopUpdates: (() => void) | null = null;
  private updateEpoch: number = 0;
  private updateTimer: number = -1;
  private pendingUpdate: boolean = false;
  private updating: boolean = false;
  private scrolling: boolean = false;
  @State revision: number = 0;
  @State busy: boolean = false;
  @State status: string = '';
  @State warning: boolean = false;
  registerBack: (back: () => void) => void = () => {};
  @State editing: boolean = false;
  @State editable: boolean = false;
  @State uncertain: boolean = false;
  @State text: string = '';
  @State hasFiles: boolean = false;
  @State tooLong: boolean = false;
  @State dirty: boolean = false;
  private saving: Promise<boolean> | null = null;
  @State expanded: string = '';

  aboutToAppear(): void {
    if (!this.proof || !this.reader) { return; }
    this.active = true;
    this.section = this.initialSection === 'review' ? 'review' : 'gateway';
    this.model = new MessageQueue(this.reader, this.proof, () => this.active && this.current());
    this.model.useJournal(this.journal);
    this.registerBack(() => { this.leave(); });
    this.refresh();
  }
  private stopWatching(): void {
    this.updateEpoch++;
    this.stopUpdates?.(); this.stopUpdates = null;
    clearTimeout(this.updateTimer); this.updateTimer = -1;
    this.pendingUpdate = false; this.updating = false; this.model?.cancelObservation();
  }
  private visibilityChanged(): void {
    if (!this.active) { return; }
    if (!this.connected || !this.presented) {
      this.scrolling = false; this.stopWatching(); return;
    }
    // On return, read once even when the first update frame is delayed.
    if (!this.busy && !this.editing && !this.dirty) { this.refresh(); }
    else { this.syncWatch(); }
  }
  private syncWatch(): void {
    if (!this.active || !this.presented || !this.connected || !this.current() || !this.proof ||
        !this.snapshot?.tracksDesktop || this.proof.temporary || this.editing || this.dirty ||
        this.model?.page !== this.snapshot) {
      this.stopWatching(); return;
    }
    if (!this.stopUpdates) {
      const epoch = ++this.updateEpoch;
      this.stopUpdates = this.watchQueue(this.proof, (ok: boolean) => {
        if (epoch !== this.updateEpoch || !this.active || !this.presented || !this.connected || !this.current()) { return; }
        if (!ok) { this.updatesPaused = true; return; }
        this.pendingUpdate = true; this.scheduleUpdate();
      });
    }
    this.scheduleUpdate();
  }
  private scheduleUpdate(): void {
    if (!this.active || !this.pendingUpdate || this.updating || this.updateTimer !== -1 || this.busy ||
        this.scrolling || this.editing || this.dirty || !this.presented || !this.connected || !this.current()) { return; }
    this.updateTimer = setTimeout(() => { this.updateTimer = -1; this.observe(); }, 180);
  }
  private scrollingChanged(moving: boolean): void {
    this.scrolling = moving;
    if (moving) { clearTimeout(this.updateTimer); this.updateTimer = -1; }
    else { this.scheduleUpdate(); }
  }
  private async observe(): Promise<void> {
    const epoch = this.updateEpoch, model = this.model, page = this.snapshot;
    const current = (): boolean => this.active && this.connected && this.presented && this.current() &&
      !this.busy && !this.scrolling && !this.editing && !this.dirty && this.updateEpoch === epoch &&
      this.snapshot === page && model?.page === page;
    if (!model || !page || !this.pendingUpdate || this.updating || !current()) { return; }
    this.updating = true; this.pendingUpdate = false;
    try {
      const next = await model.observe(page, current);
      if (!current()) { if (this.updateEpoch === epoch) { this.pendingUpdate = true; } return; }
      this.updatesPaused = false;
      if (next !== page) {
        model.page = next; this.snapshot = next; this.revision++;
        if (!next.tracksDesktop) { this.stopWatching(); }
      }
    } catch {
      if (current()) { this.updatesPaused = true; }
      else if (epoch === this.updateEpoch) { this.pendingUpdate = true; }
    } finally {
      if (epoch === this.updateEpoch) { this.updating = false; this.scheduleUpdate(); }
    }
  }
  private syncEditor(): void {
    const editor = this.model?.editor;
    this.editing = !!editor; this.editable = !!this.model?.canEdit(); this.uncertain = editor?.['status'] === 'unknown';
    const body = editor?.['body'] as ArchiveObject;
    this.hasFiles = Array.isArray(body?.['attachments']) && (body['attachments'] as string[]).length > 0;
    this.text = editor ? body['text'] as string : ''; this.dirty = false; this.tooLong = !queueTextFits(this.text);
  }
  private async begin(row: QueuedMessage): Promise<void> {
    if (!this.active || !this.presented || !this.connected || !this.current() || this.busy || !this.model || this.editing || this.section !== 'gateway') { return; }
    this.busy = true;
    try {
      await this.model.begin(row);
      if (this.active && this.current()) { this.syncEditor(); this.status = ''; this.scroll.scrollEdge(Edge.Top); }
    }
    catch { this.warning = true; this.status = '无法保存独立编辑记录，请刷新核对'; }
    finally { this.busy = false; this.syncWatch(); }
  }
  private write(value: string): void {
    if (!this.active || !this.current() || !this.connected || !this.editable || this.busy || value === this.text) { return; }
    this.text = value; this.dirty = true; this.warning = false; this.status = '尚未保存';
    this.tooLong = !queueTextFits(value);
    if (this.tooLong) { this.warning = true; this.status = '超过 10 万字，缩短后才能保存'; return; }
    // Start saving immediately. While storage is busy only keep the most
    // recent text; no key event creates its own queue of storage operations.
    if (!this.saving) { this.flush(); }
  }
  private async flush(): Promise<boolean> {
    if (this.saving) { return await this.saving && (!this.dirty || this.flush()); }
    if (!this.dirty) { return true; }
    if (!this.model || this.tooLong) { return false; }
    const text = this.text;
    this.saving = this.model.save(text, false).then(() => {
      if (this.text === text) { this.dirty = false; this.status = '编辑已保存在本机'; this.warning = false; }
      return true;
    }).catch(() => { this.warning = true; this.status = '尚未保存，请复制保留修改并核对原记录'; return false; })
      .finally(() => { this.saving = null; });
    const saved = await this.saving;
    if (saved && this.dirty && this.active && !this.busy && this.current()) { return this.flush(); }
    return saved;
  }
  private async leave(): Promise<void> {
    if (this.busy) { return; }
    this.busy = true;
    try {
      if (!this.dirty || (this.current() && await this.flush())) { if (this.active) { this.close(); } return; }
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: '还有未保存的修改', message: '可返回编辑区复制正文。离开会丢失本次未保存的修改。',
        buttons: [{ text: '继续编辑', color: $r('app.color.accent') }, { text: '放弃并离开', color: $r('app.color.danger') }] });
      if (choice.index === 1 && this.active) { this.close(); }
    } catch { /* Stay in the editor. */ }
    finally { this.busy = false; this.syncWatch(); }
  }
  private async finish(discard: boolean): Promise<void> {
    if (!this.active || !this.presented || !this.connected || !this.current() || this.busy || !this.model || !this.editing) { return; }
    this.busy = true;
    try {
      if (discard) {
        const choice = await this.getUIContext().getPromptAction().showDialog({
          title: '结束编辑？', message: '仅清除本机的编辑记录，不会撤回或重发消息。',
          buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '结束编辑', color: $r('app.color.danger') }] });
        if (choice.index !== 1 || !this.active) { return; }
        if (this.saving) { await this.saving; }
        if (!this.active || !this.current()) { return; }
        await this.model.discard();
      } else {
        if (!this.editable || this.tooLong || (!this.hasFiles && !this.text.trim()) || !await this.flush() || !this.active || !this.current()) { return; }
        await this.model.save(this.text, true);
      }
      this.syncEditor();
    } catch {
      this.editable = false; this.uncertain = this.model.editor?.['status'] === 'unknown';
      this.warning = true; this.status = this.uncertain ? '编辑结果待核对，刷新不会重发。' : '原内容已失效，刷新只核对原记录。'; return;
    } finally { this.busy = false; this.syncWatch(); }
    await this.refresh();
  }
  aboutToDisappear(): void { this.registerBack(() => {}); this.active = false; this.stopWatching(); this.model?.close(); this.snapshot = null; }
  private async refresh(): Promise<void> {
    if (this.busy || !this.model || !this.active || !this.connected || !this.current()) { return; }
    if (this.tooLong && this.dirty) { this.warning = true; this.status = '超过 10 万字，缩短后才能保存'; return; }
    this.busy = true; this.warning = false; this.status = '正在核对消息';
    try {
      if (!await this.flush()) { return; }
      const page = await this.model.read();
      if (!this.active || !this.current()) { return; }
      // A registration can fail before the first hint. Only an explicit
      // successful refresh should replace a paused observer.
      if (this.updatesPaused) { this.stopWatching(); }
      this.snapshot = page; this.syncEditor(); this.revision++; this.status = ''; this.updatesPaused = false;
    } catch {
      this.snapshot = null; this.editable = false; this.revision++;
      this.warning = true; this.status = '暂时无法核对，请刷新重试';
    } finally { this.busy = false; this.syncWatch(); }
  }
  private async reviewLocal(row: LocalReceipt, ignore: boolean): Promise<void> {
    if (this.busy || !this.active || !this.current() || !this.presented || !this.connected || this.section !== 'review' || this.editing ||
        !this.model || !this.model.pending.includes(row) || !row.supported() || (ignore && !row.label())) { return; }
    this.busy = true;
    try {
      if (ignore) {
        const choice = await this.getUIContext().getPromptAction().showDialog({
          title: '忽略这条本机记录？',
          message: row.label() + '。只移除此设备的记录，不撤回、不重发，也不清除草稿。\n\n' + row.text.slice(0, 160),
          buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '忽略记录', color: $r('app.color.danger') }] });
        if (choice.index !== 1 || !this.active || !this.current() || !this.connected) { return; }
      }
      this.warning = false; this.status = '正在核对发送记录';
      await this.model.review(row, ignore);
      if (!this.active || !this.current()) { return; }
      this.revision++; this.status = ignore ? '已忽略这条本机记录' : (row.label() ? '' : '请核对原发送记录');
    } catch {
      row.result = ''; this.revision++; this.warning = true; this.status = '未能确认本机记录，请刷新核对。不会重发。';
    } finally { this.busy = false; this.syncWatch(); }
  }
  private async change(row: QueuedMessage, action: string, delta: number = 0): Promise<void> {
    const page = this.snapshot, model = this.model;
    if (this.busy || !this.active || !this.current() || !this.connected || !this.presented || !page || !model ||
        model.page !== page || this.section !== (action === 'ignore' ? 'review' : 'gateway')) { return; }
    this.busy = true;
    let submitted = false;
    try {
      if (action !== 'reorder') {
        const withdraw = action === 'withdraw';
        const choice = await this.getUIContext().getPromptAction().showDialog({
          title: withdraw ? '撤回这条待发消息？' : '已核对聊天记录？',
          message: (withdraw ? '仅从网关待发队列移除这条消息。' : '这条消息可能已经送达。忽略记录不会撤销或重发消息。') +
            '\n\n' + (row.text || row.files).slice(0, 160),
          buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: withdraw ? '撤回' : '忽略记录', color: $r('app.color.danger') }] });
        if (choice.index !== 1) { return; }
      }
      if (!this.active || !this.current() || !this.presented || !this.connected || this.snapshot !== page) { return; }
      this.status = '正在核对队列'; submitted = true;
      await model.change(page, row, action, delta);
    } catch {
      if (submitted) {
        this.snapshot = null; this.revision++; this.warning = true;
        this.status = (action === 'withdraw' ? '撤回' : action === 'reorder' ? '排序' : '忽略') +
          '结果待确认，请刷新队列核对。不会自动重试。';
      }
      return;
    } finally { this.busy = false; this.syncWatch(); }
    await this.refresh();
  }
  @Builder
  private group(label: string, count: number) {
    Text(label + '  ' + count).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight)
      .fontColor($r('app.color.ink')).width('100%').padding({ top: PageMetrics.group })
  }
  @Builder
  private item(row: QueuedMessage, index: number) {
    Column({ space: PageMetrics.pair }) {
      Text((row.preview.length < row.text.length && this.expanded !== row.owner + row.id ?
        row.preview + '…' : row.text) || '附件消息')
        .fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).width('100%')
        .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
      if (row.files) {
        Text(row.files).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%').wordBreak(WordBreak.BREAK_ALL)
      }
      if ((!this.editing && row.owner !== 'desktop') || row.preview.length < row.text.length) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
          if (row.preview.length < row.text.length) {
            ActionButton({ label: this.expanded === row.owner + row.id ? '收起' : '查看全文', secondary: true,
              action: () => { this.expanded = this.expanded === row.owner + row.id ? '' : row.owner + row.id; } })
          }
          if (row.owner === 'queued' && !this.editing) {
            if (this.snapshot?.edit) {
              ActionButton({ label: '编辑', secondary: true, available: this.connected && !this.busy, action: () => { this.begin(row); } })
            }
            if (this.snapshot?.reorder && index > 0) {
              ActionButton({ label: '上移', secondary: true, available: this.connected && !this.busy, action: () => { this.change(row, 'reorder', -1); } })
            }
            if (this.snapshot?.reorder && index + 1 < this.snapshot!.queued.length) {
              ActionButton({ label: '下移', secondary: true, available: this.connected && !this.busy, action: () => { this.change(row, 'reorder', 1); } })
            }
            if (this.snapshot?.withdraw) {
              ActionButton({ label: '撤回', danger: true, available: this.connected && !this.busy, action: () => { this.change(row, 'withdraw'); } })
            }
          } else if (row.owner === 'unknown' && !this.editing) {
            ActionButton({ label: '忽略记录', secondary: true, available: this.connected && !this.busy, action: () => { this.change(row, 'ignore'); } })
          }
        }.width('100%')
      }
    }.alignItems(HorizontalAlign.Start).width('100%').padding({ top: PageMetrics.control, bottom: PageMetrics.control })
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      Scroll() {
        Column({ space: PageMetrics.pair }) {
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
            ActionButton({ label: '返回', secondary: true, quiet: true, available: !this.busy, action: () => { this.leave(); } })
            Text(this.proof?.sideParent ? (this.proof.temporary ? '临时侧聊消息' : '侧聊消息') : '消息管理').wordBreak(WordBreak.BREAK_ALL).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
            ActionButton({ label: this.uncertain ? '核对原发送记录' : '刷新队列', secondary: true, quiet: true, available: this.connected && !this.busy, action: () => { this.refresh(); } })
          }.width('100%')
          if (!this.editing) {
            MessageTabs({ selected: this.section, local: !this.proof?.sideParent, available: this.connected && !this.busy,
              choose: (name: string) => this.selectSection(name) })
          }
          if (!this.connected) {
            Text('连接中断，队列暂时只读。恢复后请刷新核对。').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.subtle')).width('100%')
          }
          if (this.updatesPaused && this.connected && !this.editing && !this.status) {
            Text('队列更新中断，请刷新核对。').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
          }
          if (this.status) {
            Text(this.status).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).width('100%')
              .fontColor(this.warning ? $r('app.color.danger') : $r('app.color.subtle'))
          }
        }.width('100%')
      }.constraintSize({ maxHeight: '35%' }).width('100%')
      List({ space: PageMetrics.pair, scroller: this.scroll }) {
        if (this.editing) {
          ListItem() {
            Column({ space: PageMetrics.pair }) {
              Text('编辑待发消息').fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontColor($r('app.color.ink'))
              if (this.editable && this.connected) {
                Text('保存后保留原位置、附件和技能').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                TextArea({ text: this.text, placeholder: '修改正文' }).fontSize(TypeScale.body)
              .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
              .fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle')).caretColor($r('app.color.accent')).enterKeyType(EnterKeyType.NEW_LINE)
                  .constraintSize({ minHeight: 96, maxHeight: 220 }).enabled(!this.busy).onChange((value: string) => this.write(value))
              } else {
                Text(this.dirty ? '尚未保存，请复制保留修改' : this.uncertain ? '编辑结果待核对，刷新不会重发。' : '排队消息不可编辑，修改已保留。')
                  .fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
                Text(this.text).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
                  .copyOption(CopyOptions.LocalDevice).width('100%')
              }
              Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                if (this.editable && this.connected) {
                  ActionButton({ label: '保存到队列', available: !this.busy && !this.tooLong && (this.hasFiles || !!this.text.trim()), action: () => { this.finish(false); } })
                }
                ActionButton({ label: '结束编辑', secondary: true, available: this.connected && !this.busy, action: () => { this.finish(true); } })
              }.width('100%')
            }.alignItems(HorizontalAlign.Start).width('100%')
          }
        }
        ForEach(this.revision && this.snapshot ? [this.revision] : [], (_revision: number) => {
          if (this.proof?.temporary) {
            ListItem() {
              Text('临时队列随侧聊结束或网关重启而清除。').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                .fontColor($r('app.color.subtle')).width('100%').wordBreak(WordBreak.BREAK_ALL)
            }
          }
          if (this.section === 'review') {
            if (!this.model?.pending.length && !this.snapshot!.unknown.length) {
              ListItem() { Text('没有待核对的发送记录').fontSize(TypeScale.body).fontColor($r('app.color.subtle')) }
            }
            if (this.model && this.model.pending.length) {
              ListItem() { this.group('本机待核对', this.model!.pending.length) }
              ForEach(this.model!.pending, (row: LocalReceipt) => {
                ListItem() {
                  Column({ space: PageMetrics.pair }) {
                    Text(row.preview.length < row.text.length && this.expanded !== 'local' + row.token ?
                      row.preview + '…' : row.text).fontSize(TypeScale.body).fontColor($r('app.color.ink'))
                      .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice).width('100%')
                    if (row.preview.length < row.text.length) {
                      ActionButton({ label: this.expanded === 'local' + row.token ? '收起' : '查看全文', secondary: true,
                        action: () => { this.expanded = this.expanded === 'local' + row.token ? '' : 'local' + row.token; } })
                    }
                    if (!row.supported() || row.label()) {
                      Text(row.supported() ? row.label() : '请核对原发送记录')
                        .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).width('100%')
                    }
                    if (row.supported() && !this.editing) {
                      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                        ActionButton({ label: '核对回执', secondary: true, available: this.connected && !this.busy,
                          action: () => { this.reviewLocal(row, false); } })
                        if (row.label()) {
                          ActionButton({ label: '忽略本机记录', secondary: true, available: this.connected && !this.busy,
                            action: () => { this.reviewLocal(row, true); } })
                        }
                      }.width('100%')
                    }
                  }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: PageMetrics.control })
                }
              }, (row: LocalReceipt, index: number) => row.token || String(index))
            }
            if (this.snapshot!.unknown.length) {
              ListItem() { this.group('发送结果待确认', this.snapshot!.unknown.length) }
              ForEach(this.snapshot!.unknown, (row: QueuedMessage, index: number) => {
                ListItem() { this.item(row, index) }
              }, (row: QueuedMessage) => row.id)
            }
          } else {
            ListItem() { this.group('网关待发送', this.snapshot!.queued.length) }
            if (!this.snapshot!.queued.length) {
              ListItem() { Text('当前没有网关待发消息').fontSize(TypeScale.body).fontColor($r('app.color.subtle')) }
            }
            ForEach(this.snapshot!.queued, (row: QueuedMessage, index: number) => {
              ListItem() { this.item(row, index) }
            }, (row: QueuedMessage) => row.id)
            if (this.snapshot!.desktopUnavailable) {
              ListItem() { Text('暂时无法读取 Codex 的待发消息').fontSize(TypeScale.note).fontColor($r('app.color.subtle')) }
            } else if (this.snapshot!.desktop.length) {
              ListItem() { this.group('桌面队列 · 只读', this.snapshot!.desktop.length) }
              ListItem() { Text('由电脑上的 Codex 发送，请在电脑端编辑、排序或撤回。').fontSize(TypeScale.note).fontColor($r('app.color.subtle')) }
              ForEach(this.snapshot!.desktop, (row: QueuedMessage, index: number) => {
                ListItem() { this.item(row, index) }
              }, (row: QueuedMessage) => row.id)
            }
          }
        }, (revision: number) => String(revision))
      }.layoutWeight(1).width('100%')
        .onScrollStart(() => this.scrollingChanged(true))
        .onScrollStop(() => this.scrollingChanged(false))
    }.height('100%').width('100%').constraintSize({ maxWidth: PageMetrics.column })
      .padding(PageMetrics.group).backgroundColor($r('app.color.paper'))
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
}
