import { LengthMetrics } from '@kit.ArkUI';
import { OnlineReader } from '../services/OnlineReader';
import { DeliverySettings, DeliveryChannel } from '../services/DeliverySettings';
import { WorkspacePreferences } from '../services/WorkspacePreferences';
import { ActionButton } from './ActionButton';
import { TypeScale, PageMetrics } from './TypeScale';

@Component
export struct DeliveryPanel {
  online: OnlineReader | null = null;
  preferences: WorkspacePreferences | null = null;
  manage: (channel: string) => void = () => {};
  reject: () => void = () => {};
  @Link saving: boolean;
  @Prop localBusy: boolean = false;
  @State data: DeliverySettings | null = null;
  @State expanded: string = '';
  @State busy: boolean = false;
  @State changed: string = '';
  @State message: string = '';
  @State pendingReview: boolean = false;
  private reader: OnlineReader | null = null;
  aboutToAppear(): void {
    this.reader = this.online?.projectReader() || null;
    this.refresh();
  }
  aboutToDisappear(): void {
    this.reader?.cancel(); this.reader = null;
    // Do not update the parent link during component destruction. The
    // parent cannot navigate while saving, and interruptions remove it too.
  }
  private async refresh(key: string = '', enabled: boolean = false): Promise<void> {
    const reader = this.reader, prior = key ? this.data : null;
    if (!reader) { this.message = '暂时无法读取通知设置，请重新连接'; return; }
    if (this.busy || this.saving || (key && (this.localBusy || !prior || prior.state(key) !== !enabled))) { return; }
    this.busy = true; this.saving = !!key; this.changed = key;
    this.message = key ? '正在保存' : '正在读取通知设置';
    const current = (): boolean => this.reader === reader;
    try {
      const next = await reader.delivery(() => {
        if (current()) { this.data = null; this.reject(); }
      }, async () => current() && !!this.preferences && await this.preferences.deliveryIdle() && current(),
        prior, key, enabled);
      if (!current()) { return; }
      this.data = next; this.pendingReview = false; this.message = key ? '已在网关保存' : '';
      if (!next.channels.some((item: DeliveryChannel) => item.id === this.expanded)) { this.expanded = ''; }
    } catch (error) {
      if (current()) {
        this.data = null; this.expanded = '';
        const message = (error as Error)?.message || '';
        if (key) { this.pendingReview = !message || message.includes('待确认'); }
        this.message = this.pendingReview ? '保存结果待确认，请刷新通知设置核对。' :
          (!key && reader.settingsIssue) || message || '暂时无法读取通知设置，请刷新重试';
      }
    } finally {
      if (current()) { this.busy = false; this.saving = false; this.changed = ''; }
    }
  }
  private channelState(item: DeliveryChannel): string {
    if (!item.configured) { return '未配置'; }
    if (!item.enabled) { return '已关闭'; }
    return this.data?.flags['thirdPartyEnabled'] ? '已开启' : '已开启，网关已暂停投递';
  }
  @Builder
  private heading(label: string) {
    Text(label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
      .margin({ top: PageMetrics.control }).wordBreak(WordBreak.BREAK_ALL)
  }
  @Builder
  private note(text: string) {
    Text(text).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      .wordBreak(WordBreak.BREAK_ALL).width('100%')
  }
  @Builder
  private setting(key: string, title: string, detail: string = '') {
    Row({ space: PageMetrics.control }) {
      Column({ space: 4 }) {
        Text(title).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
        if (detail) { this.note(detail) }
        if (this.changed === key) { this.note('正在保存') }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Toggle({ type: ToggleType.Switch, isOn: this.changed === key ? !this.data?.state(key) : this.data?.state(key) === true })
        .enabled(!this.busy && !this.localBusy).selectedColor($r('app.color.accent'))
        .accessibilityText(title + (detail ? '，' + detail : '') + (this.changed === key ? '，正在保存' : ''))
        .onChange((checked: boolean) => { this.refresh(key, checked); })
    }.width('100%').constraintSize({ minHeight: 48 })
  }
  @Builder
  private channel(item: DeliveryChannel) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.control }) {
        Column({ space: 4 }) {
          Text(item.title).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
          // The global delivery switch can change without changing a channel's key.
          Text(this.channelState(item)).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL).width('100%')
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Text(this.expanded === item.id ? '⌃' : '⌄').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
          .fontColor($r('app.color.subtle')).accessibilityLevel('no')
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: 48 }).backgroundColor(Color.Transparent)
      .padding({ top: PageMetrics.pair, bottom: PageMetrics.pair }).enabled(!this.busy)
      .accessibilityText((this.expanded === item.id ? '收起' : '展开') + item.title + '，' + this.channelState(item))
      .onClick(() => { this.expanded = this.expanded === item.id ? '' : item.id; })
    if (this.expanded === item.id) {
      if (item.configured) { this.setting(item.id, '启用此渠道', item.title) }
      this.note('渠道地址和密钥需在电脑上配置。')
    }
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      if (this.data) {
        this.heading('全会话默认提醒')
        this.setting('requests', '请求处理')
        this.setting('completion', '运行完毕')
        this.note('单独设置过的会话沿用各自的选择。')
        this.heading('第三方通知')
        this.setting('thirdPartyEnabled', '网关自动投递', '关闭后保留全部渠道配置，本机提醒不受影响。')
        if (!this.data.channels.some((item: DeliveryChannel) => item.configured)) {
          this.note('尚未配置，渠道地址和密钥需在电脑上设置。')
        }
        ForEach(this.data.channels, (item: DeliveryChannel) => {
          this.channel(item)
        }, (item: DeliveryChannel) => item.id + JSON.stringify([item.title, item.configured, item.enabled]))
        this.heading('通知内容')
        this.setting('includeTitle', '包含聊天标题')
        this.setting('includeAnswer', '显示回答预览', '回答片段可能出现在锁屏和第三方服务中。')
        this.setting('securityEnabled', '安全提醒')
        this.setting('addressEnabled', '入口通知')
      }
      if (this.message && !this.saving) {
        Text(this.message).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
          .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL).width('100%')
      }
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
        if (!this.busy && this.online) {
          ActionButton({ label: '刷新通知设置', secondary: true, action: () => { this.refresh(); } })
        }
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
