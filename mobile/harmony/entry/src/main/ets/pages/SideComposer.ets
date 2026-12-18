import { Motion } from './Motion';
import { SketchBoard } from './SketchBoard';
import { GatewayHttp } from '../services/GatewayHttp';
import { CommandMenu } from './CommandMenu';
import { commandName, commandArgument, commandMatches } from '../services/ComposerCommands';
import { LengthMetrics } from '@kit.ArkUI';
import { ComposerChoice, ComposerSheetTitle, ComposerSend } from './ComposerControls';
import { effortName } from '../services/NativeDraft';
import { ModelPicker } from './ModelPicker';
import { common } from '@kit.AbilityKit';
import { SelectedAttachment } from '../services/SelectedAttachment';
import { DraftFile, ModelCatalog } from '../services/NativeDraft';
import { SideTransfer } from '../services/SideTransfer';
import { ArchiveObject } from '../services/OfflineArchive';
import { ActionButton, ReadingAction } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct SideComposer {
  model: SideTransfer | null = null;
  acceptPng: (use: (data: ArrayBuffer) => Promise<boolean>) => void = () => {};
  visible: () => boolean = () => false;
  done: (message: string) => void = () => {};
  @Prop paused: boolean = false;
  @Prop resumeAction: string = '';
  @Prop pendingReview: boolean = false;
  reviewReturned: () => void = () => {};
  resumeTap: () => void = () => {};
  @Prop canManage: boolean = false;
  @Prop canStop: boolean = false;
  manage: () => void = () => {};
  stop: () => void = () => {};
  writing: (active: boolean) => void = () => {};
  private focused: boolean = false;
  refresh: () => void = () => {};
  registerInput: (update: (dirty: boolean) => void, quote: (text: string, key: string) => void,
    back: () => boolean) => void = () => {};
  @State modes: string[] = [];
  @State modelLabel: string = '';
  @State effortLabel: string = '';
  @State uploadAvailable: boolean = false;
  private activity(): void { this.writing(this.focused || this.toolsOpen || this.modelOpen); }
  private quote(text: string, key: string): void {
    if (!this.model || !this.active || this.busy || !this.visible()) { return; }
    if (!text.trim() || text.length > 100000 || this.quotes.length >= 8) {
      this.notice = '最多引用 8 段，每段不超过 100000 字符'; return;
    }
    this.model.fields.quotes.push({ 'text': text, 'source': key.slice(0, 500), 'provider': 'codex' } as ArchiveObject);
    this.quoteVersion++; this.quotes = this.quotes.concat([text]); this.changed();
    try { this.getUIContext().getFocusController().requestFocus('side-draft'); } catch { /* Already retained. */ }
  }
  @State text: string = '';
  @State quotes: string[] = [];
  @State files: DraftFile[] = [];
  @State checking: boolean = false;
  @State progress: string = '';
  private syncFiles(): void {
    if (!this.model) { return; }
    this.files = this.model.files.slice(); this.checking = this.model.checking();
    const model = this.model;
    this.modes = model.modes.slice();
    this.modelLabel = model.readModels ? model.currentModel || '模型' : '';
    this.effortLabel = model.readModels ? effortName(model.currentEffort) || model.currentEffort || '强度' : '';
    this.uploadAvailable = model.canUpload;
    if (this.modelOpen && !model.readModels) { this.closeSheet(); }
  }
  @State notice: string = '';
  @State modelOpen: boolean = false;
  @State toolsOpen: boolean = false;
  @State board: boolean = false;
  private sourcePng: ArrayBuffer | null = null;
  private leaveBoard: () => void = () => {};
  private beginBoard(source: ArrayBuffer | null): void {
    if (!this.active || !this.model?.canUpload || this.board) { return; }
    this.closeSheet(); this.sourcePng = source; this.board = true; this.writing(true);
  }
  private closeBoard(): void {
    this.board = false; this.sourcePng = null; this.leaveBoard = () => {}; this.activity();
  }

  @State effortFirst: boolean = false;
  @State effortStep: boolean = false;
  private closeSheet(notify: boolean = true): void {
    if (this.busy) { return; }
    this.toolsOpen = false; this.modelOpen = false;
    if (notify) { this.activity(); }
  }
  private openTool(tool: string): void {
    if (this.paused) { return; }
    if (!this.active || !this.visible() || this.busy || !this.model) { return; }
    this.closeSheet(false);
    if (tool === 'tools' && (this.model.canUpload || this.canManage)) { this.toolsOpen = true; }
    else if (tool === 'upload' && this.model.canUpload) { this.attachment('add'); }
    else if ((tool === 'model' || tool === 'effort') && this.model.readModels && !this.checking) {
      this.effortFirst = tool === 'effort'; this.effortStep = this.effortFirst; this.modelOpen = true;
    }
    this.activity();
  }
  @State busy: boolean = false;
  preparing: (model: SideTransfer, mode: string) => void = () => {};
  claimed: (model: SideTransfer, preview: string, count: number) => void = () => {};
  @State submitStatus: string = '';
  @State unsaved: boolean = false;
  @State expanded: number = -1;
  private quoteVersion: number = 0;
  private active: boolean = false;
  private restore: boolean = true;
  private generation: number = 0;
  private selectionTimer: number = -1;
  private controller: TextAreaController = new TextAreaController();
  aboutToAppear(): void {
    if (!this.model) { return; }
    this.acceptPng(data => this.attachment('add', '', data));
    this.active = true; this.syncFiles(); this.text = this.model.fields.text;
    this.quotes = this.model.fields.quotes.map((q: ArchiveObject) => q['text'] as string);
    this.registerInput(() => this.syncFiles(), (text, key) => this.quote(text, key), () => {
      if (this.busy) { return true; }
      if (this.modelOpen || this.toolsOpen) { this.closeSheet(); return true; }
      return false;
    });
  }
  aboutToDisappear(): void {
    this.active = false; this.generation++; clearTimeout(this.selectionTimer);
  }
  private focus(): void {
    this.focused = true; this.activity();
    if (!this.model || !this.restore) { return; }
    this.restore = false;
    const start = this.model.fields.start, end = this.model.fields.end, ticket = this.generation;
    this.selectionTimer = setTimeout(() => {
      if (this.active && ticket === this.generation) { this.controller.setTextSelection(start, end); }
    }, 0);
  }
  private changed(): void {
    this.generation++;
    if (!this.unsaved) { this.notice = ''; }
  }
  private remove(index: number): void {
    if (!this.active || this.busy || !this.model || !this.quotes[index]) { return; }
    this.model.fields.quotes.splice(index, 1); this.quoteVersion++;
    this.quotes = this.model.fields.quotes.map((q: ArchiveObject) => q['text'] as string);
    this.expanded = -1; this.changed();
  }
  private async discard(): Promise<void> {
    if (this.paused) { return; }
    if (this.busy || !this.unsaved || !this.active || !this.visible()) { return; }
    const ticket = this.generation;
    try {
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: '离开未保存的侧聊草稿？',
        message: '请先复制需要保留的文字。离开后会失去本次未保存的修改，原侧聊中已保存的内容不受影响。',
        buttons: [{ text: '继续编辑', color: $r('app.color.accent') }, { text: '放弃修改', color: $r('app.color.danger') }] });
      if (choice.index === 1 && this.active && ticket === this.generation && this.unsaved && this.visible()) { this.done(''); }
    } catch { /* A dismissed dialog keeps the draft open. */ }
  }
  private async attachment(action: string, id: string = '', png: ArrayBuffer | null = null): Promise<boolean> {
    if (this.paused) { return false; }
    const model = this.model;
    if (!model || this.busy || this.modelOpen || !this.active || !this.visible()) { return false; }
    const ticket = ++this.generation;
    const current = (): boolean => this.active && ticket === this.generation && this.visible() && model === this.model;
    this.busy = true; this.notice = '';
    try {
      if (!await model.save()) { this.unsaved = true; this.notice = '尚未保存，请保留正文并核对原侧聊'; return false; }
      this.unsaved = false;
      if (!current()) { return false; }
      if (action === 'remove') {
        if (!await model.removeFile(id)) { this.notice = '未确认移除，请返回原侧聊核对'; }
        return false;
      }
      let name = '', data: ArrayBuffer | null = null;
      if (!id) {
        if (!model.canUpload || this.files.length >= 10 || model.remainingBytes() < 1) {
          this.notice = '附件已达上限，请先移除部分附件'; return false;
        }
        const file = png ? SelectedAttachment.sketch(png) : await SelectedAttachment.pick(getContext(this) as common.UIAbilityContext, model.remainingBytes(),
          current, () => { this.progress = '正在读取文件'; });
        if (!file || !current()) { return false; }
        if (!file.data) { this.notice = '单个文件需为 1 字节至 20 MB，附件合计不超过 100 MB'; return false; }
        name = file.name; data = file.data;
      }
      this.progress = id ? '正在核对上传结果' : '正在上传 ' + name;
      const result = await model.uploadFile(name, data, id, current);
      if (!current()) { return false; }
      if (result === 'checkExisting') { this.notice = '此文件已有待确认的上传，请先核对原记录'; }
      if (result === 'blocked') { this.notice = '未能处理附件，请核对文件与当前侧聊'; }
      if (result === 'unknown') { this.notice = '上传结果待确认，可按原编号核对'; }
      if (result === 'unsaved') { this.unsaved = true; this.notice = '尚未保存，请先核对侧聊草稿'; }
      return result === 'ready' || result === 'unknown' && !!data && model.files.some(file => file.preview === data);
    } catch { if (current()) { this.notice = '无法读取所选文件，请检查访问权限'; } return false; }
    finally { if (this.active) { this.syncFiles(); this.progress = ''; this.busy = false; } }
  }
  private async applyModel(catalog: ModelCatalog, id: string, effort: string): Promise<void> {
    if (this.paused) { return; }
    const visible = (): boolean => this.active && this.visible() && this.modelOpen;
    if (this.busy || !this.model || !visible()) { return; }
    this.busy = true; this.generation++; this.notice = '';
    try {
      const result = await this.model.applyModel(catalog, id, effort, visible);
      if (!this.active) { return; }
      if (result === 'unsaved' || result === 'blocked') {
        this.modelOpen = false; this.activity(); this.unsaved = result === 'unsaved';
        this.notice = this.unsaved ? '尚未保存，请核对原侧聊草稿' : '未更改模型，请返回侧聊核对当前任务。';
        return;
      }
      this.done(result === 'applied' ? '已更新侧聊模型设置' :
        result === 'review' ? '未更改模型，请核对原侧聊' : '模型设置待确认，请在原侧聊核对');
    } finally { if (this.active) { this.busy = false; } }
  }
  private commandRows(): string[] {
    if (!this.text.startsWith('/') || !this.modelLabel || this.checking || this.busy) { return []; }
    return commandMatches(this.text, ['model', 'reasoning']);
  }
  private chooseCommand(name: string, source: string): void {
    if (this.paused) { return; }
    if (!this.active || !this.visible() || !this.model || this.busy || source !== this.text) { return; }
    if (!['model', 'reasoning'].includes(name) || !this.model.readModels || this.checking || commandArgument(source)) {
      this.notice = '当前侧聊无法使用这条命令，输入已保留'; return;
    }
    this.text = ''; this.model.fields.text = ''; this.model.fields.select(0, 0); this.changed();
    this.openTool(name === 'reasoning' ? 'effort' : name);
  }
  private async finish(mode: string): Promise<void> {
    if (this.paused) { return; }
    const model = this.model;
    if (!mode || this.busy || !model || !this.active || !this.visible() || this.modelOpen) { return; }
    const name = this.text.startsWith('/') ? commandName(this.text) : '';
    if (name) { this.chooseCommand(name, this.text); return; }
    if (this.text === '/') { return; }
    const operation = GatewayHttp.begin('side');
    this.busy = true; this.generation++; this.notice = '';
    this.submitStatus = mode === 'queue' ? '正在请求排队' : mode === 'steer' ? '正在提交补充' : '发送中，等待电脑确认';
    try {
      this.preparing(model, mode);
      operation?.mark('feedback');
      if (!await model.save()) { this.unsaved = true; this.notice = '尚未保存，请保留正文并核对原侧聊'; return; }
      this.unsaved = false;
      if (!this.active || !this.visible()) { return; }
      operation?.mark('saved');
      const answer = await model.submit(mode, (preview, count) => {
        operation?.mark('claimed');
        if (this.active && this.visible() && model === this.model) { this.claimed(model, preview, count); }
      }, operation);
      operation?.mark(answer);
      if (!this.active || model !== this.model) { return; }
      if (answer === 'blocked') { this.notice = '未能核实发送条件，输入已保留'; this.refresh(); return; }
      // The parent can re-open a draft within the same UI frame. Discard
      // this input's presentation only after the matching receipt was settled.
      if (answer === 'confirmed' && model === this.model) {
        this.text = ''; this.quotes = []; this.files = []; this.expanded = -1;
        this.quoteVersion++; this.restore = true;
      }
      this.done(answer === 'confirmed' ? (mode === 'queue' ? '已排队' : mode === 'steer' ? '已补充' : '已发送') :
        answer === 'review' ? '未发出，请核对原侧聊' : '发送结果待确认，请在原侧聊的消息管理中核对');
    } finally {
      if (this.active) { this.preparing(model, ''); this.submitStatus = ''; this.busy = false; }
    }
  }
  @Builder
  private drawing() {
    SketchBoard({ initial: this.sourcePng, close: () => this.closeBoard(), back: cb => { this.leaveBoard = cb; },
      attach: async (data: ArrayBuffer): Promise<boolean> => {
        if (!this.board || !this.active || !this.model?.canUpload || this.model.files.length >= 10 ||
            data.byteLength > this.model.remainingBytes()) { return false; }
        return this.attachment('add', '', data);
      } })
  }
  @Builder
  private composerSheet() {
    Column() {
      ComposerSheetTitle({ title: this.modelOpen ? (this.effortStep ? '思考强度' : '选择模型') : '添加附件', available: !this.paused && !this.busy,
        close: () => this.closeSheet() })
      Scroll() {
        Column() {
          if (this.modelOpen && this.model?.readModels) {
            ModelPicker({ onStepChange: (efforts: boolean) => { this.effortStep = efforts; },
              currentModel: this.model.currentModel, currentEffort: this.model.currentEffort,
              readModels: this.model.readModels, effortFirst: this.effortFirst, applyLabel: '应用',
              applyModel: (catalog: ModelCatalog, id: string, effort: string) => { this.applyModel(catalog, id, effort); } })
              .enabled(!this.busy)
          } else if (this.toolsOpen && this.model?.canUpload) {
            ActionButton({ label: '草图绘制', secondary: true, quiet: true,
                available: this.files.length < 10 && this.model.remainingBytes() > 0, action: () => this.beginBoard(null) })
            ActionButton({ label: '上传本机文件', secondary: true, quiet: true,
              available: !this.paused && !this.busy && this.files.length < 10 && this.model.remainingBytes() > 0,
              action: () => this.openTool('upload') })
          }
          if (this.toolsOpen && this.canManage) {
            ActionButton({ label: '消息管理', secondary: true, quiet: true,
              action: () => { this.closeSheet(false); this.manage(); this.activity(); } })
          }
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: PageMetrics.inset })
      }.layoutWeight(1).width('100%').align(Alignment.TopStart)
    }.height('100%').width('100%').padding({ left: PageMetrics.group, right: PageMetrics.group })
  }
  @Builder
  private onlineActions() {
    if (this.text.startsWith('/') && commandName(this.text)) {
      ActionButton({ label: '打开', secondary: true, available: !this.paused && !this.busy && !this.checking,
        action: () => this.chooseCommand(commandName(this.text), this.text) })
    } else if (this.model && !this.checking && this.modes.includes('send')) {
      ComposerSend({ available: this.text !== '/' && !this.busy && (!!this.text.trim() || !!this.quotes.length || !!this.files.length),
        action: () => { this.finish('send'); } })
    } else if (this.model && !this.checking && this.modes.length &&
        (!!this.text.trim() || !!this.quotes.length || !!this.files.length)) {
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End, space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
        ForEach(this.modes, (mode: string) => {
          ActionButton({ label: mode === 'queue' ? '排队发送' : '补充当前任务',
            secondary: mode === 'steer', available: !this.paused && !this.busy, action: () => { this.finish(mode); } })
        }, (mode: string) => mode)
      }.width('100%')
    }
  }
  build() {
    Scroll() {
      Column({ space: PageMetrics.pair }) {
        if (this.submitStatus) {
          Text(this.submitStatus).width('100%').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.ink'))
            .accessibilityText(this.submitStatus)
        }
        if (this.notice) {
          Text(this.notice).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger')).wordBreak(WordBreak.BREAK_ALL)
        }
        if (!this.paused && this.commandRows().length) {
          CommandMenu({ names: this.commandRows(), query: this.text, choose: (name, query) => this.chooseCommand(name, query) })
        }
        Column() {
          TextArea({ text: this.text, controller: this.controller, placeholder: this.paused ? '正在恢复连接，可继续撰写' : '回复侧聊' })
            .id('side-draft').maxLength(100000).width('100%').constraintSize({ minHeight: PageMetrics.touch, maxHeight: PageMetrics.editorLimit })
            .animation(Motion.timing(Motion.press))
            .padding({ left: PageMetrics.group, right: PageMetrics.group, top: PageMetrics.control, bottom: PageMetrics.control })
            .fontSize(TypeScale.body).lineHeight(TypeScale.compactLine).fontColor($r('app.color.ink'))
            .placeholderColor($r('app.color.subtle')).caretColor($r('app.color.accent')).backgroundColor(Color.Transparent)
            .enabled(!this.busy).enterKeyType(EnterKeyType.NEW_LINE)
            .accessibilityText('回复侧聊，回车换行').onFocus(() => this.focus())
            .onBlur(() => { this.focused = false; this.activity(); })
            .onChange((text: string) => {
              if (!this.active || !this.model || this.busy || this.text === text) { return; }
              this.text = text; this.model.fields.text = text;
              this.model.fields.select(this.model.fields.start, this.model.fields.end); this.changed();
            })
            .onTextSelectionChange((start: number, end: number) => {
              if (!this.active || !this.model || this.busy || start < 0 || end < start) { return; }
              const fields = this.model.fields;
              if (fields.start !== start || fields.end !== end) { fields.select(start, end); this.changed(); }
            })
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(2) } }) {
            if (this.uploadAvailable || this.canManage) {
              ReadingAction({ label: '添加附件与工具', icon: $r('sys.symbol.plus'), available: !this.paused && !this.busy,
                action: () => this.openTool('tools') })
            }
            if (this.modelLabel && !this.checking) {
              ComposerChoice({ label: '选择侧聊模型', text: this.modelLabel, available: !this.paused && !this.busy,
                action: () => this.openTool('model') })
              ComposerChoice({ label: '思考强度', text: this.effortLabel,
                available: !this.paused && !this.busy, action: () => this.openTool('effort') })
            }
            if (this.pendingReview && !this.paused) {
              ActionButton({ label: '查看', quiet: true, secondary: true, action: this.reviewReturned })
                .accessibilityText('查看待回答的问题或审批')
            }
            Blank().flexGrow(1)
            if (!this.paused && this.canStop && !this.text.trim() && !this.quotes.length && !this.files.length) {
              ActionButton({ label: '停止', danger: true, quiet: true, action: this.stop })
            }
            if (this.paused) {
              Button(this.resumeAction).fontSize(TypeScale.note).fontColor($r('app.color.accent'))
                .backgroundColor(Color.Transparent).width(PageMetrics.touch).height(PageMetrics.touch)
                .padding(0).onClick(this.resumeTap)
            } else { this.onlineActions() }
          }.width('100%').padding({ left: PageMetrics.small, right: PageMetrics.pair, bottom: PageMetrics.pair })
        }.width('100%').backgroundColor($r('app.color.composer')).borderRadius(PageMetrics.inset)
        .borderWidth(1).borderColor($r('app.color.separator'))
          .bindContentCover(this.board, this.drawing(), {
            enableSafeArea: true, backgroundColor: $r('app.color.paper'), transition: Motion.enter(Motion.cover, 0, 18),
            onWillDismiss: () => this.leaveBoard(), onDisappear: () => this.closeBoard()
          })
          .bindSheet(this.toolsOpen || this.modelOpen, this.composerSheet(), {
            height: this.modelOpen ? (this.effortStep ? 448 : 324) : 112 + 56 * (2 * Number(this.uploadAvailable) + Number(this.canManage)), showClose: false, dragBar: false, backgroundColor: $r('app.color.paper'),
            onWillDismiss: (request: DismissSheetAction) => { if (!this.busy) { this.closeSheet(); request.dismiss(); } }
          })
        ForEach(this.quotes, (quote: string, index: number) => {
          Column({ space: PageMetrics.pair }) {
            Text(this.expanded === index ? quote : quote.slice(0, /[\uD800-\uDBFF]/.test(quote.charAt(159)) ? 159 : 160)).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
              if (quote.length > 160) {
                ActionButton({ label: this.expanded === index ? '收起引用' : '展开引用', secondary: true,
                  action: () => { this.expanded = this.expanded === index ? -1 : index; } })
              }
              ActionButton({ label: '移除引用', secondary: true, quiet: true, available: !this.paused && !this.busy, action: () => { this.remove(index); } })
            }.width('100%')
          }.width('100%').alignItems(HorizontalAlign.Start)
        }, (quote: string, index: number) => String(index) + '-' + this.quoteVersion)
        if (this.progress) {
          LoadingProgress().width(18).height(18).color($r('app.color.accent')).accessibilityLevel('no')
            .transition(Motion.enter(Motion.selection))
          Text(this.progress).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
        }
        ForEach(this.files, (file: DraftFile) => {
          Column({ space: PageMetrics.pair }) {
            Text(file.name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
            Text(file.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor(file.checking ? $r('app.color.danger') : $r('app.color.subtle'))
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
              if (file.preview && this.model?.canUpload) {
              ActionButton({ label: '预览与标注', quiet: true, action: () => this.beginBoard(file.preview) })
            }
            if (file.checking && this.model?.canUpload) {
                ActionButton({ label: '核对上传', secondary: true, available: !this.paused && !this.busy && !this.modelOpen,
                  action: () => { this.attachment('check', file.id); } }).accessibilityText('核对上传 ' + file.name)
              }
              ActionButton({ label: '移除附件', secondary: true, quiet: true, available: !this.paused && !this.busy && !this.modelOpen,
                action: () => { this.attachment('remove', file.id); } }).accessibilityText('移除附件 ' + file.name)
            }.width('100%')
          }.width('100%').alignItems(HorizontalAlign.Start)
        }, (file: DraftFile) => file.id + ':' + String(file.checking))
        if (this.unsaved) {
          ActionButton({ label: '放弃未保存的修改', danger: true, available: !this.paused && !this.busy, action: () => { this.discard(); } })
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
    }.width('100%').constraintSize({ maxHeight: '48%' }).align(Alignment.Bottom)
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
}
