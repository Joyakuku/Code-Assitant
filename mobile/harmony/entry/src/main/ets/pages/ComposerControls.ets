import { Motion } from './Motion';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct ComposerGoal {
  @Prop status: string = '';
  @Prop objective: string = '';
  @Prop available: boolean = false;
  action: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.pair }) {
        Row({ space: PageMetrics.small }) {
          Text('目标 · ' + this.status).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.ink')).fontWeight(TypeScale.bodyWeight).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(TypeScale.caption)
            .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        }.constraintSize({ maxWidth: '70%' })
        Text(this.objective).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
          .fontColor($r('app.color.subtle')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
      .padding({ left: PageMetrics.pair, right: PageMetrics.pair })
      .backgroundColor(Color.Transparent).borderRadius(PageMetrics.corner)
      .accessibilityText('管理目标，' + this.status + '，' + this.objective)
      .enabled(this.available).onClick(() => { if (this.available) { this.action(); } })
  }
}

@Component
export struct ComposerQuote {
  @Prop numberLabel: number = 1;
  @Prop text: string = '';
  @Prop expanded: boolean = false;
  @Prop removable: boolean = false;
  toggle: () => void = () => {};
  remove: () => void = () => {};
  @Prop limit: number = 260;
  private summary(): string {
    const snippet = this.text.slice(0, 60).replace(/[\uD800-\uDBFF]$/, '').replace(/\s+/g, ' ').trim();
    return String(this.numberLabel) + ' · ' + snippet + (this.text.length > 60 ? '…' : '');
  }
  build() {
    Column() {
      Row() {
        Button({ type: ButtonType.Normal }) {
          Row({ space: 6 }) {
            Text('”').fontSize(20).fontWeight(FontWeight.Bold).fontColor($r('app.color.subtle'))
              .accessibilityLevel('no').flexShrink(0)
            Text(this.summary()).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.subtle')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .wordBreak(WordBreak.BREAK_ALL).flexShrink(1)
          }
        }.padding({ left: 10, right: 0 }).constraintSize({ minHeight: 36, minWidth: 48 })
          .backgroundColor(Color.Transparent).borderRadius(12).flexShrink(1)
          .accessibilityText((this.expanded ? '收起引用 ' : '查看引用 ') + this.summary())
          .onClick(() => this.toggle())
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(16).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        }.padding(0).width(34).height(36).backgroundColor(Color.Transparent).borderRadius(12).flexShrink(0)
          .accessibilityText('移除引用 ' + this.numberLabel).enabled(this.removable)
          .onClick(() => { if (this.removable) { this.remove(); } })
      }.constraintSize({ maxWidth: this.limit }).borderRadius(14).borderColor($r('app.color.separator'))
        .borderWidth(1).backgroundColor($r('app.color.panel'))
      if (this.expanded) {
        Text(this.text).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
          .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
          .padding({ top: 1, left: PageMetrics.pair, right: PageMetrics.pair, bottom: PageMetrics.pair })
      }
    }.alignItems(HorizontalAlign.Start)
  }
}

// The visual label can wrap independently of its 48 vp touch target.
@Component
export struct ComposerChoice {
  @Prop text: string = '';
  @Prop effort: string = '';
  @Prop label: string = '';
  @Prop available: boolean = true;
  @Prop selected: boolean = false;
  @Prop compactModel: boolean = false;
  @Prop narrow: boolean = false;
  action: () => void = () => {};
  private title(): string {
    return this.effort ? this.text + ' · ' + this.effort : this.text;
  }
  build() {
    if (this.available) {
      Button({ type: ButtonType.Normal }) {
        this.choiceLabel()
      }.constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch,
        maxWidth: this.compactModel ? '43%' : '100%' })
        .padding({ left: this.narrow ? 5 : 6, right: this.narrow ? 5 : 6, top: PageMetrics.small, bottom: PageMetrics.small })
        .borderRadius(PageMetrics.corner).backgroundColor(this.selected ? $r('app.color.selection') : Color.Transparent)
        .animation(Motion.timing(Motion.selection))
        .accessibilityText(this.label + '，' + this.title()).onClick(() => { if (this.available) { this.action(); } })
    } else {
      // A non-interactive label avoids applying Button's disabled alpha on top of its text color.
      Row() {
        this.choiceLabel()
      }.constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch,
        maxWidth: this.compactModel ? '43%' : '100%' })
        .padding({ left: this.narrow ? 5 : 6, right: this.narrow ? 5 : 6, top: PageMetrics.small, bottom: PageMetrics.small })
        .accessibilityGroup(true).accessibilityText(this.label + '，' + this.title() + '，只读')
    }
  }
  @Builder
  private choiceLabel() {
    Row({ space: this.compactModel ? 6 : 4 }) {
      if (this.compactModel && !this.narrow) {
        Image($r('app.media.composer_sliders')).width(18).height(18).fillColor(this.available ? $r('app.color.ink') : $r('app.color.subtle'))
          .accessibilityLevel('no').flexShrink(0)
      }
      Text(this.title()).fontSize(this.narrow ? TypeScale.caption : TypeScale.note).lineHeight(TypeScale.noteLine)
        .maxLines(this.compactModel ? 1 : undefined)
        .textOverflow({ overflow: this.compactModel ? TextOverflow.Ellipsis : TextOverflow.Clip })
        .ellipsisMode(EllipsisMode.CENTER)
        .fontWeight(TypeScale.bodyWeight).wordBreak(WordBreak.BREAK_ALL).flexShrink(1)
        .fontColor(!this.available ? $r('app.color.subtle') : this.selected ? $r('app.color.accent') : $r('app.color.ink'))
      if (this.available && !this.compactModel && !this.selected) {
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(11)
          .fontColor([$r('app.color.subtle')]).accessibilityLevel('no').flexShrink(0)
      }
    }.constraintSize({ maxWidth: '100%' })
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
  @Prop recovering: boolean = false;
  @Prop label: string = '发送';
  action: () => void = () => {};
  private activate(): void {
    if (this.recovering) {
      try {
        this.getUIContext().getPromptAction().showToast({ message: '正在恢复连接，可继续编辑草稿', duration: 2200 });
      } catch (_) {
        // The window can disappear during a tap. Sending stays paused.
      }
      return;
    }
    if (this.available) { this.action(); }
  }
  build() {
    Button({ type: ButtonType.Normal }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.arrow_up')).fontSize(20).fontWeight(FontWeight.Bold)
          .fontColor([this.available ? $r('app.color.paper') : $r('app.color.ink')]).accessibilityLevel('no')
      }.width(39).height(39).borderRadius(20)
        .backgroundColor(this.available ? $r('app.color.ink') : '#A8ABB8').opacity(this.available ? 1 : 0.56)
    }.width(44).height(PageMetrics.touch).padding(0).backgroundColor(Color.Transparent).borderRadius(22)
      .animation(Motion.timing(Motion.selection)).enabled(this.available || this.recovering)
      .accessibilityText(this.recovering ? '发送暂停，查看原因' : this.label).onClick(() => this.activate())
  }
}
