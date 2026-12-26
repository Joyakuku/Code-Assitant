import { Motion } from './Motion';
import { pasteboard } from '@kit.BasicServicesKit';
import { ArchiveObject } from '../services/OfflineArchive';
import { DirectoryItem } from '../services/WorkspaceCatalog';
import { OnlineReader, SessionTarget } from '../services/OnlineReader';
import { SessionAction, BranchPoint } from '../services/SessionAction';
import { AnswerBranch } from '../services/AnswerBranch';
import { SessionWindow } from '../services/SessionWindow';
import { ActionButton } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct SessionMenu {
  item: DirectoryItem = new DirectoryItem('', '', false);
  answerBranch: AnswerBranch | null = null;
  listOffset: number = 0;
  reader: OnlineReader | null = null;
  display: Record<string, string> = {};
  @Prop anchor: number = 0;
  @Prop viewportHeight: number = 0;
  @Prop viewportWidth: number = 0;
  current: () => boolean = () => false;
  register: (back: () => void) => void = () => {};
  finish: (action: string, result: string) => void = () => {};
  @State private view: string = '';
  @State private message: string = '';
  @State private loading: boolean = false;
  @State private writing: boolean = false;
  @State private title: string = '';
  @State private points: BranchPoint[] = [];
  @State private projects: ArchiveObject[] = [];
  @State private project: string = '';
  @State private affected: ArchiveObject[] = [];
  @State private children: number = 0;
  @State private measured: number = 462;
  private preview: ArchiveObject | null = null;
  private epoch: number = 0;
  private target(): SessionTarget { return new SessionTarget(this.item.key); }
  aboutToAppear(): void {
    this.register(() => this.back());
    if (this.answerBranch) {
      this.view = 'message-action';
      if (this.current() && this.reader) { this.open('message-action'); }
      else { this.message = '这条答复已不可用，请返回原对话核对。'; }
    }
  }
  aboutToDisappear(): void { this.epoch++; this.reader?.cancel(); this.register(() => {}); }
  private back(): void {
    if (this.writing) { return; }
    this.epoch++; this.reader?.cancel();
    if (!this.view || this.answerBranch) { this.finish('', ''); return; }
    this.view = ''; this.message = ''; this.loading = false; this.preview = null;
    this.projects = []; this.affected = []; this.points = [];
  }
  private action(kind: string): SessionAction {
    return new SessionAction(this.item.key, this.listOffset, this.item.path, this.item.title, this.item.pinned, kind);
  }
  private async branchChoices(target: AnswerBranch | null): Promise<BranchPoint[]> {
    if (!this.reader || !this.current() || !this.item.fork || (target && target.session !== this.item.key)) { return []; }
    if (!target) { return this.reader.branchPoints(this.item.key, this.listOffset); }
    const points = await this.reader.branchPoints(this.item.key, this.listOffset, proof => target.matchesOwner(proof));
    const matches = points.filter((point: BranchPoint) => target.matches(point));
    return matches.length === 1 ? matches : [];
  }
  private async open(view: string): Promise<void> {
    if (!this.current() || this.writing || this.loading || !this.reader) { return; }
    this.view = view; this.message = ''; this.title = this.item.title;
    if (!['organization', 'delete', 'message-action', 'window'].includes(view)) { return; }
    const epoch = ++this.epoch;
    const active = (): boolean => this.current() && epoch === this.epoch;
    this.loading = true;
    try {
      if (view === 'message-action') {
        const points = await this.branchChoices(this.answerBranch);
        if (!active()) { return; }
        this.points = points;
        if (!this.points.length) {
          this.message = this.answerBranch ? '这条答复已更新或不在可用的分支点中，请返回原对话核对。' :
            '最近的对话中还没有可创建分支的完整回复。';
        }
      } else if (view === 'window') {
        const reader = this.reader.projectReader();
        const proof = await reader.recent(this.item.key, this.listOffset);
        if (!active()) { reader.cancel(); return; }
        if (!proof?.page || proof.denied || proof.verifiedSession !== this.item.key || proof.page.session !== this.item.key) {
          throw new Error('无法读取此会话，请刷新后再试');
        }
        const dialog = new SessionWindow(reader, proof, this.display);
        await dialog.open(active);
        if (active()) { this.finish('window', ''); }
      } else {
        const data = await this.reader.sessionAction(this.action(view), active);
        if (!active()) { return; }
        this.preview = data;
        if (view === 'organization') {
          this.projects = data['projects'] as ArchiveObject[];
          this.project = String(data['projectId'] || '');
        } else {
          this.affected = data['sessions'] as ArchiveObject[];
          this.children = Number(data['subagentCount']);
        }
      }
    } catch (error) {
      if (active()) { this.message = (error as Error).message; }
    } finally {
      if (epoch === this.epoch) {
        this.loading = false;
        if (this.answerBranch && !this.current()) { this.points = []; this.message = '会话已变化，请返回原对话核对。'; }
      }
    }
  }
  private async apply(kind: string, input: string = '', point: BranchPoint | null = null): Promise<void> {
    if (!this.current() || this.writing || this.loading || !this.reader) { return; }
    const target = this.answerBranch;
    if (target && (kind !== 'message-action' || !point || !target.matches(point) || this.view !== kind)) { return; }
    if ((kind === 'delete' || kind === 'organization') && !this.preview) { return; }
    const epoch = ++this.epoch;
    const active = (): boolean => this.current() && epoch === this.epoch;
    this.writing = true; this.message = '';
    try {
      if (target && point) {
        const fresh = await this.branchChoices(target);
        if (!active() || target !== this.answerBranch) { return; }
        if (fresh.length !== 1 || fresh[0].nativeEnd !== point.nativeEnd) {
          this.points = []; this.message = '答复或分支点已变化，请返回原对话核对。'; return;
        }
        point = fresh[0];
      }
      const command = this.action(kind);
      command.input = input; command.branch = point; command.preview = this.preview;
      const wire = await this.reader.sessionAction(command, active);
      if (active()) {
        this.finish(kind, kind === 'message-action' ? JSON.stringify([this.target().provider, this.target().host, wire['id']]) : input);
      }
    } catch (error) {
      if (active()) { this.message = (error as Error).message; this.view = 'error'; }
    } finally {
      if (epoch === this.epoch) {
        this.writing = false;
        if (target && !this.current()) {
          this.points = []; this.view = 'error'; this.message = '请返回原会话核对分支状态，不会自动重试。';
        }
      }
    }
  }
  private async copy(text: string): Promise<void> {
    if (!text || this.writing || !this.current()) { return; }
    this.writing = true;
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      if (this.current()) { this.finish('copy', ''); }
    } catch { this.message = '未能复制，请检查剪贴板权限'; }
    finally { this.writing = false; }
  }
  private heading(): string {
    if (this.view === 'rename') { return '重命名'; }
    if (this.view === 'copy') { return '复制'; }
    if (this.view === 'organization') { return '项目'; }
    if (this.view === 'message-action') { return '创建聊天分支'; }
    if (this.view === 'archive') { return '归档会话？'; }
    if (this.view === 'delete') { return '永久删除会话？'; }
    return this.view === 'window' ? '在新窗口中打开' : '会话操作';
  }
  @Builder
  private option(label: string, icon: Resource, click: () => void, more: boolean = false, danger: boolean = false) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        // Tinting a stroke-only SVG also fills its transparent contours.
        // Base and dark resources carry the stroke color instead.
        Image(icon).width(21).height(21).accessibilityLevel('no')
        Text(label).layoutWeight(1).fontSize(TypeScale.body).lineHeight(TypeScale.compactLine)
          .fontColor(danger ? $r('app.color.danger') : $r('app.color.ink'))
        if (more) {
          Image($r('app.media.rail_disclosure')).width(16).height(16).fillColor($r('app.color.subtle')).accessibilityLevel('no')
        }
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).padding({ left: PageMetrics.control, right: PageMetrics.control, top: PageMetrics.pair, bottom: PageMetrics.pair })
      .borderRadius(13).backgroundColor(Color.Transparent).accessibilityText(label).onClick(click)
  }
  @Builder
  private line() {
    Divider().color($r('app.color.separator')).width('93%').margin({ top: 4, bottom: 4 })
  }
  @Builder
  private main() {
    if (this.target().provider === 'codex' || this.item.web) {
      if (this.item.rename) { this.option('重命名', $r('app.media.menu_rename'), () => this.open('rename')) }
      this.option(this.item.pinned ? '取消置顶' : '置顶', $r('app.media.menu_pin'), () => this.apply('pin'))
    }
    this.option(this.item.unread ? '标为已读' : '标为未读', $r('app.media.menu_unread'), () => this.finish('unread', ''))
    this.option('在新窗口中打开', $r('app.media.menu_window'), () => this.open('window'))
    if (this.target().provider === 'codex' || this.item.webProjects) {
      this.option('项目', $r('app.media.menu_project'), () => this.open('organization'), true)
      if (!this.item.web && this.item.fork) {
        this.line()
        this.option('创建聊天分支', $r('app.media.menu_fork'), () => this.open('message-action'), true)
      }
    }
    this.line()
    if (this.item.web && this.item.fork) {
      this.option('创建聊天分支', $r('app.media.menu_fork'), () => this.open('message-action'), true)
    }
    if (this.item.archiveWeb) {
      this.option('归档', $r('app.media.menu_archive'), () => this.open('archive'))
    }
    this.option('复制', $r('app.media.menu_copy'), () => this.open('copy'), true)
    if (this.target().provider === 'codex') {
      this.line()
      this.option('归档', $r('app.media.menu_archive'), () => this.open('archive'))
      if (this.target().host === 'local' || this.target().host.startsWith('codex:')) {
        this.option('永久删除', $r('app.media.menu_delete'), () => this.open('delete'), false, true)
      }
    }
  }
  @Builder
  private note(label: string) {
    Text(label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      .width('100%').padding({ left: PageMetrics.control, right: PageMetrics.control, top: PageMetrics.pair, bottom: PageMetrics.pair }).wordBreak(WordBreak.BREAK_WORD)
  }
  @Builder
  private choice(label: string, selected: boolean, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        Text(label).layoutWeight(1).fontSize(TypeScale.body).lineHeight(TypeScale.compactLine).wordBreak(WordBreak.BREAK_WORD)
          .fontColor(selected ? $r('app.color.accent') : $r('app.color.ink'))
        if (selected) { Text('✓').fontColor($r('app.color.accent')) }
      }.width('100%')
    }.width('100%').padding(12).borderRadius(12).backgroundColor(selected ? $r('app.color.selection') : Color.Transparent)
      .constraintSize({ minHeight: 48 }).accessibilityText(label + (selected ? '，当前项目' : '')).onClick(() => { if (!selected) { action(); } })
  }
  @Builder
  private submenu() {
    Row() {
      ActionButton({ label: '返回', quiet: true, action: () => this.back() })
      Text(this.heading()).layoutWeight(1).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ink')).textAlign(TextAlign.End).padding({ right: 12 })
    }.width('100%')
    this.line()
    if (this.view !== 'rename' && this.view !== 'delete' && this.view !== 'archive') {
      Text(this.item.listTitle()).width('100%').padding(12).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
    }
    if (this.loading) {
      LoadingProgress().width(32).height(32).margin(16).accessibilityText('正在核对会话')
    } else if (this.view === 'rename') {
      TextInput({ text: this.title, placeholder: '会话名称' }).fontSize(TypeScale.body).fontColor($r('app.color.ink'))
        .backgroundColor($r('app.color.panel')).borderRadius(12).constraintSize({ minHeight: 48 })
        .onChange((value: string) => { this.title = value; })
      if (Array.from(this.title.trim()).length > 120) { this.note('名称最多 120 个字符') }
      Row() {
        ActionButton({ label: '保存', available: !!this.title.trim() && this.title.trim() !== this.item.title &&
          Array.from(this.title.trim()).length <= 120, action: () => this.apply('rename', this.title.trim()) })
      }.width('100%').justifyContent(FlexAlign.End).padding(8)
    } else if (this.view === 'copy') {
      if (this.target().provider === 'codex' && !this.target().host.startsWith('wsl:')) {
        this.choice('会话链接', false, () => this.copy('codex://threads/' + this.target().id +
          (this.target().host === 'local' ? '' : '?hostId=' + encodeURIComponent(this.target().host))))
      }
      this.choice('会话 ID', false, () => this.copy(this.target().id))
      this.choice('会话标题', false, () => this.copy(this.item.title))
      if (this.item.path) { this.choice('工作目录', false, () => this.copy(this.item.path)) }
    } else if (this.view === 'organization' && !this.message) {
      this.note('仅更改项目归属，工作目录保持不变。')
      this.choice('未分配项目', !this.project, () => this.apply('organization'))
      ForEach(this.projects, (row: ArchiveObject) => {
        this.choice(String(row['name'] || row['title']), row['id'] === this.project, () => this.apply('organization', String(row['id'])))
      }, (row: ArchiveObject) => String(row['id']))
    } else if (this.view === 'message-action' && this.points.length) {
      this.note(this.answerBranch ? '将从这条答复创建独立对话，原对话和工作目录会保留。' :
        '选择一条回复，从这轮结束处创建分支。新会话沿用原工作目录。')
      ForEach(this.points, (point: BranchPoint, index: number) => {
        this.choice((this.answerBranch ? '从本轮答复开始 · ' : index === 0 ? '最近一轮 · ' : '') + point.title,
          false, () => this.apply('message-action', '', point))
      }, (point: BranchPoint) => point.key)
    } else if (this.view === 'archive') {
      this.note(this.item.title)
      this.note('归档后会话将移出当前列表，历史记录会保留。请先完成正在运行的任务。')
      this.choice('确认归档', false, () => this.apply('archive'))
    } else if (this.view === 'delete' && this.affected.length) {
      this.note('将永久删除以下会话及关联内容，无法撤销。' + (this.children ? '另含 ' + this.children + ' 个子任务。' : ''))
      ForEach(this.affected, (row: ArchiveObject) => { this.note(String(row['title'] || row['id'])) },
        (row: ArchiveObject) => String(row['id']))
      this.line()
      this.option('确认永久删除', $r('app.media.menu_delete'), () => this.apply('delete'), false, true)
    }
    if (this.message) { this.note(this.message) }
  }
  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column().width('100%').height('100%').backgroundColor($r('app.color.scrim'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
        .transition(Motion.enter(Motion.selection)).accessibilityText('关闭会话菜单').onClick(() => { if (!this.writing) { this.finish('', ''); } })
      Scroll() {
        Column() {
          if (this.writing) { this.note('正在提交…') }
          if (this.view) { this.submenu() } else { this.main() }
        }.width('100%').padding(7).enabled(!this.writing)
      }.width(Math.min(this.viewportWidth - 24, this.view ? 370 : 286)).constraintSize({ maxHeight: Math.max(96, this.viewportHeight - 32) })
        .backgroundColor($r('app.color.overlay_surface')).borderRadius(PageMetrics.bubble).clip(true)
        .transition(Motion.pop(this.anchor - Math.max(12, Math.min(this.viewportHeight - this.measured - 16, this.anchor - 28))))
        .shadow({ radius: 24, color: '#23101520', offsetY: 5 })
        .onAreaChange((_before, area) => { this.measured = Number(area.height); })
        .position({ x: 16, y: Math.max(12, Math.min(this.viewportHeight - this.measured - 16, this.anchor - 28)) })
    }.width('100%').height('100%')
  }
}
