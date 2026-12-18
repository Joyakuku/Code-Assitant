import { LengthMetrics } from '@kit.ArkUI';
import { ProjectGit } from '../services/ProjectGit';
import { ActionButton } from './ActionButton';
import { TypeScale, PageMetrics } from './TypeScale';

@Component
export struct GitReview {
  task: ProjectGit | null = null;
  action: string = '';
  dismiss: (result: string) => void = () => {};
  @State title: string = '核对 Git 操作';
  @State detail: string = '';
  @State input: string = '';
  @State files: string[] = [];
  @State more: boolean = false;
  @State busy: boolean = false;
  @State ready: boolean = false;
  @State error: string = '';
  @State ended: boolean = false;
  private left: boolean = false;
  private scroll: Scroller = new Scroller();
  @State page: number = 0;
  aboutToAppear(): void { this.read(true); }
  aboutToDisappear(): void { this.left = true; this.task?.cancel(); }
  private async read(first: boolean): Promise<void> {
    if (!this.task || this.busy || this.left || this.ended) { return; }
    this.busy = true; this.error = '';
    try {
      const batch = first ? await this.task.prepare() : await this.task.more();
      if (this.left) { return; }
      this.title = this.task.title; this.detail = this.task.detail;
      this.files = batch; this.page++;
      if (!first) { this.scroll.scrollEdge(Edge.Top); }
      this.more = this.task.next >= 0; this.ready = !this.more;
    } catch {
      if (!this.left) {
        this.ended = true; this.more = false;
        this.error = '无法核对操作条件。请刷新仓库，检查分支、未提交的变更和冲突。';
      }
    } finally { if (!this.left) { this.busy = false; } }
  }
  private async execute(): Promise<void> {
    if (!this.task || !this.ready || this.left || this.ended || this.busy) { return; }
    const value = this.input;
    const invalid = this.task.inputError(value);
    if (invalid) { this.error = invalid; return; }
    this.busy = true; this.error = '';
    try {
      const message = await this.task.execute(value);
      if (!this.left) { this.dismiss(message); }
    } catch {
      if (!this.left) {
        this.error = this.task.posted ? '操作结果未确认。请查看变更、分支和提交历史，确认后再操作。' :
          '仓库或连接已变化，未提交操作。请刷新后重新核对。';
        this.ended = true;
      }
    } finally { if (!this.left) { this.busy = false; } }
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      Scroll(this.scroll) {
        Column({ space: PageMetrics.group }) {
          Text(this.title).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
          if (this.detail) {
            Text(this.detail).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
              .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
          }
          if (this.files.length) {
            Text('暂存文件 · 第 ' + this.page + ' 页' + (this.more ? ' · 另有下一页' : ''))
              .fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
            Column({ space: PageMetrics.pair }) {
              ForEach(this.files, (path: string) => {
                Text(path).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontFamily('monospace').fontColor($r('app.color.ink'))
                  .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
              }, (path: string) => path)
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
          if (this.more) {
            ActionButton({ label: '查看下一页暂存文件', available: !this.busy, secondary: true,
              action: () => { this.read(false); } })
          }
          if (this.ready && this.action === 'commit') {
            TextArea({ text: this.input, placeholder: '提交说明' }).width('100%').fontSize(TypeScale.body)
              .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
              .fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle')).caretColor($r('app.color.accent'))
              .constraintSize({ minHeight: 96, maxHeight: PageMetrics.editorLimit }).enterKeyType(EnterKeyType.NEW_LINE).accessibilityText('提交说明').enabled(!this.busy && !this.ended)
              .onChange((text: string) => { this.input = text; this.error = ''; })
          } else if (this.ready && this.action === 'create-branch') {
            TextInput({ text: this.input, placeholder: '新分支名称' }).fontSize(TypeScale.body)
              .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
              .fontColor($r('app.color.ink')).placeholderColor($r('app.color.subtle')).caretColor($r('app.color.accent'))
              .constraintSize({ minHeight: 48 }).accessibilityText('新分支名称').enabled(!this.busy && !this.ended)
              .onChange((text: string) => { this.input = text; this.error = ''; })
          }
          if (this.busy) {
            Text(this.ready ? '正在核对并执行，请稍候' : '正在读取仓库状态')
              .fontSize(TypeScale.body).fontColor($r('app.color.subtle'))
          } else if (this.error) {
            Text(this.error).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.danger'))
          }
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
            if (this.ready && !this.ended) {
              ActionButton({ label: '确认' + this.title, danger: this.action === 'abort-merge',
                available: !this.busy, action: () => { this.execute(); } })
            }
            ActionButton({ label: this.ended ? '查看最新变更' : '取消', secondary: true,
              available: !this.busy || !this.ready, action: () => this.dismiss(this.ended ? 'refresh' : '') })
          }.width('100%')
        }.width('100%').alignItems(HorizontalAlign.Start).padding(PageMetrics.pair)
      }.width('100%').layoutWeight(1).align(Alignment.TopStart)
    }.width('100%').height('100%')
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
}
