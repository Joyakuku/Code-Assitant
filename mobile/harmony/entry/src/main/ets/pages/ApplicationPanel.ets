import { LengthMetrics } from '@kit.ArkUI';
import { ApplicationList, ApplicationGroup, ApplicationEntry } from '../services/ApplicationList';
import { OnlineReader } from '../services/OnlineReader';
import { WorkspacePreferences } from '../services/WorkspacePreferences';
import { ActionButton } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct ApplicationPanel {
  online: OnlineReader | null = null;
  preferences: WorkspacePreferences | null = null;
  manage: () => void = () => {};
  reject: () => void = () => {};
  reconcile: (id: string, visible: boolean) => void = () => {};
  @Link saving: boolean;
  @State groups: ApplicationGroup[] = [];
  @State busy: boolean = false;
  @State pending: string = '';
  @State message: string = '';
  private reader: OnlineReader | null = null;
  aboutToAppear(): void {
    this.reader = this.online?.projectReader() || null;
    this.refresh();
  }
  aboutToDisappear(): void { this.reader?.cancel(); this.reader = null; }
  private syncIcons(): void {
    for (const group of this.groups) {
      if (group.visible !== null) { this.reconcile(group.id, group.visible); }
    }
  }
  private async refresh(): Promise<void> {
    const reader = this.reader;
    if (!reader) { this.message = '暂时无法读取应用，请重新连接'; return; }
    if (this.busy || this.saving) { return; }
    this.busy = true; this.groups = []; this.message = '正在核对应用';
    try {
      const icons = this.preferences?.hiddenApplications().catch(() => null) || Promise.resolve(null);
      const rows = await reader.applications(() => { if (reader === this.reader) { this.reject(); } });
      if (reader !== this.reader) { return; }
      if (!rows) { throw new Error('无法读取应用'); }
      const list = new ApplicationList(rows);
      this.groups = list.groups;
      this.message = rows.length ? '正在读取侧栏偏好' : '当前没有可管理的应用';
      const hidden = await icons;
      const ready = hidden !== null;
      if (hidden) { for (const item of list.groups) { item.visible = !hidden.includes(item.id); } }
      if (reader !== this.reader || !rows.length) { return; }
      this.groups = list.groups.slice();
      if (ready) { this.syncIcons(); }
      this.message = ready ? '' : '侧栏偏好暂不可用，请刷新';
    } catch {
      if (reader === this.reader) { this.groups = []; this.message = reader.settingsIssue || '暂时无法核对接入状态，请刷新'; }
    } finally { if (reader === this.reader) { this.busy = false; } }
  }
  private async toggle(group: ApplicationGroup, visible: boolean): Promise<void> {
    const reader = this.reader, options = this.preferences;
    if (!reader || !options || this.saving || this.busy || group.visible !== !visible ||
        !this.groups.some((item: ApplicationGroup) => item === group)) { return; }
    this.saving = true; this.pending = group.id; this.message = '';
    try {
      const ok = await options.changeApplicationIcon(group.id, group.name, !visible);
      if (this.reader !== reader) { return; }
      const hidden = await options.hiddenApplications();
      if (this.reader !== reader) { return; }
      const list = new ApplicationList([]);
      list.groups = this.groups.slice();
      for (const item of list.groups) { item.visible = !hidden.includes(item.id); }
      this.groups = list.groups;
      this.syncIcons();
      this.message = ok && group.visible === visible ? '已更新侧栏图标' : '显示偏好已变化，请核对当前状态';
    } catch {
      if (reader === this.reader) {
        this.groups = []; this.message = '保存结果待确认，请刷新查看';
      }
    } finally {
      if (reader === this.reader) { this.pending = ''; this.saving = false; }
    }
  }
  @Builder
  private note(label: string) {
    Text(label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      .wordBreak(WordBreak.BREAK_ALL).width('100%')
  }
  @Builder
  private application(group: ApplicationGroup) {
    Column({ space: 4 }) {
      Row({ space: PageMetrics.control }) {
        Image($rawfile('generated/client-icons/' + group.family + '.png'))
          .width(28).height(28).objectFit(ImageFit.Contain).accessibilityLevel('no')
        Column({ space: 4 }) {
          Text(group.name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight)
            .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
          if (group.entries.length === 1) {
            Text(group.summary()).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL).width('100%')
          }
          if (this.pending === group.id) { this.note('正在保存') }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (group.visible !== null) {
          Toggle({ type: ToggleType.Switch, isOn: this.pending === group.id ? !group.visible : group.visible === true })
            .selectedColor($r('app.color.accent')).enabled(!this.busy && !this.saving)
            .accessibilityText('在侧栏显示' + group.name + '图标')
            .onChange((value: boolean) => { this.toggle(group, value); })
        }
      }.width('100%').constraintSize({ minHeight: 48 })
      if (group.entries.length > 1) {
        ForEach(group.entries, (entry: ApplicationEntry) => {
          Text(entry.name + ' · ' + entry.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL).width('100%').padding({ left: 40 })
        }, (entry: ApplicationEntry) => JSON.stringify([entry.id, entry.name, entry.detail]))
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: PageMetrics.pair, bottom: PageMetrics.pair })
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      this.note('只有已启用且允许显示的应用才能在侧栏切换。应用接入和实例请在电脑网关管理。')
      ForEach(this.groups, (group: ApplicationGroup) => {
        this.application(group)
      }, (group: ApplicationGroup) => JSON.stringify([group.id, group.name, group.visible, group.entries]))
      if (this.message) {
        Text(this.message).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
          .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL).width('100%')
      }
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
        if (this.online) {
          ActionButton({ label: '刷新状态', secondary: true, available: !this.busy && !this.saving, action: () => this.refresh() })
        }

      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
