import { commandLabel } from '../services/ComposerCommands';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct CommandMenu {
  @Prop names: string[] = [];
  @Prop query: string = '';
  @Prop goalPending: boolean = false;
  choose: (name: string, query: string) => void = () => {};
  build() {
    Scroll() {
      Column() {
        ForEach(this.names, (name: string) => {
          Button({ type: ButtonType.Normal }) {
            Row({ space: PageMetrics.pair }) {
              Text('/' + name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight)
                .fontColor($r('app.color.ink')).layoutWeight(1)
              Text(commandLabel(name)).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                .wordBreak(WordBreak.BREAK_ALL).flexShrink(1)
            }.width('100%')
          }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
            .padding({ left: PageMetrics.group, right: PageMetrics.group })
            .borderRadius(PageMetrics.corner).backgroundColor(Color.Transparent)
            .accessibilityText('/' + name + '，' + commandLabel(name))
            .enabled(name !== 'goal' || !this.goalPending)
            .onClick(() => this.choose(name, this.query))
        }, (name: string) => name)
      }.width('100%')
    }.width('100%').constraintSize({ maxHeight: PageMetrics.touch * 4 })
      .backgroundColor($r('app.color.composer')).borderRadius(PageMetrics.corner)
  }
}
