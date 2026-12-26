import { DirectoryFilter } from '../services/WorkspaceCatalog';
import { LengthMetrics } from '@kit.ArkUI';
import { TypeScale } from './TypeScale';

@Component
export struct SessionFilters {
  initial: DirectoryFilter = new DirectoryFilter();
  sources: string[] = [];
  hosts: string[] = [];
  host: string = '';
  apply: (filter: DirectoryFilter, host: string) => void = () => {};
  @State private draft: DirectoryFilter = new DirectoryFilter();
  @State private selectedHost: string = '';
  aboutToAppear(): void {
    this.draft = this.initial.copy();
    this.selectedHost = this.host;
  }

  @Builder
  private chip(label: string, selected: boolean, action: () => void) {
    Button({ type: ButtonType.Capsule }) {
      Text(label).fontColor(selected ? $r('app.color.accent') : $r('app.color.ink'))
        .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).wordBreak(WordBreak.BREAK_ALL)
    }.padding({ left: 14, right: 14, top: 8, bottom: 8 }).constraintSize({ minHeight: 40, maxWidth: '100%' })
      .borderRadius(22).backgroundColor(selected ? $r('app.color.selection') : $r('app.color.panel'))
      .accessibilityText(label).accessibilitySelected(selected).onClick(action)
  }

  @Builder
  private phase(label: string, key: string) {
    this.chip(label, this.draft.phase === key, () => { this.draft.phase = this.draft.phase === key ? '' : key; })
  }

  build() {
    Column({ space: 14 }) {
      Text('筛选对话').fontSize(TypeScale.section).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
      Scroll() {
        Column({ space: 10 }) {
          Text('状态').fontSize(TypeScale.note).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
            this.chip('仅置顶', this.draft.pinned, () => { this.draft.pinned = !this.draft.pinned; })
            this.chip('仅未读', this.draft.unread, () => { this.draft.unread = !this.draft.unread; })
            this.phase('仅运行中', 'running')
            this.phase('仅待回应', 'awaiting')
          }.width('100%')
          if (this.sources.length) {
            Text('来源').fontSize(TypeScale.note).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
              this.chip('全部', !this.draft.source, () => { this.draft.source = ''; })
              ForEach(this.sources, (name: string) => {
                this.chip(name === 'local' ? '本机' : name, this.draft.source === name, () => {
                  this.draft.source = this.draft.source === name ? '' : name;
                })
              }, (name: string) => name)
            }.width('100%')
          }
          if (this.hosts.length > 1) {
            Text('运行位置').fontSize(TypeScale.note).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
              ForEach(this.hosts, (name: string) => {
                this.chip(name === 'local' ? '本机' : name, this.selectedHost === name, () => {
                  if (this.selectedHost !== name) { this.selectedHost = name; this.draft = new DirectoryFilter(); }
                })
              }, (name: string) => name)
            }.width('100%')
          }
        }.width('100%').alignItems(HorizontalAlign.Start)
      }.constraintSize({ maxHeight: 330 }).flexShrink(1).width('100%')
      Row({ space: 10 }) {
        Button('重置').layoutWeight(1).height(48).backgroundColor($r('app.color.panel')).fontColor($r('app.color.ink'))
          .onClick(() => { this.draft = new DirectoryFilter(); this.selectedHost = this.host; })
        Button('应用筛选').layoutWeight(2).height(48).backgroundColor($r('app.color.accent')).fontColor($r('app.color.on_accent'))
          .onClick(() => this.apply(this.draft.copy(), this.selectedHost))
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 20, right: 20, top: 16, bottom: 20 })
  }
}
