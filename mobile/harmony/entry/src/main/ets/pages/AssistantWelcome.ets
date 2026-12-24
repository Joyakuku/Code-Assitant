import { BrandHeading, SurfaceMessage } from './VisualFrame';
import { LengthMetrics } from '@kit.ArkUI';
import { TypeScale, PageMetrics } from './TypeScale';
import { ActionButton } from './ActionButton';

@Component
export struct AssistantWelcome {
  @Prop ready: boolean;
  @Prop name: string;
  @Prop error: string;
  @Prop canRecover: boolean = false;
  recover: () => void = () => {};
  connect: () => void = () => {};
  retry: () => void = () => {};
  choose: () => void = () => {};
  records: () => void = () => {};
  diagnostics: () => void = () => {};

  build() {
    Scroll() {
      Column({ space: PageMetrics.group }) {
        BrandHeading()
        if (this.error) {
          Column({ space: PageMetrics.pair }) {
            if (this.name) {
              Text(this.name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight)
                .fontColor($r('app.color.ink')).textAlign(TextAlign.Center).wordBreak(WordBreak.BREAK_WORD)
            }
            Text(this.error).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
              .fontColor($r('app.color.danger')).wordBreak(WordBreak.BREAK_WORD).textAlign(TextAlign.Center)
          }.width('100%')
          Column({ space: PageMetrics.pair }) {
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center,
              space: { main: LengthMetrics.vp(PageMetrics.control), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
              ActionButton({ label: '重试', prominent: true, action: this.retry })
              if (this.ready) {
                ActionButton({ label: '切换电脑', secondary: true, action: this.choose })
              }
            }.width('100%')
            if (this.canRecover && this.ready) {
              ActionButton({ label: '保留旧身份并重新授权', secondary: true, action: this.recover })
            }
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center,
              space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
              if (this.ready) {
                ActionButton({ label: '查看离线记录', secondary: true, quiet: true, action: this.records })
              }
              ActionButton({ label: '本次运行耗时', secondary: true, quiet: true, action: this.diagnostics })
            }.width('100%')
          }.width('100%').margin({ top: PageMetrics.pair })
        } else if (!this.ready || this.name) {
          SurfaceMessage({ loading: true, message: this.name ? '正在连接 ' + this.name : '正在准备' })
        } else {
          ActionButton({ label: '连接电脑', prominent: true, symbol: $r('sys.symbol.link'), action: this.connect }).margin({ top: PageMetrics.control })
        }
      }.width('100%').constraintSize({ maxWidth: PageMetrics.form }).padding(PageMetrics.inset)
    }.width('100%').height('100%').padding({ bottom: '6%' })
    .backgroundColor($r('app.color.paper'))
  }
}
