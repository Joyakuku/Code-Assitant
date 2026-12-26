import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct MessageTabs {
  @Prop selected: string = 'gateway';
  local: boolean = true;
  @Prop available: boolean = true;
  choose: (name: string) => void = () => {};

  @Builder
  private tab(name: string, text: string) {
    Button({ type: ButtonType.Capsule }) {
      Text(text).fontSize(TypeScale.note).fontWeight(this.selected === name ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.selected === name ? $r('app.color.ink') : $r('app.color.subtle'))
        .textAlign(TextAlign.Center).maxLines(2).width('100%')
    }.layoutWeight(1).height(PageMetrics.touch).padding({ left: 3, right: 3 })
      .backgroundColor(this.selected === name ? $r('app.color.paper') : Color.Transparent)
      .accessibilityText(text).accessibilitySelected(this.selected === name)
      .enabled(this.available || this.selected === name)
      .onClick(() => { if (this.available && this.selected !== name) { this.choose(name); } })
  }

  build() {
    Row() {
      this.tab('gateway', '网关待发送')
      if (this.local) { this.tab('local', '本机待发') }
      this.tab('review', '待核对')
    }.width('100%').padding(3).borderRadius(PageMetrics.touch).backgroundColor($r('app.color.panel'))
  }
}
