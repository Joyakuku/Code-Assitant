import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct SideChoice {
  @Prop title: string = '';
  @Prop singleLine: boolean = false;
  @Prop detail: string = '';
  @Prop icon: Resource;
  @Prop available: boolean = true;
  action: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.control }) {
        SymbolGlyph(this.icon).fontSize(TypeScale.inlineIcon).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
        Column() {
          Text(this.title).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
            .maxLines(this.singleLine ? 1 : undefined).textOverflow({ overflow: this.singleLine ? TextOverflow.Ellipsis : TextOverflow.None })
            .wordBreak(WordBreak.BREAK_ALL)
          if (this.detail) {
            Text(this.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
              .wordBreak(WordBreak.BREAK_ALL)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.caption)
          .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).borderRadius(PageMetrics.corner)
      .padding({ left: PageMetrics.control, right: PageMetrics.control, top: PageMetrics.pair, bottom: PageMetrics.pair })
      .backgroundColor(Color.Transparent).accessibilityText(this.title + (this.detail ? '，' + this.detail : ''))
      .enabled(this.available).onClick(() => { if (this.available) { this.action(); } })
  }
}

@Component
export struct SideHeader {
  @Prop temporary: boolean = false;
  @Prop managed: boolean = false;
  navigate: (action: string) => void = () => {};
  @Builder
  private tab(label: string, temporary: boolean) {
    Button({ type: ButtonType.Normal }) {
      Text(label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
        .fontWeight(this.temporary === temporary ? TypeScale.bodyWeight : FontWeight.Regular)
        .fontColor(this.temporary === temporary ? $r('app.color.link') : $r('app.color.ink'))
    }.layoutWeight(1).constraintSize({ minHeight: 40 }).borderRadius(20)
      .accessibilityText(label + (this.temporary === temporary ? '，已选择' : ''))
      .backgroundColor(this.temporary === temporary ? $r('app.color.paper') : Color.Transparent)
      .onClick(() => { if (this.temporary !== temporary) { this.navigate(temporary ? 'temporary' : 'saved'); } })
  }
  build() {
    Column() {
      Row() {
        this.tab('侧聊', false)
        this.tab('临时侧聊', true)
      }.width('100%').padding(PageMetrics.small).backgroundColor($r('app.color.panel')).borderRadius(24)
      if (this.managed) {
        Button({ type: ButtonType.Normal }) {
          Text(this.temporary ? '结束临时侧聊' : '新建侧聊').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor(this.temporary ? $r('app.color.danger') : $r('app.color.link'))
        }.backgroundColor(Color.Transparent).constraintSize({ minHeight: PageMetrics.touch })
          .padding({ left: PageMetrics.control, right: PageMetrics.control })
          .onClick(() => this.navigate(this.temporary ? 'end' : 'new'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
