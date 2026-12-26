import { BrandHeading, SurfaceMessage } from './VisualFrame';
import { LengthMetrics } from '@kit.ArkUI';
import { TypeScale, PageMetrics } from './TypeScale';
import { ActionButton } from './ActionButton';
import { RecoveryPanel } from './RecoveryPanel';
import { NativePreferences } from '../services/NativePreferences';

@Component
export struct AssistantWelcome {
  @BuilderParam computers: () => void;
  @Prop ready: boolean;
  @Prop name: string;
  @Prop error: string;
  @Prop canRecover: boolean = false;
  recover: () => void = () => {};
  retry: () => void = () => {};
  choose: () => void = () => {};
  records: () => void = () => {};
  diagnostics: () => void = () => {};

  prefs: NativePreferences = new NativePreferences();
  @Link saving: boolean;
  @State private troubleshooting: boolean = false;
  @Builder
  private tools() {
    Scroll() {
      Column() {
        Text('故障排查').fontSize(TypeScale.section).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          .padding({ right: 40, bottom: PageMetrics.group })
        RecoveryPanel({ compact: true, prefs: this.prefs, saving: $saving })
        Button({ type: ButtonType.Normal }) {
          Row({ space: PageMetrics.control }) {
            SymbolGlyph($r('sys.symbol.clock')).fontSize(TypeScale.icon).fontColor([$r('app.color.ink')])
            Text('连接诊断').fontColor($r('app.color.ink')).fontSize(TypeScale.body).layoutWeight(1)
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.inlineIcon).fontColor([$r('app.color.subtle')])
          }.width('100%')
        }.width('100%').backgroundColor(Color.Transparent).constraintSize({ minHeight: PageMetrics.touch })
          .enabled(!this.saving).onClick(() => { this.troubleshooting = false; this.diagnostics(); })
      }.padding(PageMetrics.inset).width('100%').alignItems(HorizontalAlign.Start)
    }.width('100%')
  }
  build() {
    Scroll() {
      Column({ space: PageMetrics.group }) {
        if (this.error || !this.ready || this.name) { BrandHeading() }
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
          Row({ space: PageMetrics.pair }) {
            Image($r('app.media.startIcon')).width(34).aspectRatio(1).accessibilityLevel('no')
            Text('Code Assitant').fontSize(TypeScale.body).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.ink')).layoutWeight(1)
            Button({ type: ButtonType.Normal }) {
              SymbolGlyph($r('sys.symbol.gearshape')).fontSize(TypeScale.icon).fontColor([$r('app.color.ink')])
            }.width(PageMetrics.touch).height(PageMetrics.touch).backgroundColor(Color.Transparent)
              .accessibilityText('故障排查').onClick(() => { this.troubleshooting = true; })
              .bindSheet(this.troubleshooting, this.tools(), {
                height: SheetSize.FIT_CONTENT, showClose: true, dragBar: true, backgroundColor: $r('app.color.paper'),
                onWillDismiss: (request: DismissSheetAction) => {
                  if (!this.saving) { this.troubleshooting = false; request.dismiss(); }
                }
              })
          }.width('100%')
          this.computers()
          ActionButton({ label: '离线记录', secondary: true, quiet: true, action: this.records })
        }
      }.width('100%').constraintSize({ maxWidth: PageMetrics.form }).padding(PageMetrics.inset)
    }.width('100%').height('100%').align(Alignment.Top).padding({ bottom: '6%' })
    .backgroundColor($r('app.color.paper'))
  }
}
