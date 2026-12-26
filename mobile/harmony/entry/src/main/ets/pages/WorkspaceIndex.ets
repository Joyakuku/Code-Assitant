import { PageMetrics, TypeScale } from './TypeScale';
import { ReadingAction } from './ActionButton';
import { ReaderSnapshot, OnlineReader } from '../services/OnlineReader';
import { TurnShelf } from './TurnShelf';
import { TurnRecord, TurnReview } from '../services/TurnReview';
import { Approval } from '../services/Approval';

// The index is a passive route. Only a deliberate selection mounts a tool.
@Component
export struct WorkspaceIndex {
  @Prop title: string = '';
  @Prop project: string = '';
  @Prop origin: string = '';
  @Prop records: boolean = false;
  @Prop menu: boolean = false;
  @Prop details: boolean = false;
  @Prop presented: boolean = false;
  @Prop queue: boolean = false;
  @Prop save: boolean = false;
  current: () => ReaderSnapshot | null = () => null;
  online: OnlineReader | null = null;
  choose: (action: string) => void = () => {};
  close: () => void = () => {};
  private source(): string {
    const proof = this.current();
    return [this.origin, proof?.model || '', proof?.effort || ''].filter((part: string) => !!part).join(' · ');
  }
  @Builder
  private row(label: string, icon: Resource, action: string) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.control }) {
        SymbolGlyph(icon).fontSize(TypeScale.icon).fontColor([$r('app.color.ink')]).accessibilityLevel('no')
        Text(label).fontSize(TypeScale.body).fontColor($r('app.color.ink')).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(TypeScale.caption).accessibilityLevel('no')
          .fontColor([$r('app.color.subtle')])
      }.width('100%').constraintSize({ minHeight: 50 }).padding({ left: 12, right: 12 })
    }.width('100%').padding(0).backgroundColor(Color.Transparent).borderRadius(PageMetrics.corner)
      .id('workspace-' + action).accessibilityText(label).onClick(() => this.choose(action))
  }
  @Builder
  private tools() {
    Column() {
      if (this.project) {
        Text(this.project).fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine).fontColor($r('app.color.subtle'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      Text(this.title || '对话详情').fontSize(TypeScale.body).fontWeight(FontWeight.Medium).lineHeight(TypeScale.bodyLine)
        .fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.source()).fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine).fontColor($r('app.color.subtle'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.alignItems(HorizontalAlign.Start).padding(PageMetrics.group).width('100%').margin({ bottom: PageMetrics.control })
      .backgroundColor($r('app.color.paper')).borderRadius(18)
    this.row('项目文件', $r('sys.symbol.folder'), 'files')
    this.row('Git 变更', $r('sys.symbol.link'), 'git-status')
    if (this.current()?.terminal) { this.row('项目终端', $r('sys.symbol.square_grid_2x2'), 'terminal') }
    if (this.current()?.sideChats) { this.row('侧聊', $r('sys.symbol.ellipsis_bubble'), 'side') }
    if (this.current()?.tasks) {
      this.row(this.current()?.webVersion ? '后台任务' : '子智能体', $r('sys.symbol.list_bullet'), 'agents')
    }
    if (this.save) { this.row('保存离线记录', $r('sys.symbol.archivebox'), 'save') }
    if (this.queue) { this.row('消息管理', $r('sys.symbol.ellipsis_bubble'), 'queue') }
    if (this.current()?.page?.rows.length) { this.row('本轮记录', $r('sys.symbol.list_bullet'), 'records') }
    if (this.menu) { this.row('会话操作', $r('sys.symbol.square_and_pencil'), 'menu') }
    if (this.details) { this.row('会话详情', $r('sys.symbol.info_circle'), 'details') }
  }
  private empty(): boolean {
    const proof = this.current(), review = new TurnReview(proof);
    return !review.sources.length && !review.change && !proof?.approvals.length && !review.records.length;
  }
  @Builder
  private turn() {
    TurnShelf({ current: this.current, presented: this.presented, online: this.online, open: () => this.choose('changes') })
    ForEach(this.current()?.approvals || [], (approval: Approval) => {
      Text(approval.title || '待回应').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
        .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD)
    }, (approval: Approval) => approval.id + ':' + approval.version)
    if (new TurnReview(this.current()).records.length) {
      Text('审批记录').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
        .fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
      ForEach(new TurnReview(this.current()).records, (record: TurnRecord) => {
        Column() {
          Text(record.title).fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine).fontColor($r('app.color.subtle'))
          if (record.text) {
            Text(record.text).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.ink'))
              .wordBreak(WordBreak.BREAK_WORD).copyOption(CopyOptions.LocalDevice)
          }
        }.alignItems(HorizontalAlign.Start).width('100%').padding({ top: PageMetrics.small, bottom: PageMetrics.small })
      }, (record: TurnRecord) => record.key)
    }
    if (this.empty()) {
      Text('本轮暂无任务、变更或待回应事项').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
    }
  }
  build() {
    Column() {
      Row({ space: PageMetrics.pair }) {
        ReadingAction({ label: this.records ? '返回工作区' : '关闭工作区',
          icon: this.records ? $r('sys.symbol.chevron_down') : $r('sys.symbol.xmark'), action: () => this.close() })
          .id('workspace-close')
        Text(this.records ? '本轮记录' : '工作区').layoutWeight(1).fontSize(TypeScale.section)
          .fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
      }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).margin({ bottom: PageMetrics.control })
      Scroll() {
        Column() {
          if (this.records) { this.turn() } else { this.tools() }
        }.width('100%').alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).width('100%').align(Alignment.Top)
    }.width('100%').height('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .backgroundColor($r('app.color.panel')).borderRadius(22)
  }
}
