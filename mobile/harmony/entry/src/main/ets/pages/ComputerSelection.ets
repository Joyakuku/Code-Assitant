import { TypeScale, PageMetrics } from './TypeScale';
import { ActionButton } from './ActionButton';

@Component
export struct ComputerSelection {
  @Prop addresses: string[] = [];
  @Prop connected: string = '';
  label: (base: string) => string = (base: string) => base;
  choose: (base: string) => void = () => {};
  rename: (base: string) => void = () => {};
  remove: (base: string) => void = () => {};
  add: () => void = () => {};

  @Builder
  private more(base: string) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 3 }) {
        ForEach([0, 1, 2], (_dot: number) => {
          Row().width(4).height(4).borderRadius(2).backgroundColor($r('app.color.subtle'))
        })
      }.accessibilityLevel('no')
    }.width(PageMetrics.touch).height(PageMetrics.touch).backgroundColor(Color.Transparent)
      .accessibilityText(this.label(base) + '，电脑操作')
      .bindMenu([
        { value: '重命名', action: () => this.rename(base) },
        { value: '移除', action: () => this.remove(base) }
      ])
  }

  @Builder
  private name(base: string, recent: boolean) {
    Column({ space: PageMetrics.small }) {
      Text(this.label(base)).fontSize(recent ? TypeScale.section : TypeScale.body)
        .fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.label(base) !== base.replace('https://', '')) {
        Text(base.replace('https://', '')).fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).wordBreak(WordBreak.BREAK_ALL)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  private recent(base: string) {
    Column({ space: PageMetrics.small }) {
      Row() {
        Text(base === this.connected ? '当前电脑' : '上次连接').fontSize(TypeScale.note)
          .fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.accent')).layoutWeight(1)
        this.more(base)
      }.width('100%')
      Row({ space: PageMetrics.pair }) {
        Column({ space: PageMetrics.group }) {
          this.name(base, true)
          Button({ type: ButtonType.Capsule }) {
            Row({ space: PageMetrics.pair }) {
              Text('连接').fontSize(TypeScale.body).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.on_accent'))
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.inlineIcon).fontColor([$r('app.color.on_accent')])
            }.padding({ left: PageMetrics.inset, right: PageMetrics.inset })
          }.backgroundColor($r('app.color.accent')).constraintSize({ minHeight: PageMetrics.touch, maxWidth: '100%' })
            .accessibilityText('连接' + this.label(base)).onClick(() => this.choose(base))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Image($r('app.media.desktop')).width('43%').aspectRatio(1.12).objectFit(ImageFit.Contain).accessibilityLevel('no')
      }.width('100%').onClick(() => this.choose(base))
    }.width('100%').padding({ left: PageMetrics.inset, right: PageMetrics.control, bottom: PageMetrics.inset })
      .linearGradient({ angle: 135, colors: [[$r('app.color.panel'), 0], [$r('app.color.selection'), 1]] })
      .borderRadius(26)
  }

  build() {
    Column({ space: PageMetrics.control }) {
      Row({ space: PageMetrics.pair }) {
        Text('选择电脑').fontSize(TypeScale.section).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.ink')).layoutWeight(1)
        if (this.addresses.length) {
          ActionButton({ label: '添加电脑', secondary: true, symbol: $r('sys.symbol.plus'), action: this.add })
        }
      }.width('100%')
      if (this.addresses.length) {
        this.recent(this.addresses[0])
      } else {
        ActionButton({ label: '连接电脑', prominent: true, symbol: $r('sys.symbol.link'), action: this.add })
      }
      if (this.addresses.length > 1) {
        Text('其他电脑').fontSize(TypeScale.note).fontColor($r('app.color.subtle')).margin({ top: PageMetrics.control })
        ForEach(this.addresses.slice(1), (base: string) => {
          Row({ space: PageMetrics.control }) {
            Button({ type: ButtonType.Normal }) {
              Row({ space: PageMetrics.control }) {
                Image($r('app.media.desktop')).width(40).height(40).objectFit(ImageFit.Contain).accessibilityLevel('no')
                Column() { this.name(base, false) }.layoutWeight(1)
              }.width('100%')
            }.layoutWeight(1).constraintSize({ minHeight: PageMetrics.touch }).backgroundColor(Color.Transparent)
              .accessibilityText('连接' + this.label(base)).onClick(() => this.choose(base))
            this.more(base)
          }.width('100%')
          Divider().color($r('app.color.separator'))
        }, (base: string) => JSON.stringify([base, this.label(base)]))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
