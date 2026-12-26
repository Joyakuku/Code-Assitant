import { QuotaView, QuotaWindow } from '../services/ProviderQuota';
import { ActionButton, ReadingAction } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct QuotaShortcut {
  @Prop view: QuotaView | null = null;
  @Prop busy: boolean = false;
  open: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Stack() {
        Progress({ value: Math.max(0, this.view?.percent() ?? -1), total: 100, type: ProgressType.Ring })
          .style({ strokeWidth: 3, enableSmoothEffect: false })
          .color(this.view?.percent() === 0 ? $r('app.color.danger') : $r('app.color.accent'))
          .backgroundColor($r('app.color.separator')).width(40).height(40).accessibilityLevel('no')
        Text(this.busy ? '…' : this.view?.shortLabel() || '—').fontSize(TypeScale.caption)
          .fontColor($r('app.color.ink')).fontWeight(TypeScale.bodyWeight).fontFeature('"tnum" on')
          .textAlign(TextAlign.Center).constraintSize({ maxWidth: 36 }).accessibilityLevel('no')
      }
    }.width(PageMetrics.touch).height(PageMetrics.touch).padding(0).backgroundColor(Color.Transparent)
      .borderRadius(PageMetrics.corner).id('sessions-quota')
      .accessibilityText('服务商额度，' + (this.busy ? '正在读取' : this.view?.description() || '查看详情'))
      .onClick(() => this.open())
  }
}

@Component
export struct QuotaPanel {
  @Prop view: QuotaView | null = null;
  @Prop busy: boolean = false;
  refresh: () => void = () => {};
  manage?: () => void;
  build() {
    Column({ space: PageMetrics.group }) {
      Row({ space: PageMetrics.pair }) {
        Column({ space: PageMetrics.small }) {
          Text(this.view?.title() || '当前接入')
            .fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight)
            .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
          if (this.view?.updated) {
            Text('更新于 ' + this.view.updated).fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine)
              .fontColor($r('app.color.subtle')).fontFeature('"tnum" on')
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        ReadingAction({ label: '刷新额度', icon: $r('sys.symbol.arrow_clockwise'), spinning: this.busy,
          available: !this.busy, action: this.refresh })
      }.width('100%')
      if (this.busy || !this.view || this.view.message) {
        Text(this.busy ? '正在读取额度' : this.view?.message || '请刷新额度')
          .fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.subtle'))
          .wordBreak(WordBreak.BREAK_WORD).width('100%')
      }
      if (!this.busy && this.view?.unsupported && this.manage) {
        ActionButton({ label: '查看应用管理', quiet: true, secondary: true, action: () => this.manage?.() })
      }
      if (this.view?.balance) {
        Text(this.view.balance).fontSize(TypeScale.brand).fontFeature('"tnum" on')
          .fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
          .width('100%').padding({ top: PageMetrics.pair, bottom: PageMetrics.inset })
      }
      if (this.view && this.view.percent() >= 0) {
        Stack() {
          Progress({ value: this.view.percent(), total: 100, type: ProgressType.Ring })
            .style({ strokeWidth: 10, enableSmoothEffect: false }).width(144).height(144)
            .color(this.view.percent() === 0 ? $r('app.color.danger') : $r('app.color.accent'))
            .backgroundColor($r('app.color.panel')).accessibilityLevel('no')
          Column({ space: PageMetrics.small }) {
            Text(this.view.shortLabel()).fontSize(TypeScale.brand).fontWeight(FontWeight.Bold)
              .fontFeature('"tnum" on').fontColor($r('app.color.ink'))
            Text(this.view.windows.filter((item: QuotaWindow) => item.unit === '%').length > 1 ? '最低剩余' : '剩余')
              .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          }
        }.width('100%').padding({ top: PageMetrics.pair, bottom: PageMetrics.pair })
      }
      if (this.view) {
        ForEach(this.view.windows, (item: QuotaWindow) => {
          Column({ space: PageMetrics.pair }) {
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Center }) {
              Text(item.label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
                .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).margin({ right: PageMetrics.pair })
              Text('剩余 ' + item.remaining + (item.unit === '%' ? '%' : ' tokens'))
                .fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontFeature('"tnum" on')
                .fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
            }.width('100%')
            if (item.unit === '%') {
              Progress({ value: item.remaining, total: 100, type: ProgressType.Linear })
                .style({ strokeWidth: 6, enableSmoothEffect: false }).width('100%')
                .color($r('app.color.accent')).backgroundColor($r('app.color.panel')).accessibilityLevel('no')
            }
            if (item.reset) {
              Text('重置于 ' + item.reset).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                .fontColor($r('app.color.subtle')).fontFeature('"tnum" on')
            }
          }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: PageMetrics.pair })
        }, (item: QuotaWindow, index: number) => JSON.stringify([index, item.label, item.remaining, item.unit, item.reset]))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
