import { NativePreferences } from '../services/NativePreferences';
import { PageMetrics, TypeScale } from './TypeScale';
import { ActionButton } from './ActionButton';
import { DisplayToggle, DisplayOption } from './DisplayPreference';

// Accessible even when the online workspace fails to start. There is no
// Web bridge to these controls and no active reader behind this panel.
@Component
export struct RecoveryPanel {
  prefs: NativePreferences = new NativePreferences();
  @Link saving: boolean;
  @Prop compact: boolean = false;
  @State expanded: boolean = false;
  @State mode: string = '';
  @State message: string = '';
  @State pending: string = '';
  @State choices: Record<string, boolean> = {};
  @State unavailable: string[] = [];
  private active: boolean = false;
  private generation: number = 0;

  aboutToAppear(): void { this.active = true; this.expanded = this.compact || this.expanded; this.load(); }
  aboutToDisappear(): void {
    this.active = false; this.generation++; this.saving = false; this.pending = '';
  }
  private load(): void {
    this.mode = this.compact ? this.prefs.backgroundMode() : '';
    this.unavailable = ['connect', 'preview', 'delta', 'compose'].filter((name: string) => this.prefs.recoveryUnconfirmed(name));
    this.choices = { 'connect': this.prefs.enabled('connect'), 'preview': this.prefs.enabled('preview'), 'delta': this.prefs.enabled('delta'),
      'compose': this.prefs.enabled('compose') };
  }
  private async changeBackground(next: string): Promise<void> {
    if (!this.active || !this.compact || this.saving || !this.mode || this.mode === next) { return; }
    const generation = ++this.generation;
    this.saving = true; this.message = '';
    try {
      await this.prefs.setBackgroundMode(this.mode, next);
      if (this.active && this.generation === generation && next !== 'off') {
        this.message = '后台联网仍需系统允许，恢复后会重新核对电脑和会话。';
      }
    } catch (e) {
      if (this.active && this.generation === generation) { this.message = (e as Error).message || '设置未确认'; }
    } finally {
      if (this.active && this.generation === generation) { this.load(); this.saving = false; }
    }
  }
  private async restore(): Promise<void> {
    if (!this.active || this.saving || !this.expanded || this.unavailable.some((name: string) => name !== 'connect')) { return; }
    const generation = this.generation, expected = this.choices;
    const yes = await this.getUIContext().getPromptAction().showDialog({
      title: '恢复默认设置？',
      message: '仅重置本机的启动预览、增量读取和在线聊天操作。下次连接生效，保留电脑、授权、历史和草稿。',
      buttons: [{ text: '取消', color: $r('app.color.subtle') }, { text: '恢复默认', color: $r('app.color.accent') }]
    }).then(result => result.index === 1).catch(() => false);
    if (!yes || this.saving || !this.active || !this.expanded || this.generation !== generation) { return; }
    this.saving = true;
    try {
      await this.prefs.resetRecovery(expected);
      if (this.active && this.generation === generation) { this.message = '已恢复本机默认设置'; }
    } catch (error) {
      if (this.active && this.generation === generation) { this.message = (error as Error).message || '保存未确认，请重新核对'; }
    } finally {
      if (this.active && this.generation === generation) { this.load(); this.saving = false; }
    }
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
        if (!this.compact || this.unavailable.includes(key)) {
          Text(this.unavailable.includes(key) ? '保存结果待确认，本次运行已停用。下次启动后请核对。' : detail)
            .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Toggle({ type: ToggleType.Switch, isOn: this.pending === key ? !this.choices[key] : this.choices[key] })
        .selectedColor($r('app.color.accent')).enabled(!this.saving && !this.unavailable.includes(key))
        .accessibilityText(label + '，' + (this.unavailable.includes(key) ? '保存结果待确认，本次运行已停用' : detail))
        .onChange((enabled: boolean) => { this.change(key, enabled); })
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ top: PageMetrics.pair, bottom: PageMetrics.pair })
  }
  @Builder
  private option(name: string, label: string) {
    DisplayToggle({ title: label, value: this.unavailable.includes(name) ? '' : this.choices[name] ? 'on' : 'off',
      available: !this.saving && !this.unavailable.includes(name),
      changed: (value: string) => { this.change(name, value === 'on'); } })
  }
  build() {
    Column({ space: this.compact ? 0 : PageMetrics.pair }) {
      if (!this.compact) {
        ActionButton({ label: this.expanded ? '收起故障排查' : '原生功能故障排查', secondary: true,
          available: !this.saving, action: () => { this.expanded = !this.expanded; } })
      }
      if (this.expanded) {
        if (this.compact) {
          this.option('connect', '启动时连接上次的电脑')
          this.option('preview', '启动时预览本机记录')
          this.option('delta', '允许增量读取对话')
          this.option('compose', '在线聊天操作')
          DisplayOption({ title: '后台保持', icon: $r('sys.symbol.moon'), value: this.mode,
            choices: ['off', 'smart', 'always'], labels: ['关闭', '智能保持', '持续保持'],
            available: !!this.mode && !this.saving, changed: (mode: string) => { this.changeBackground(mode); } })
        } else {
          Text('仅影响本机。变更不会清除草稿、授权或历史记录。')
            .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          this.control('preview', '启动时预览本机记录', '启动方式为“最近活动的对话”时，核验电脑和会话后，可先显示同一对话的本机只读记录。')
          this.control('delta', '增量读取对话', '下次打开在线目录生效。关闭后每次重新读取完整的最近一页。')
          this.control('compose', '原生在线聊天操作', '下次打开在线目录生效。关闭后，主聊和侧聊的发送、审批、停止以及终端将停用。文件和 Git 操作不受影响。')
          ActionButton({ label: '恢复默认设置', secondary: true, quiet: true,
            available: !this.saving && !this.unavailable.some((name: string) => name !== 'connect'),
            action: () => { this.restore(); } })
        }
        if (this.message) {
          Text(this.message).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
