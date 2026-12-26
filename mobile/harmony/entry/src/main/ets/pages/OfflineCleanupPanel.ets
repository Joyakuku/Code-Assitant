import { OfflineCleanup, CleanupPlan } from '../services/OfflineCleanup';
import { ArchiveAccount, OfflineArchive } from '../services/OfflineArchive';
import { TypeScale, PageMetrics } from './TypeScale';

function storageSize(bytes: number): string {
  return bytes < 1024 ? String(bytes) + ' B' : bytes < 1048576 ? Math.ceil(bytes / 1024) + ' KB' :
    (bytes / 1048576).toFixed(1) + ' MB';
}

@Component
export struct OfflineCleanupPanel {
  archive: OfflineArchive | null = null;
  account: ArchiveAccount | null = null;
  current: () => boolean = () => false;
  cleared: (kind: string) => void = () => {};
  close: () => void = () => {};
  registerBack: (back: () => void) => void = () => {};
  @State private previews: string = '';
  @State private downloads: string = '';
  @State private copies: string = '';
  @State private status: string = '';
  @State private period: boolean = false;
  @State private busy: boolean = true;
  private cleanup: OfflineCleanup | null = null;
  private mounted: boolean = false;
  private active(): boolean { return this.mounted && this.current(); }
  private back(): void {
    if (this.period) { this.period = false; } else { this.close(); }
  }
  aboutToAppear(): void {
    this.mounted = true;
    this.registerBack(() => this.back());
    if (this.archive && this.account) { this.cleanup = new OfflineCleanup(this.archive, this.account, () => this.active()); }
    this.inspect();
  }
  aboutToDisappear(): void { this.mounted = false; }
  private async inspect(): Promise<void> {
    if (!this.cleanup) { this.status = '本机存储不可用'; return; }
    this.busy = true;
    try {
      const previews = await this.cleanup.prepare('previews'), files = await this.cleanup.prepare('unfinished');
      const copies = await this.cleanup.prepare('copies');
      if (!this.active()) { throw new Error('账号已变化'); }
      this.previews = storageSize(previews.bytes);
      this.downloads = files.bytes ? storageSize(files.bytes) : files.count ? files.count + ' 项' : '0 B';
      this.copies = copies.count + ' 个会话';
      this.busy = false;
    } catch {
      if (this.mounted) { this.status = '本机数据正在使用或账号已变化，请返回重新选择'; }
    }
  }
  private async choose(label: string, kind: string, days: number): Promise<void> {
    if (!this.cleanup || this.busy) { return; }
    if (!this.active()) { this.status = '账号已变化，请返回重新选择'; return; }
    if (kind === 'range' && !days) { this.status = ''; this.period = true; return; }
    this.busy = true; this.status = '';
    try {
      const end = days ? Date.now() - days * 86400000 : Number.MAX_SAFE_INTEGER;
      const plan: CleanupPlan = await this.cleanup.prepare(kind, 0, end);
      if (!this.active()) { return; }
      if (!plan.count) { this.status = '没有匹配的本机内容'; return; }
      const detail = kind === 'previews' || kind === 'unfinished' ? (plan.bytes ? storageSize(plan.bytes) : plan.count + ' 项') :
        plan.count + ' 个本机副本和对应的离线附件';
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: label + '？',
        message: '将清理“' + this.account!.name + '”的' + detail + '。电脑上的对话、本机草稿、待发和待核对回执都会保留。',
        buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '清理', color: $r('app.color.danger') }]
      }).catch(() => null);
      if (result?.index !== 1 || !this.active()) { return; }
      await this.cleanup.apply(plan);
      if (!this.active()) { return; }
      this.cleared(kind); this.period = false; this.status = '已清理';
    } catch {
      if (this.mounted) { this.status = '本机数据正在使用、范围已变化或存储异常，未清理'; }
    } finally {
      if (this.mounted) { await this.inspect(); }
    }
  }
  @Builder
  private row(label: string, detail: string, kind: string, days: number = 0) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.pair }) {
        SymbolGlyph($r('sys.symbol.trash')).fontSize(TypeScale.icon).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        Column({ space: 4 }) {
          Text(label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
          if (detail) { Text(detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')) }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
      }.width('100%')
    }.width('100%').padding(PageMetrics.control).constraintSize({ minHeight: 48 }).enabled(!this.busy)
      .accessibilityText(label + (detail ? '，' + detail : '')).backgroundColor(Color.Transparent)
      .onClick(() => { this.choose(label, kind, days); })
  }
  build() {
    Scroll() {
      Column() {
        Row({ space: PageMetrics.pair }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([$r('app.color.ink')])
          }.width(PageMetrics.touch).height(PageMetrics.touch).backgroundColor(Color.Transparent).accessibilityText('返回').onClick(() => this.back())
          Text(this.period ? '按保存时间清理' : '清理本机数据').fontSize(TypeScale.section).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.ink')).layoutWeight(1)
        }.width('100%').margin({ bottom: PageMetrics.group })
        if (this.period) {
          this.row('清理 7 天前的副本', '', 'range', 7)
          this.row('清理 30 天前的副本', '', 'range', 30)
          this.row('清理 90 天前的副本', '', 'range', 90)
        } else {
          this.row('清除图片缓存', this.previews, 'previews')
          this.row('清除未完成的下载', this.downloads, 'unfinished')
          this.row('按保存时间清理', '选择日期范围', 'range')
          this.row('清除此账号的离线内容', this.copies, 'copies')
        }
        if (this.status) {
          Text(this.status).fontColor($r('app.color.subtle')).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .width('100%').padding({ top: PageMetrics.control })
        }
      }.width('100%').constraintSize({ maxWidth: PageMetrics.roster }).padding(PageMetrics.inset).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.Top).backgroundColor($r('app.color.paper'))
  }
}
