import { HistoryTransfer } from '../services/HistoryTransfer';
import { OfflineCapture, OfflineSelection, SaveOptions } from '../services/OfflineCapture';
import { OnlineReader } from '../services/OnlineReader';
import { DirectoryItem } from '../services/WorkspaceCatalog';
import { TypeScale, PageMetrics } from './TypeScale';
import { ActionButton } from './ActionButton';

@Component
export struct OfflinePanel {
  online: OnlineReader | null = null;
  transfers: HistoryTransfer | null = null;
  batch: boolean = false;
  selection: () => OfflineSelection | null = () => null;
  candidates: DirectoryItem[] = [];
  current: () => boolean = () => false;
  close: () => void = () => {};
  onSuccess: () => void = () => {};
  reject: () => void = () => {};
  registerBack: (back: () => void) => void = () => {};
  @State private query: string = '';
  @State private options: DirectoryItem[] = [];
  @State private checked: string[] = [];
  @State private saved: string[] = [];
  @State private details: boolean = true;
  @State private files: boolean = true;
  @State private older: boolean = false;
  @State private running: boolean = false;
  @State private progress: string = '';
  @State private prompt: string = '';
  @State private processedCount: number = 0;
  @State private total: number = 0;
  @State private title: string = '';
  @State private retryFiles: boolean = false;
  private failedFiles: Set<string> = new Set<string>();
  private mounted: boolean = false;
  private generation: number = 0;
  private capture: OfflineCapture | null = null;
  private scope: string = '';
  private valid(): boolean {
    return this.mounted && !!this.scope && this.current() && this.online?.releaseScope() === this.scope;
  }
  aboutToAppear(): void {
    this.mounted = true; this.scope = this.online?.releaseScope() || '';
    this.registerBack(() => { if (this.running) { this.stop(); } else { this.close(); } });
    if (!this.batch) { return; }
    this.filter('');
    this.online?.offlineSaved().then(saved => { if (this.valid()) { this.saved = saved; } }).catch(() => {
      if (this.valid()) { this.prompt = '暂时无法统计本机副本，保存时将再次核对'; }
    });
  }
  aboutToDisappear(): void { this.mounted = false; this.stop(); }
  private stop(): void {
    this.generation++; this.capture?.cancel(); this.capture = null;
    if (this.mounted && this.running) { this.running = false; this.prompt = '已停止读取，原副本和已完成的保存均已保留'; }
  }
  private filter(text: string): void {
    this.query = text;
    const term = text.trim().toLowerCase();
    this.options = this.candidates.filter((item: DirectoryItem) => !item.group &&
      (!term || item.title.toLowerCase().includes(term) || item.project.toLowerCase().includes(term)));
  }
  private choose(key: string, on: boolean): void {
    if (this.running || this.checked.includes(key) === on) { return; }
    this.checked = on ? this.checked.concat(key) : this.checked.filter((id: string) => id !== key);
  }
  private pageChecked(): boolean {
    const checked = new Set<string>(this.checked);
    return !!this.options.length && this.options.every((item: DirectoryItem) => checked.has(item.key));
  }
  private choosePage(): void {
    const checked = new Set<string>(this.checked), remove = this.pageChecked();
    for (const entry of this.options) {
      if (remove) { checked.delete(entry.key); } else { checked.add(entry.key); }
    }
    this.checked = Array.from(checked);
  }
  private async start(reset: boolean = false): Promise<void> {
    const online = this.online, transfer = this.transfers;
    if (this.running) { return; }
    if (!online || !transfer || !this.valid()) { this.prompt = '当前电脑不可用，请联网后重新核对'; return; }
    const selection = this.batch ? null : this.selection();
    const keys = this.batch ? this.checked.slice() : selection ? [selection.proof.verifiedSession] : [];
    const entries = new Map<string, DirectoryItem>();
    const duplicates = new Set<string>();
    for (const item of this.candidates) {
      if (item.group) { continue; }
      if (entries.has(item.key)) { duplicates.add(item.key); }
      entries.set(item.key, item);
    }
    if (!keys.length || this.batch && keys.some((key: string) => !entries.has(key) || duplicates.has(key))) {
      this.prompt = '会话已变化，请返回原对话重新核对'; return;
    }
    const generation = ++this.generation;
    const active = (): boolean => generation === this.generation && this.valid();
    if (reset) {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '重新准备附件？', message: '旧清单可能仍在准备，这会为原会话发起一次新请求，保留已保存的副本。',
        buttons: [{ text: '取消', color: $r('app.color.subtle') }, { text: '重新准备', color: $r('app.color.accent') }]
      }).catch(() => null);
      if (result?.index !== 1 || !active()) { return; }
    }
    const options = new SaveOptions();
    options.history = this.batch || this.older; options.processes = this.details;
    options.attachments = this.files;
    const retries = this.failedFiles;
    this.failedFiles = new Set<string>();
    this.running = true; this.progress = '正在核对会话'; this.prompt = ''; this.retryFiles = false;
    this.processedCount = 0; this.total = keys.length;
    let skipped = 0, failed = 0, saved = 0, missing = 0, reason = '';
    try {
      for (const key of keys) {
        if (!active()) { break; }
        const item = entries.get(key);
        options.resetFiles = reset && retries.has(key);
        this.title = this.batch ? item?.title || '' : '';
        const capture = new OfflineCapture(online, transfer, active, this.reject, (label: string, count: number) => {
          if (active()) { this.progress = label + (count ? ' ' + String(count) + (label === '已读取' ? ' 条记录' : ' 个') : ''); }
        });
        this.capture = capture;
        try {
          const updated = await capture.save(key, selection, options);
          if (!active()) { break; }
          if (updated) { saved++; missing += capture.missingFiles; } else { skipped++; }
          if (!this.saved.includes(key)) { this.saved = this.saved.concat(key); }
          this.checked = this.checked.filter((id: string) => id !== key);
        } catch (error) {
          if (!active()) { break; }
          failed++;
          const message = (error as Error).message;
          reason = /^(原会话|附件|上次附件|请在|内容|无法核对|账户|本机副本|已有副本|已保留|未用|当前范围|存储空间|读取已停止|请重新核对)/.test(message) ?
            message : '保存失败，请检查本机存储或连接。已保留原副本';
          if (options.attachments && /附件清单|附件未通过/.test(reason)) {
            this.failedFiles.add(key); this.retryFiles = true;
          }
        }
        this.processedCount++;
      }
    } finally {
      if (generation === this.generation && this.mounted) {
        this.capture = null; this.running = false;
        this.prompt = !this.valid() ? '读取已停止，请重新核对电脑' :
          this.batch ? '已保存 ' + saved + ' 个，跳过 ' + skipped + ' 个，失败 ' + failed + ' 个' + (reason ? '\n' + reason : '') :
          reason || '已保存本机副本';
        if (missing && options.attachments) { this.prompt += '\n' + missing + ' 个附件没有可核对的原文件，仅保留名称'; }
        if (this.valid() && !this.batch && saved && !(missing && options.attachments)) {
          try { this.getUIContext().getPromptAction().showToast({ message: this.prompt }); }
          catch { /* The committed copy no longer needs a transient toast. */ }
          this.onSuccess();
          this.close();
        }
      }
    }
  }
  @Builder
  private choice(label: string, checked: boolean, action: (on: boolean) => void, subtitle: string = '') {
    Row({ space: PageMetrics.pair }) {
      Column({ space: 3 }) {
        Text(label).fontSize(TypeScale.body).fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (subtitle) { Text(subtitle).fontSize(TypeScale.note).fontColor($r('app.color.subtle')).maxLines(1) }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Checkbox().select(checked).selectedColor($r('app.color.accent')).onChange((state: boolean) => { action(state); })
        .accessibilityText(label)
    }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 8, right: 4 })
  }
  @Builder
  private scopeButton(label: string, older: boolean) {
    Button(label).layoutWeight(1).constraintSize({ minHeight: 38 })
      .backgroundColor(this.older === older ? $r('app.color.paper') : Color.Transparent)
      .fontColor(this.older === older ? $r('app.color.accent') : $r('app.color.ink')).fontSize(TypeScale.note)
      .onClick(() => { this.older = older; })
  }
  @Builder
  private actions() {
    this.choice('同时保存执行详情', this.details, (on: boolean) => { this.details = on; })
    this.choice('同时保存附件', this.files, (on: boolean) => { this.files = on; this.retryFiles = false; })
    if (!this.batch) {
      Row() { this.scopeButton('仅已加载内容', false); this.scopeButton('包含更早消息', true) }
        .width('100%').padding(4).borderRadius(24).backgroundColor($r('app.color.panel'))
    }
    if (this.prompt) {
      Text(this.prompt).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        .width('100%').padding({ top: PageMetrics.control })
    }
    ActionButton({ label: this.retryFiles ? '重新准备附件' : this.batch ? '保存所选对话' : '保存离线记录',
      available: !this.batch || this.checked.length > 0, prominent: true, action: () => { this.start(this.retryFiles); } })
      .width('100%').margin({ top: PageMetrics.group })
  }
  build() {
    Column() {
      Row({ space: PageMetrics.pair }) {
        if (this.batch || this.running) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([$r('app.color.ink')])
          }.width(PageMetrics.touch).height(PageMetrics.touch).backgroundColor(Color.Transparent).accessibilityText(this.running ? '停止读取' : '返回')
            .onClick(() => { if (this.running) { this.stop(); } else { this.close(); } })
        }
        Text(this.batch && !this.running ? '批量保存对话' : '保存离线记录')
          .fontSize(TypeScale.section).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
        if (!this.batch && !this.running) {
          Button('×').type(ButtonType.Circle).width(34).height(34).backgroundColor($r('app.color.panel'))
            .fontColor($r('app.color.ink')).fontSize(20).accessibilityText('关闭').onClick(() => this.close())
        }
      }.width('100%').margin({ bottom: PageMetrics.control })
      if (this.running) {
        if (this.title) {
          Text(this.title).width('100%').fontSize(TypeScale.body).maxLines(2).fontColor($r('app.color.ink'))
        }
        Text(this.progress).width('100%').fontSize(TypeScale.note).fontColor($r('app.color.subtle')).padding({ top: 12, bottom: 12 })
        if (this.batch) {
          Progress({ value: this.processedCount, total: this.total, type: ProgressType.Linear }).width('100%').color($r('app.color.accent'))
        } else { LoadingProgress().width(22).height(22).color($r('app.color.accent')) }
        ActionButton({ label: '停止读取', quiet: true, action: () => this.stop() })
      } else if (this.batch) {
        TextInput({ text: this.query, placeholder: '搜索项目或对话' }).backgroundColor($r('app.color.panel'))
          .fontSize(TypeScale.body).onChange((text: string) => this.filter(text))
        Row() {
          Button(this.pageChecked() ? '取消全选' : '全选本页').backgroundColor(Color.Transparent)
            .fontSize(TypeScale.note).fontColor($r('app.color.accent')).onClick(() => this.choosePage())
          Text('已选 ' + this.checked.length + ' 条').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
        }.width('100%').justifyContent(FlexAlign.SpaceBetween)
        List() {
          if (!this.options.length) {
            ListItem() { Text('没有匹配的对话').fontSize(TypeScale.note).fontColor($r('app.color.subtle')) }
          }
          ForEach(this.options, (entry: DirectoryItem) => {
            ListItem() {
              this.choice(entry.listTitle(), this.checked.includes(entry.key), (on: boolean) => this.choose(entry.key, on),
                this.saved.includes(entry.key) ? '已有本机副本' : entry.project)
            }
          }, (entry: DirectoryItem) => entry.key)
          ListItem() { Column() { this.actions() }.width('100%') }
        }.width('100%').layoutWeight(1)
      } else {
        Scroll() { Column() { this.actions() }.width('100%') }.width('100%').flexShrink(1)
      }
    }.width('100%').height(this.batch || this.running ? '100%' : undefined)
      .alignItems(HorizontalAlign.Start).padding(PageMetrics.inset).backgroundColor($r('app.color.paper'))
  }
}
