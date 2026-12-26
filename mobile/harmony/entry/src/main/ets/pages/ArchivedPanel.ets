import { OnlineReader } from '../services/OnlineReader';
import { ArchivedSession } from '../services/SessionAction';
import { ActionButton } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct ArchivedPanel {
  @Prop entry: string;
  @Prop host: string;
  reader: OnlineReader | null = null;
  current: () => boolean = () => false;
  reject: () => void = () => {};
  writing: (busy: boolean) => void = () => {};
  changed: () => void = () => {};
  pending: Set<string> = new Set<string>();
  @State private entries: ArchivedSession[] = [];
  @State private loading: boolean = false;
  @State private saving: string = '';
  @State private more: boolean = false;
  @State private message: string = '';
  private archiveOffset: number = 0;
  private epoch: number = 0;
  private mounted: boolean = false;

  aboutToAppear(): void { this.mounted = true; this.refresh(); }
  aboutToDisappear(): void { this.mounted = false; this.epoch++; this.reader?.cancel(); }

  private async refresh(offset: number = this.archiveOffset): Promise<void> {
    const reader = this.reader;
    if (!reader || !this.mounted || !this.current() || this.loading || this.saving) { return; }
    const epoch = ++this.epoch;
    const active = (): boolean => this.mounted && this.epoch === epoch && this.current();
    this.loading = true; this.message = '';
    try {
      const listing = await reader.archived(this.entry, this.host, offset, active);
      if (!active()) { return; }
      if (listing.rejected) { this.reject(); return; }
      this.archiveOffset = offset; this.more = listing.more; this.entries = listing.items;
    } catch {
      if (active()) { this.entries = []; this.more = false; this.message = '归档读取失败，请刷新归档'; }
    } finally { if (active()) { this.loading = false; } }
  }

  private async restore(item: ArchivedSession): Promise<void> {
    const reader = this.reader, epoch = this.epoch;
    const active = (): boolean => this.mounted && epoch === this.epoch && this.current() &&
      this.entries.includes(item) && item.writable;
    if (!reader || this.loading || this.saving || this.pending.has(item.session) || !active()) { return; }
    this.saving = item.session;
    const confirmation = await this.getUIContext().getPromptAction().showDialog({
      title: '恢复对话？', message: '将「' + item.title + '」恢复到原应用的会话列表，不启动任务。',
      buttons: [{ text: '取消', color: $r('app.color.subtle') }, { text: '恢复', color: $r('app.color.accent') }]
    }).catch(() => null);
    if (!active()) { return; }
    if (confirmation?.index !== 1 || this.pending.has(item.session)) { this.saving = ''; return; }
    this.writing(true); this.message = ''; this.pending.add(item.session);
    try {
      await reader.sessionAction(item, active);
      this.pending.delete(item.session);
      if (!active()) { return; }
      this.entries = this.entries.filter((row: ArchivedSession) => row !== item);
      this.changed(); this.message = '已恢复对话';
    } catch (error) {
      const unknown = (error as Error).message.includes('待核对');
      if (!unknown) { this.pending.delete(item.session); }
      if (!active()) { return; }
      if (unknown) {
        // Refresh reads directory membership only. Never replay a restore
        // whose receipt is unknown, even after closing and reopening the sheet.
        this.changed();
        this.message = '恢复结果待核对，请先查看电脑端。不会自动重试。';
      } else { this.message = '未能恢复，请刷新归档并核对权限、运行任务和待处理操作'; }
    } finally {
      if (this.mounted && this.epoch === epoch) { this.saving = ''; this.writing(false); }
    }
  }

  @Builder
  private row(item: ArchivedSession) {
    Row({ space: PageMetrics.pair }) {
      Column() {
        Text(item.title).fontSize(TypeScale.body).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (item.project) {
          Text(item.project).fontSize(TypeScale.caption).fontColor($r('app.color.subtle'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (!item.writable || (this.saving !== item.session && this.pending.has(item.session))) {
        Text(this.pending.has(item.session) ? '待核对' : '只读').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
      } else {
        ActionButton({ label: this.saving === item.session ? '恢复中' : '恢复', secondary: true, compact: true,
          available: !this.loading && !this.saving, action: () => { this.restore(item); } })
      }
    }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
  }

  build() {
    Column() {
      Text('已归档对话').fontWeight(FontWeight.Bold).fontSize(TypeScale.conversationTitle).fontColor($r('app.color.ink'))
        .lineHeight(TypeScale.titleLine)
      Button(this.loading ? '正在读取归档' : '刷新归档').fontSize(TypeScale.note).fontColor($r('app.color.accent'))
        .backgroundColor(Color.Transparent).height(PageMetrics.touch).padding({ left: 0, right: PageMetrics.control })
        .enabled(!this.loading && !this.saving).onClick(() => { this.refresh(); })
      if (this.message || (!this.entries.length && !this.loading && !this.more)) {
        Text(this.message || '暂无已归档对话').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
      }
      List({ space: PageMetrics.small }) {
        ForEach(this.entries, (item: ArchivedSession) => {
          ListItem() { this.row(item) }
        }, (item: ArchivedSession) => item.session + ':' + this.epoch)
        if (this.more) {
          ListItem() {
            ActionButton({ label: '加载更多对话', quiet: true, available: !this.loading && !this.saving,
              action: () => { this.refresh(this.archiveOffset + 100); } })
          }
        }
      }.layoutWeight(1).width('100%')
    }.width('100%').height('100%').padding(PageMetrics.group).alignItems(HorizontalAlign.Start)
  }
}
