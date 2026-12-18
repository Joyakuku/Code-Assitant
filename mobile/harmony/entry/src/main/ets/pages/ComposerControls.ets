import { Motion } from './Motion';
import { PageMetrics, TypeScale } from './TypeScale';

// The visual label can wrap independently of its 48 vp touch target.
@Component
export struct ComposerChoice {
  @Prop text: string = '';
  @Prop label: string = '';
  @Prop available: boolean = true;
  @Prop selected: boolean = false;
  @Prop compactModel: boolean = false;
  action: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.small }) {
        Text(this.text).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
          .maxLines(this.compactModel ? 1 : undefined)
          .textOverflow({ overflow: this.compactModel ? TextOverflow.Ellipsis : TextOverflow.Clip })
          .ellipsisMode(EllipsisMode.CENTER)
          .fontWeight(TypeScale.bodyWeight).wordBreak(WordBreak.BREAK_ALL).flexShrink(1)
          .fontColor(this.selected ? $r('app.color.accent') : $r('app.color.ink'))
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(12)
          .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
      }.constraintSize({ maxWidth: '100%' })
    }.constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch,
      maxWidth: this.compactModel ? '35%' : '100%' })
      .padding({ left: PageMetrics.pair, right: PageMetrics.pair, top: PageMetrics.small, bottom: PageMetrics.small })
      .borderRadius(PageMetrics.corner).backgroundColor(this.selected ? $r('app.color.selection') : Color.Transparent)
      .animation(Motion.timing(Motion.selection)).enabled(this.available)
      .accessibilityText(this.label + '，' + this.text).onClick(() => { if (this.available) { this.action(); } })
  }
}

@Component
export struct ComposerSheetTitle {
  @Prop title: string = '';
  @Prop available: boolean = true;
  close: () => void = () => {};
  build() {
    Row({ space: PageMetrics.pair }) {
      Text(this.title).fontSize(TypeScale.conversationTitle).lineHeight(TypeScale.headerLine).fontWeight(TypeScale.bodyWeight)
        .fontColor($r('app.color.ink')).layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.xmark')).fontSize(TypeScale.inlineIcon)
          .fontColor([$r('app.color.ink')]).accessibilityLevel('no')
      }.width(PageMetrics.touch).height(PageMetrics.touch).backgroundColor(Color.Transparent)
        .enabled(this.available).accessibilityText('关闭' + this.title).onClick(() => this.close())
    }.width('100%').constraintSize({ minHeight: PageMetrics.bar })
  }
}

@Component
export struct ComposerSend {
  @Prop available: boolean = true;
  action: () => void = () => {};
  build() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.arrow_up')).fontSize(TypeScale.icon)
        .fontColor([this.available ? $r('app.color.paper') : $r('app.color.subtle')]).accessibilityLevel('no')
    }.width(PageMetrics.touch).height(PageMetrics.touch)
      .backgroundColor(this.available ? $r('app.color.ink') : $r('app.color.separator'))
      .animation(Motion.timing(Motion.selection)).enabled(this.available).accessibilityText('发送').onClick(() => { if (this.available) { this.action(); } })
  }
}
