import { ComposerSheetTitle } from './ComposerControls';
import { PageMetrics, TypeScale } from './TypeScale';

// Selection stays local to the sheet until one explicit tap. Only a fresh
// read of the preference store changes the checkmark or the row detail.
@Component
export struct DisplayOption {
  @Prop title: string;
  @Prop icon: Resource;
  @Prop value: string = '';
  @Prop choices: string[] = [];
  @Prop labels: string[] = [];
  @Prop available: boolean = true;
  changed: (value: string) => void = () => {};
  @State opened: boolean = false;
  private expected: string = '';

  private detail(): string {
    const index = this.choices.indexOf(this.value);
    if (index >= 0) { return this.labels[index]; }
    return this.value && /^\d{2}$/.test(this.value) ? this.value + ' fp' : '待核对';
  }

  private choose(value: string): void {
    if (!this.opened) { return; }
    this.opened = false;
    if (this.available && this.expected === this.value && value !== this.value && this.choices.includes(value)) {
      this.changed(value);
    }
  }

  @Builder
  private menu() {
    Column() {
      ComposerSheetTitle({ title: this.title, close: () => { this.opened = false; } })
      ForEach(this.choices, (value: string, index: number) => {
        Button({ type: ButtonType.Normal }) {
          Row({ space: PageMetrics.pair }) {
            Text(this.labels[index]).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
              .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).layoutWeight(1)
            if (this.value === value) {
              SymbolGlyph($r('sys.symbol.checkmark')).fontSize(18)
                .fontColor([$r('app.color.accent')]).accessibilityLevel('no')
            }
          }.width('100%')
        }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).borderRadius(PageMetrics.corner)
          .backgroundColor(Color.Transparent).enabled(this.available)
          .accessibilitySelected(this.value === value)
          .accessibilityText(this.labels[index] + (this.value === value ? '，已选' : ''))
          .onClick(() => this.choose(value))
      }, (value: string) => value)
    }.width('100%').padding({ left: PageMetrics.inset, right: PageMetrics.inset, bottom: PageMetrics.inset })
  }

  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        SymbolGlyph(this.icon).fontSize(18).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        Column() {
          Text(this.title).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
            .wordBreak(WordBreak.BREAK_ALL)
          if (this.choices.length) {
            Text(this.detail()).fontSize(13).lineHeight('21fp').fontColor($r('app.color.subtle'))
              .wordBreak(WordBreak.BREAK_ALL)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13)
          .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: this.choices.length ? 59 : 51 }).borderRadius(PageMetrics.corner)
      .backgroundColor(Color.Transparent).padding({ left: 3, right: 3 }).enabled(this.available)
      .accessibilityText(this.title + (this.choices.length ? '，' + this.detail() : ''))
      .onClick(() => {
        if (!this.available || this.opened) { return; }
        if (!this.choices.length) { this.changed(''); return; }
        this.expected = this.value;
        this.opened = true;
      })
      .bindSheet(this.opened, this.menu(), {
        height: SheetSize.FIT_CONTENT, showClose: false, dragBar: true, backgroundColor: $r('app.color.paper'),
        onWillDismiss: (request: DismissSheetAction) => { this.opened = false; request.dismiss(); }
      })
  }
}

@Component
export struct DisplayToggle {
  @Prop title: string;
  @Prop value: string = '';
  @Prop available: boolean = true;
  changed: (value: string) => void = () => {};
  private known(): boolean { return this.value === 'on' || this.value === 'off'; }

  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.pair }) {
        Text(this.title).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
          .wordBreak(WordBreak.BREAK_ALL).layoutWeight(1)
        if (this.known()) {
          Checkbox().shape(CheckBoxShape.ROUNDED_SQUARE).select(this.value === 'on').selectedColor($r('app.color.accent'))
            .height(21).width(21).margin(0).hitTestBehavior(HitTestMode.None).focusable(false).accessibilityLevel('no')
        } else {
          Text('待核对').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
        }
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: 52 }).borderRadius(PageMetrics.corner)
      .backgroundColor(Color.Transparent).padding({ left: 3, right: 3 }).enabled(this.available && this.known())
      .accessibilitySelected(this.value === 'on')
      .accessibilityText(this.title + (this.value === 'on' ? '，已启用' : this.value === 'off' ? '，已关闭' : '，待核对'))
      .onClick(() => {
        if (this.available && this.known()) { this.changed(this.value === 'on' ? 'off' : 'on'); }
      })
  }
}
