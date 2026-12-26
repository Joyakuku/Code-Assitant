import { curves } from '@kit.ArkUI';
import { AgentNotice } from '../services/AgentNotice';
import { reducedMotion } from './MessageArrival';
import { TypeScale, PageMetrics } from './TypeScale';

// The action row owns this short-lived presentation. Its clock is independent
// of scrolling, refresh, composer height and the receipt tracker.
@Component
export struct AgentCapsule {
  @Prop @Watch('schedule') revision: number = 0;
  @Prop events: AgentNotice[] = [];
  open: (revision: number) => void = () => {};
  dismiss: (revision: number) => void = () => {};
  @State private phase: number = 0;
  private timer: number = -1;
  private live: boolean = false;
  private animated: boolean = false;
  private enteredAt: number = 0;
  aboutToAppear(): void {
    this.live = true; this.animated = !reducedMotion();
    if (!this.animated) { this.phase = 1; }
  }
  aboutToDisappear(): void {
    this.live = false; clearTimeout(this.timer);
  }
  private enter(): void {
    if (!this.live || this.enteredAt) { return; }
    if (!this.animated) { this.enteredAt = Date.now(); this.schedule(); return; }
    this.getUIContext().animateTo({ duration: 240, curve: curves.cubicBezierCurve(0.2, 0.78, 0.19, 1),
      onFinish: () => {
        if (this.live) { this.enteredAt = Date.now(); this.schedule(); }
      } }, () => { this.phase = 1; });
  }
  private schedule(): void {
    clearTimeout(this.timer);
    if (!this.live || !this.enteredAt) { return; }
    if (this.phase === 2) { this.phase = 1; }
    const revision = this.revision;
    this.timer = setTimeout(() => {
      if (!this.live || this.revision !== revision) { return; }
      if (!this.animated) { this.dismiss(revision); return; }
      this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut, onFinish: () => {
        if (this.live && this.revision === revision) { this.dismiss(revision); }
      } }, () => { this.phase = 2; });
    }, 2000);
  }
  private failed(): number { return this.events.filter((event: AgentNotice) => event.failed).length; }
  private all(state: string): boolean {
    return this.events.every((event: AgentNotice) => event.state === state);
  }
  private label(): string {
    const n = this.events.length, failed = this.failed();
    if (this.all('started')) { return n === 1 ? '已启动子智能体' : '已启动 ' + n + ' 个子智能体'; }
    if (this.all('interacted')) { return n === 1 ? '与子智能体协作' : '与 ' + n + ' 个子智能体协作'; }
    if (this.all('interrupted')) { return n === 1 ? '子智能体已停止' : n + ' 个子智能体已停止'; }
    if (this.all('completed')) { return n === 1 ? '子智能体已完成' : n + ' 个子智能体已完成'; }
    if (failed === n) { return n === 1 ? '子智能体执行失败' : n + ' 个子智能体失败'; }
    if (failed && this.events.every((event: AgentNotice) => event.failed || event.state === 'completed')) {
      return (n - failed) + ' 个完成，' + failed + ' 个失败';
    }
    return n + ' 个子智能体有更新' + (failed ? '，' + failed + ' 个失败' : '');
  }
  private name(): string { return this.events.length === 1 ? this.events[0].name : ''; }
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 7 }) {
        SymbolGlyph(this.failed() ? $r('sys.symbol.exclamationmark_circle') :
          this.all('completed') ? $r('sys.symbol.checkmark_circle_fill') :
          this.all('interrupted') ? $r('sys.symbol.stop_circle') : $r('sys.symbol.person_2'))
          .fontSize(21).fontColor([this.failed() ? $r('app.color.danger') :
            this.all('completed') ? $r('app.color.diff_add') : $r('app.color.subtle')]).accessibilityLevel('no')
        Text() {
          Span(this.label()).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
          if (this.name()) {
            Span('  │  ').fontColor($r('app.color.separator'))
            Span(this.name()).fontColor($r('app.color.subtle'))
          }
        }.fontSize(TypeScale.caption).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
      }.constraintSize({ minHeight: 37, maxWidth: 305 }).padding({ left: 9, right: 13, top: 6, bottom: 6 })
        .backgroundColor($r('app.color.paper')).borderRadius(99)
        .border({ width: 0.5, color: $r('app.color.separator') })
        .shadow({ radius: 12, offsetY: 3, color: '#16000000' })
    }.id('reading-agent-capsule').padding(0).backgroundColor(Color.Transparent).constraintSize({ minHeight: PageMetrics.touch })
      .accessibilityText(this.label() + (this.name() ? '，' + this.name() : ''))
      .opacity(this.phase === 1 ? 1 : 0)
      .translate({ x: this.phase === 0 ? 42 : this.phase === 2 ? 9 : 0, y: this.phase === 0 ? 5 : this.phase === 2 ? -6 : 0 })
      .scale({ x: this.phase === 0 ? 0.93 : this.phase === 2 ? 0.98 : 1,
        y: this.phase === 0 ? 0.93 : this.phase === 2 ? 0.98 : 1 })
      .onAppear(() => this.enter()).onClick(() => { if (this.live && this.phase === 1) { this.open(this.revision); } })
  }
}
