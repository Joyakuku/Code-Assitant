import { NativePreferences } from '../services/NativePreferences';
import { PageMetrics, TypeScale } from './TypeScale';
import { ActionButton } from './ActionButton';

// Accessible even when the online workspace fails to start. There is no
// Web bridge to these controls and no active reader behind this panel.
@Component
export struct RecoveryPanel {
  prefs: NativePreferences = new NativePreferences();
  @Link saving: boolean;
  @State expanded: boolean = false;
  @State message: string = '';
  @State pending: string = '';
  @State choices: Record<string, boolean> = {};
  @State unavailable: string[] = [];
  private active: boolean = false;
  private generation: number = 0;

  aboutToAppear(): void { this.active = true; this.load(); }
  aboutToDisappear(): void {
    this.active = false; this.generation++; this.saving = false; this.pending = '';
  }
  private load(): void {
    this.unavailable = ['preview', 'delta', 'compose'].filter((name: string) => this.prefs.recoveryUnconfirmed(name));
    this.choices = { 'preview': this.prefs.enabled('preview'), 'delta': this.prefs.enabled('delta'),
      'compose': this.prefs.enabled('compose') };
  }
  private async change(key: string, enabled: boolean): Promise<void> {
    if (!this.active || !this.expanded || this.saving || this.unavailable.includes(key) ||
        this.choices[key] !== !enabled) { return; }
    const generation = ++this.generation;
    this.saving = true; this.pending = key; this.message = '正在保存';
    try {
      await this.prefs.setEnabled(key, !enabled, enabled);
      if (this.active && generation === this.generation) { this.message = '已在本机保存'; }
    } catch (error) {
      if (this.active && generation === this.generation) { this.message = (error as Error).message; }
    } finally {
      if (this.active && generation === this.generation) { this.load(); this.pending = ''; this.saving = false; }
    }
  }
  @Builder
  private control(key: string, label: string, detail: string) {
    Row({ space: PageMetrics.control }) {
      Column({ space: 4 }) {
        Text(label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
        Text(this.unavailable.includes(key) ? '保存结果待确认，本次运行已停用。下次启动后请核对。' : detail)
          .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          .wordBreak(WordBreak.BREAK_ALL)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Toggle({ type: ToggleType.Switch, isOn: this.pending === key ? !this.choices[key] : this.choices[key] })
        .selectedColor($r('app.color.accent')).enabled(!this.saving && !this.unavailable.includes(key))
        .accessibilityText(label + '，' + (this.unavailable.includes(key) ? '保存结果待确认，本次运行已停用' : detail))
        .onChange((enabled: boolean) => { this.change(key, enabled); })
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ top: PageMetrics.pair, bottom: PageMetrics.pair })
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      ActionButton({ label: this.expanded ? '收起故障排查' : '原生功能故障排查', secondary: true,
        available: !this.saving, action: () => { this.expanded = !this.expanded; } })
      if (this.expanded) {
        Text('仅影响本机。变更不会清除草稿、授权或历史记录。')
          .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        this.control('preview', '启动时预览本机记录', '启动方式为“最近活动的对话”时，核验电脑和会话后，可先显示同一对话的本机只读记录。')
        this.control('delta', '增量读取对话', '下次打开在线目录生效。关闭后每次重新读取完整的最近一页。')
        this.control('compose', '原生在线聊天操作', '下次打开在线目录生效。关闭后，主聊和侧聊的发送、审批、停止以及终端将停用。文件和 Git 操作不受影响。')
        if (this.message) {
          Text(this.message).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
