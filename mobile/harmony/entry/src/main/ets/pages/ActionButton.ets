import { Motion } from './Motion';
import { reducedMotion } from './MessageArrival';
import { TypeScale, PageMetrics } from './TypeScale';

// Allow the label to determine height, including system font scaling.
@Component
export struct ActionButton {
  @State private pressed: boolean = false;
  @Prop label: string;
  @Prop symbol: Resource | null = null;
  @Prop focusKey: string = '';
  @Prop prominent: boolean = false;
  @Prop secondary: boolean = false;
  @Prop quiet: boolean = false;
  @Prop danger: boolean = false;
  @Prop available: boolean = true;
  action: () => void = () => {};

  private foreground(): Resource {
    if (this.danger) { return $r('app.color.danger'); }
    return this.secondary || this.quiet ? $r('app.color.ink') : $r('app.color.on_accent');
  }

  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.pair }) {
        if (this.symbol) {
          SymbolGlyph(this.symbol).fontSize(TypeScale.icon).fontColor([this.foreground()])
            .accessibilityLevel('no')
        }
        Text(this.label).fontSize(TypeScale.body).lineHeight(TypeScale.compactLine)
          .fontWeight(TypeScale.bodyWeight).fontColor(this.foreground())
          .wordBreak(WordBreak.BREAK_ALL).textAlign(TextAlign.Center).flexShrink(1)
      }.constraintSize({ maxWidth: '100%' })
    }
    .backgroundColor(this.danger || this.quiet ? Color.Transparent : (this.secondary ? $r('app.color.panel') : $r('app.color.accent')))
    .borderRadius(PageMetrics.corner)
    .padding({ left: this.prominent ? PageMetrics.touch : this.quiet ? PageMetrics.control : PageMetrics.group,
      right: this.prominent ? PageMetrics.touch : this.quiet ? PageMetrics.control : PageMetrics.group, top: PageMetrics.pair, bottom: PageMetrics.pair })
    .constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch, maxWidth: '100%' })
    .id(this.focusKey || 'assistant-action-' + this.getUniqueId())
    .enabled(this.available).accessibilityText(this.label)
      .scale({ x: this.pressed ? Motion.pressed : 1, y: this.pressed ? Motion.pressed : 1 })
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Move) { return; }
        if (reducedMotion()) { this.pressed = false; return; }
        this.getUIContext().animateTo(Motion.timing(Motion.press), () => {
          this.pressed = event.type === TouchType.Down;
        });
      })
    .onClick(() => { if (this.available) { this.action(); } })
  }
}


// Icon-only actions always expose their full name to keyboards and screen readers.
@Component
export struct ReadingAction {
  @State private pressed: boolean = false;
  @Prop label: string;
  @Prop icon: Resource;
  @Prop spinning: boolean = false;
  @Prop available: boolean = true;
  @Prop caption: string = '';
  @Prop quiet: boolean = false;
  action: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.small }) {
        if (this.spinning && !reducedMotion()) {
          LoadingProgress().size({ width: TypeScale.icon, height: TypeScale.icon }).color($r('app.color.accent')).accessibilityText('刷新中')
        } else {
          SymbolGlyph(this.icon).fontSize(this.quiet || this.caption ? TypeScale.inlineIcon : TypeScale.icon)
            .fontColor([this.quiet || this.caption ? $r('app.color.subtle') : $r('app.color.ink')])
            .accessibilityLevel('no')
        }
        if (this.caption) {
          Text(this.caption).fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine).fontColor($r('app.color.subtle'))
            .wordBreak(WordBreak.BREAK_ALL).flexShrink(1)
        }
      }.constraintSize({ maxWidth: '100%' })
    }.backgroundColor(Color.Transparent).borderRadius(PageMetrics.corner)
      .padding({ left: PageMetrics.pair, right: PageMetrics.pair, top: PageMetrics.pair, bottom: PageMetrics.pair })
      .constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch, maxWidth: '100%' })
      .enabled(this.available).accessibilityText(this.label)
      .scale({ x: this.pressed ? Motion.pressed : 1, y: this.pressed ? Motion.pressed : 1 })
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Move) { return; }
        if (reducedMotion()) { this.pressed = false; return; }
        this.getUIContext().animateTo(Motion.timing(Motion.press), () => {
          this.pressed = event.type === TouchType.Down;
        });
      })
      .onClick(() => { if (this.available) { this.action(); } })
  }
}
