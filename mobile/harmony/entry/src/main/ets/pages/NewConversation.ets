import { LengthMetrics } from '@kit.ArkUI';
import { OnlineReader } from '../services/OnlineReader';
import { ArchiveObject } from '../services/OfflineArchive';
import { ActionButton } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct NewConversation {
  @Prop entry: string;
  @Prop host: string;
  @State creating: boolean = false;
  online: OnlineReader | null = null;
  done: (key: string) => void = () => {};
  private reader: OnlineReader | null = null;
  @State options: ArchiveObject[] = [];
  @State chosen: string = '';
  @State title: string = '';
  @State error: string = '';
  @State loading: boolean = true;
  @State uncertain: boolean = false;
  @State receipt: string = '';
  private async acknowledge(): Promise<void> {
    const reader = this.reader, attempt = this.receipt;
    if (!reader || !attempt || this.creating || this.loading) { return; }
    this.creating = true;
    try {
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: '已核对会话列表？', message: '这会移除本机的待确认标记，不会创建、删除或重发任何对话。',
        buttons: [{ text: '取消', color: $r('app.color.subtle') }, { text: '已核对', color: $r('app.color.accent') }] });
      if (choice.index !== 1 || this.reader !== reader || this.receipt !== attempt) { return; }
      await reader.creationReceipt(this.entry, this.host, attempt);
      if (this.reader === reader) { this.done(''); }
    } catch { this.error = '记录有变化，请返回会话列表重新核对。'; }
    finally { this.creating = false; }
  }
  aboutToAppear(): void {
    this.reader = this.online?.projectReader() || null;
    this.refresh();
  }
  private leave(): void {
    // Stop waiting only. A dispatched creation keeps its durable receipt
    // until the user checks the directory. No retry is issued on exit.
    this.reader?.cancel(); this.reader = null;
    this.done('');
  }
  aboutToDisappear(): void { this.reader?.cancel(); this.reader = null; }
  private async refresh(): Promise<void> {
    const reader = this.reader;
    if (!reader || this.creating) { return; }
    this.loading = true; this.error = ''; this.chosen = ''; this.options = [];
    try {
      const pending = await reader.creationReceipt(this.entry, this.host);
      if (reader !== this.reader) { return; }
      if (pending) {
        this.uncertain = true; this.receipt = pending;
        this.error = '上次创建的结果尚未确认。请先返回会话列表核对，避免重复创建。'; return;
      }
      const items = await reader.creationProjects(this.entry, this.host);
      if (reader !== this.reader) { return; }
      this.options = items;
      if (!items.length) { this.error = '当前来源没有可用的已授权项目，请在电脑上检查接入和目录。'; }
    } catch { if (reader === this.reader) { this.error = '暂时无法读取可用项目，请检查连接。'; } }
    finally { this.loading = false; }
  }
  private async submitCreation(): Promise<void> {
    const reader = this.reader;
    if (!reader || this.creating || !this.chosen || this.uncertain || this.loading) { return; }
    this.creating = true; this.error = '';
    try {
      const session = await reader.createConversation(this.entry, this.host, this.chosen, this.title.trim());
      if (reader === this.reader) { this.done(session); }
    } catch (error) {
      if (reader !== this.reader) { return; }
      this.uncertain = (error as Error).message === 'unknown';
      this.error = this.uncertain ? '创建结果待确认，请返回会话列表核对。' : '无法确认项目权限，请在电脑上核对目录信任状态。';
    } finally { this.creating = false; }
  }
  build() {
    Stack() {
      Column({ space: PageMetrics.control }) {
        Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
          space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
          Text('新建对话').fontSize(TypeScale.title).lineHeight(TypeScale.titleLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
            .flexGrow(1).flexShrink(0).constraintSize({ maxWidth: '100%' }).wordBreak(WordBreak.BREAK_WORD)
          ActionButton({ label: this.creating ? '返回' : '取消', secondary: true, quiet: true, action: () => this.leave() })
          if (this.options.length && !this.uncertain) {
            ActionButton({ label: this.creating ? '正在创建' : '创建对话', available: !!this.chosen && !this.creating,
              action: () => this.submitCreation() })
          }
        }.width('100%')
        TextInput({ text: this.title, placeholder: '对话标题（可选）' }).accessibilityText('对话标题')
          .fontSize(TypeScale.body).fontColor($r('app.color.ink')).constraintSize({ minHeight: 52 })
          .maxLength(120).borderRadius(PageMetrics.corner)
          .backgroundColor($r('app.color.panel')).enabled(!this.creating && !this.uncertain)
          .onChange((value: string) => { this.title = value; })
        if (this.options.length) {
          Text('选择项目').fontColor($r('app.color.subtle')).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
        }
        List({ space: 4 }) {
          ForEach(this.options, (item: ArchiveObject) => {
            ListItem() {
              Button({ type: ButtonType.Normal }) {
                Row({ space: PageMetrics.control }) {
                  Image($r('app.media.rail_folder')).width(22).height(22).accessibilityLevel('no')
                    .fillColor(this.chosen === item['key'] ? $r('app.color.accent') : $r('app.color.subtle'))
                  Column({ space: 4 }) {
                    Text(String(item['name'])).width('100%')
                      .fontColor(this.chosen === item['key'] ? $r('app.color.accent') : $r('app.color.ink'))
                      .fontSize(TypeScale.body).wordBreak(WordBreak.BREAK_ALL)
                    if (item['cwd'] && item['cwd'] !== item['name']) {
                      Text(String(item['cwd'])).fontColor($r('app.color.subtle')).fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine)
                        .wordBreak(WordBreak.BREAK_ALL).width('100%')
                    }
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                }.width('100%')
              }.constraintSize({ minHeight: 48 }).width('100%').padding(PageMetrics.control)
                .backgroundColor(this.chosen === item['key'] ? $r('app.color.selection') : Color.Transparent)
                .borderRadius(PageMetrics.corner).enabled(!this.creating && !this.uncertain)
                .accessibilitySelected(this.chosen === item['key'])
                .onClick(() => { this.chosen = item['key'] as string; })
            }
          }, (item: ArchiveObject) => item['key'] as string)
        }.layoutWeight(1).width('100%')
        if (this.loading || this.creating) { LoadingProgress().width(32).height(32) }
        if (this.creating && !this.receipt) {
          Text('可以返回列表。已提交的创建请求仍可能完成，请先核对列表。')
            .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        }
        if (this.receipt) {
          ActionButton({ label: '已核对会话列表', secondary: true, available: !this.creating,
            action: () => this.acknowledge() })
        }
        if (this.error) {
          Text(this.error).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger'))
          if (!this.uncertain) { ActionButton({ label: '刷新项目', secondary: true, action: () => this.refresh() }) }
        }

      }.width('100%').height('100%').constraintSize({ maxWidth: PageMetrics.roster }).padding(PageMetrics.inset)
        .alignItems(HorizontalAlign.Start).backgroundColor($r('app.color.paper'))
    }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
  }
}
