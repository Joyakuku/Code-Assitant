import { pasteboard } from '@kit.BasicServicesKit';
import { LengthMetrics } from '@kit.ArkUI';
import { GatewayHttp } from '../services/GatewayHttp';
import { ReadingMetrics } from '../services/ReadingMetrics';
import { ActionButton } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct DiagnosticPanel {
  metrics: ReadingMetrics | null = null;
  alerts: () => string = () => '';
  openSettings?: () => void;
  @Prop embedded: boolean = false;
  @State tab: number = 0;
  @State level: number = 0;
  @State content: string = '';
  @State recovery: string = '';
  @State summary: string = '';
  aboutToAppear(): void { this.refresh(); }
  private refresh(): void {
    this.level = GatewayHttp.diagnosticLevel();
    this.recovery = this.metrics?.recovery() || '';
    const requests = GatewayHttp.summary();
    this.summary = this.recovery + (this.recovery && requests ? '\n' : '') + requests;
    if (this.tab === 2) { this.content = this.alerts() || '本次运行暂无任务提醒'; }
    else if (this.tab === 1) {
      const traffic = GatewayHttp.traffic();
      this.content = GatewayHttp.report() + (traffic ? '\n' + traffic : '');
    } else { this.content = this.metrics?.report() || '暂无运行耗时记录'; }
  }
  private async copySummary(): Promise<void> {
    if (!this.summary) { return; }
    const prompt = this.getUIContext().getPromptAction();
    try {
      await pasteboard.getSystemPasteboard().setData(
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.summary));
      prompt.showToast({ message: '已复制脱敏摘要' });
    } catch { prompt.showToast({ message: '未能复制摘要，请重试' }); }
  }
  @Builder
  private options() {
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.small) } }) {
      ForEach(['操作耗时', '网络诊断', '任务提醒记录'], (label: string, index: number) => {
        ActionButton({ label: label, compact: true, secondary: true, quiet: this.tab !== index,
          action: () => { this.tab = index; this.refresh(); } })
      })
    }.width('100%')
    if (this.tab === 1) {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.small) } }) {
        ForEach(['关闭并清空', '轻量', '详细'], (label: string, level: number) => {
          ActionButton({ label: label, compact: true, secondary: true, quiet: this.level !== level,
            action: () => { GatewayHttp.diagnostics(level); this.refresh(); } })
        })
      }.width('100%')
    }
    Text(this.tab === 2 ? '仅本次运行 · 不记录消息内容。提交系统不代表已读。' : this.tab === 1 ?
      '保留最近 96 条请求。详细档另列最近 30 秒的接收字节，切档清空。' :
      '每次操作独立计时。仅保留最近 96 个节点，退出进程后清除。连接、读取与发送权限分别核对。')
      .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
    if (this.tab === 0 && this.recovery) {
      Text(this.recovery).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontFeature('"tnum" on')
        .fontColor($r('app.color.ink')).width('100%')
    }
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.small) } }) {
      if (this.tab !== 2) {
        ActionButton({ label: '复制脱敏摘要', compact: true, quiet: true, available: !!this.summary,
          action: () => { this.copySummary(); } })
      }
      if (this.tab === 0) {
        ActionButton({ label: '清除耗时', compact: true, quiet: true,
          action: () => { this.metrics?.clear(); this.refresh(); } })
      } else if (this.tab === 2 && this.openSettings) {
        ActionButton({ label: '通知设置', compact: true, quiet: true, action: () => this.openSettings?.() })
      }
      ActionButton({ label: this.tab === 0 ? '刷新耗时' : '刷新记录', compact: true, secondary: true,
        action: () => this.refresh() })
    }.width('100%')
    Text(this.content).fontFamily(this.tab === 2 ? 'sans-serif' : 'monospace')
      .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.ink'))
      .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice).width('100%')
  }
  build() {
    if (this.embedded) {
      Column({ space: PageMetrics.pair }) { this.options() }.width('100%')
    } else {
      Scroll() {
        Column({ space: PageMetrics.pair }) { this.options() }
          .width('100%').constraintSize({ maxWidth: PageMetrics.column }).padding(PageMetrics.inset)
      }.width('100%').height('100%').align(Alignment.Top)
    }
  }
}
