import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { TerminalShell } from '../services/TerminalShell';
import { TerminalChoice, TerminalLink } from '../services/TerminalLink';
import { ProjectBookmark } from '../services/ProjectTools';
import { ArchiveObject } from '../services/OfflineArchive';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
import { ActionButton } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct TerminalPanel {
  reader: OnlineReader | null = null;
  proof: ReaderSnapshot | null = null;
  bookmark: ProjectBookmark = new ProjectBookmark();
  slot: (route: ArchiveObject) => Promise<string> = async () => '';
  visible: () => boolean = () => false;
  @Prop @Watch('visibilityChanged') shown: boolean = false;
  @State phase: string = 'ready';
  @State status: string = '正在加载终端屏幕';
  @State direct: boolean = true;
  @State font: number = 14;
  @State text: string = '';
  @State uncertain: boolean = false;
  @State sized: boolean = false;
  @State submitting: boolean = false;
  private revision: number = 0;
  private draft: TextAreaController = new TextAreaController();
  private start: number = 0;
  private end: number = 0;
  private completion: number = 0;
  @State choices: TerminalChoice[] = [];
  @State hint: string = '';
  @State completing: boolean = false;
  private controller: webview.WebviewController = new webview.WebviewController();
  private shell: TerminalShell | null = null;
  private link: TerminalLink | null = null;
  private token: string = '';
  private foreground: boolean = true;
  private mounted: boolean = false;
  private confirming: boolean = false;
  private labels: string[] = ['Ctrl+C', 'Tab', 'Enter', 'Esc', '↑', '↓', '←', '→'];
  private keys: string[] = ['\u0003', '\t', '\r', '\u001b', '\u001b[A', '\u001b[B', '\u001b[D', '\u001b[C'];
  private lifecycle = (foreground: boolean): void => { this.foreground = foreground; this.visibilityChanged(); };
  private active(): boolean { return this.mounted && this.foreground && this.shown && this.visible(); }
  private enabledInput(): boolean { return this.active() && this.phase === 'live' && !this.uncertain && !this.confirming; }
  private async screen(method: string, args: string = ''): Promise<boolean> {
    const key = this.token;
    try {
      if (!key || !this.mounted || this.controller.getUrl() !== TerminalShell.PAGE) { return false; }
      const result = await this.controller.runJavaScript('location.href===' + JSON.stringify(TerminalShell.PAGE) +
        '&&window.TerminalScreen?.' + method + '(' + args + ')');
      return this.token === key && this.mounted && result === 'true';
    } catch { return false; }
  }
  private configure(): void {
    if (this.token) { this.screen('configure', String(this.enabledInput()) + ',' + this.direct + ',' + this.font); }
  }
  private visibilityChanged(): void {
    if (!this.active()) { this.clearChoices(); this.link?.pause(); }
    else if (this.sized && this.phase === 'paused' && this.status === '已暂停显示') { this.link?.connect(false); }
    this.configure();
  }
  aboutToAppear(): void {
    const context = getContext(this) as common.UIAbilityContext;
    this.shell = new TerminalShell(context); this.mounted = true;
    context.eventHub.on('bridge-foreground', this.lifecycle);
    this.text = this.bookmark.terminalDraft; this.start = this.end = this.text.length;
    this.font = this.bookmark.terminalFont; this.direct = this.bookmark.terminalDirect;
    if (!this.reader || !this.proof) { return; }
    this.link = new TerminalLink(this.reader, this.proof, this.bookmark, this.slot, () => this.active(),
      (phase: string, message: string) => {
        if (phase !== 'live') { this.clearChoices(); }
        this.phase = phase; this.status = message; this.uncertain = this.bookmark.terminalUncertain;
        this.configure();
      }, async (seq: number, reset: boolean, output: string): Promise<boolean> =>
        this.active() && this.screen('write', String(seq) + ',' + reset + ',' + JSON.stringify(output)));
  }
  aboutToDisappear(): void {
    this.clearChoices(); this.mounted = false; this.token = ''; this.link?.dispose(); this.link = null;
    (getContext(this) as common.UIAbilityContext).eventHub.off('bridge-foreground', this.lifecycle);
  }
  private async attach(): Promise<void> {
    if (!this.mounted || this.token || this.controller.getUrl() !== TerminalShell.PAGE) { return; }
    const key = util.generateRandomUUID();
    this.token = key;
    if (!await this.screen('bind', JSON.stringify(key))) {
      if (this.token === key) { this.status = '终端屏幕加载失败，请重新打开终端视图'; this.token = ''; }
      return;
    }
    this.configure();
  }
  private message(url: string, channel: string, data: string): boolean {
    if (!this.link || !this.token || channel !== 'terminal:' + this.token || url !== TerminalShell.PAGE ||
        this.controller.getUrl() !== url || data.length > 400000 || !this.mounted) { return false; }
    const row = JSON.parse(data) as ArchiveObject, kind = row['kind'], value = row['value'];
    if (kind === 'size' && Array.isArray(value) && value.length === 2) {
      const size = value as number[];
      if (!this.link.dimensions(size[0], size[1])) { return false; }
      if (!this.sized) {
        this.sized = true; this.status = '项目终端';
        if (this.bookmark.terminalId && this.active()) { this.link.connect(false); }
      }
      return true;
    }
    if (!this.active()) { return false; }
    if (kind === 'rendered' && typeof value === 'number') { this.link.rendered(value); return true; }
    if (kind !== 'input' || !this.direct || !this.enabledInput() || typeof value !== 'string') { return false; }
    if (this.link.enqueue(value)) { return true; }
    this.status = '输入未发送，请核对连接和输入长度'; return false;
  }
  private clearChoices(): void {
    this.completion++; this.completing = false; this.hint = '';
    if (this.choices.length) { this.choices = []; }
  }
  private changeDraft(value: string): void {
    if (value === this.text) { return; }
    this.clearChoices(); this.revision++; this.text = value; this.bookmark.terminalDraft = value;
    this.start = this.end = value.length;
  }
  private select(start: number, end: number): void {
    if (start === this.start && end === this.end) { return; }
    this.clearChoices(); this.start = start; this.end = end;
  }
  private place(position: number): void {
    this.select(position, position);
    const revision = this.revision;
    setTimeout(() => {
      if (this.active() && !this.direct && this.revision === revision && this.start === position && this.end === position) {
        this.draft.setTextSelection(position, position);
      }
    }, 0);
  }
  private move(label: string): void {
    const value = this.text, start = this.start, end = this.end;
    if (start < 0 || end < start || end > value.length) { return; }
    if (label === '←') {
      this.place(start !== end ? start : Array.from(value.slice(0, start)).slice(0, -1).join('').length);
    } else if (label === '→') {
      this.place(start !== end ? end : end + (Array.from(value.slice(end))[0] || '').length);
    } else {
      const lines = value.split('\n'), before = value.slice(0, start).split('\n');
      const line = before.length - 1, next = line + (label === '↑' ? -1 : 1);
      if (next < 0 || next >= lines.length) { return; }
      const column = Array.from(before[line]).length;
      this.place((next ? lines.slice(0, next).join('\n').length + 1 : 0) +
        Array.from(lines[next]).slice(0, column).join('').length);
    }
  }
  private applyChoice(choice: TerminalChoice): void {
    if (!this.enabledInput() || this.direct || !this.choices.includes(choice)) { return; }
    const text = this.text.slice(0, choice.start) + choice.insert + this.text.slice(choice.end);
    if (text.length > 65520) { this.hint = '补全后内容过长'; return; }
    this.clearChoices(); this.changeDraft(text); this.place(choice.start + choice.insert.length);
  }
  private async complete(): Promise<void> {
    if (!this.link || !this.enabledInput() || this.direct || this.completing || this.submitting) { return; }
    this.clearChoices();
    if (this.start !== this.end || this.start < 0 || this.start > this.text.length) { this.hint = '请将光标放在路径内'; return; }
    const token = this.completion;
    this.completing = true; this.hint = '正在补全路径';
    try {
      const result = await this.link.complete(this.text, this.start);
      if (this.completion !== token || !this.enabledInput() || this.direct) { return; }
      this.choices = result.items;
      if (!result.truncated && this.choices.length === 1) { this.applyChoice(this.choices[0]); }
      else { this.hint = !this.choices.length ? '没有匹配的路径' : result.truncated ? '仅显示部分匹配项' : '选择路径'; }
    } catch {
      if (this.completion === token) { this.hint = '无法补全，请检查单行路径和终端连接'; }
    } finally { if (this.completion === token) { this.completing = false; } }
  }
  private shortcut(index: number): void {
    if (!this.enabledInput() || this.submitting) { return; }
    if (!this.direct) {
      if (index === 1 && this.text) { this.complete(); return; }
      if (index === 3) { this.clearChoices(); this.changeDraft(''); return; }
      if (index >= 4) { this.move(this.labels[index]); return; }
    }
    if (!this.link?.enqueue(this.keys[index])) { this.status = '按键未发送，请核对连接'; }
  }
  private async submit(): Promise<void> {
    if (!this.enabledInput() || this.submitting || this.direct || !this.text) { return; }
    this.clearChoices(); this.submitting = true;
    try {
      const original = this.text, key = this.token, revision = this.revision;
      if (/[\u0000\u001b\u009b]/.test(original)) { this.status = '编写内容含控制字符，请移除后再发送'; return; }
      if (!key || this.controller.getUrl() !== TerminalShell.PAGE) { return; }
      const mode = await this.controller.runJavaScript('location.href===' + JSON.stringify(TerminalShell.PAGE) +
        '&&window.TerminalScreen?.pasteMode()');
      if (key !== this.token || revision !== this.revision || (mode !== '1' && mode !== '0')) {
        this.status = '未确认粘贴模式，草稿已保留'; return;
      }
      const paste = mode === '1';
      if (!this.enabledInput() || this.direct || original !== this.text) { return; }
      const data = original.replace(/\r?\n/g, '\r');
      if (await this.link?.sendDraft((paste ? '\u001b[200~' + data + '\u001b[201~' : data) + '\r')) {
        if (revision === this.revision && this.text === original) { this.changeDraft(''); }
      } else if (!this.uncertain) { this.status = '输入未确认，草稿已保留'; }
    } catch { this.status = '未确认粘贴模式，草稿已保留'; }
    finally { this.submitting = false; }
  }
  private async closeTerminal(): Promise<void> {
    if (this.confirming || !this.active() || !this.link) { return; }
    const id = this.bookmark.terminalId, state = this.phase;
    if (!id) { return; }
    this.confirming = true; this.configure();
    try {
      if (state !== 'ended' && state !== 'missing') {
        const choice = await this.getUIContext().getPromptAction().showDialog({
          title: '结束当前终端？', message: '这会停止终端中的进程。\n' + this.proof?.directory,
          buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '结束终端', color: $r('app.color.danger') }] });
        if (choice.index !== 1) { return; }
      }
      if (this.active() && this.phase === state && this.bookmark.terminalId === id) { await this.link.end(); }
    } catch { /* Dismissal leaves the PTY intact. */ }
    finally { this.confirming = false; this.configure(); }
  }
  private resizeFont(delta: number): void {
    this.font = Math.min(28, Math.max(10, this.font + delta)); this.bookmark.terminalFont = this.font; this.configure();
  }
  build() {
    Column({ space: PageMetrics.small }) {
      Scroll() {
        Row({ space: PageMetrics.pair }) {
          if (this.phase === 'ready') {
            ActionButton({ label: '打开项目终端', available: this.sized, action: () => { this.link?.connect(true); } })
          } else if (this.phase === 'paused' || this.phase === 'web') {
            ActionButton({ label: '核对原终端', available: this.sized, action: () => { this.link?.connect(false); } })
          }
          if (this.phase === 'live') {
            if (this.uncertain) {
              ActionButton({ label: '已核对，继续输入', action: () => this.link?.acknowledge() })
            }
            ActionButton({ label: this.direct ? '切换到编写' : '切换到直接输入', secondary: true,
              available: !this.submitting, action: () => { this.clearChoices(); this.direct = !this.direct; this.bookmark.terminalDirect = this.direct; this.configure(); } })
          }
          ActionButton({ label: '字号 −', secondary: true, quiet: true, available: this.font > 10, action: () => this.resizeFont(-1) })
          Text(this.font.toString()).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          ActionButton({ label: '字号 ＋', secondary: true, quiet: true, available: this.font < 28, action: () => this.resizeFont(1) })
          ActionButton({ label: '清屏', secondary: true, action: () => { this.screen('clear'); } })
          if (this.phase === 'live' || this.phase === 'ended' || this.phase === 'missing') {
            ActionButton({ label: this.phase === 'live' ? '结束终端' : '关闭记录', danger: this.phase === 'live',
              secondary: true, action: () => { this.closeTerminal(); } })
          }
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
      Web({ src: TerminalShell.PAGE, controller: this.controller })
        .layoutWeight(1).width('100%').javaScriptAccess(true).domStorageAccess(false).fileAccess(false)
        .multiWindowAccess(false).allowWindowOpenMethod(false).mixedMode(MixedMode.None)
        .onLoadIntercept(event => !event || (event.data.isMainFrame() ?
          event.data.getRequestUrl() !== TerminalShell.PAGE : !TerminalShell.asset(event.data.getRequestUrl())))
        .onInterceptRequest(event => this.shell!.response(event?.request.getRequestUrl() || '', event?.request.getRequestMethod() || ''))
        .onPageBegin(() => { if (this.token) { this.link?.resetScreen(); this.token = ''; this.sized = false; } })
        .onPageEnd(() => { this.attach(); })
        .onPrompt(event => {
          if (!event) { return false; }
          try {
            if (this.message(event.url, event.message, event.value)) { event.result.handlePromptConfirm('ok'); }
            else { event.result.handleCancel(); }
          } catch { event.result.handleCancel(); }
          return true;
        })
      if (this.phase === 'live' && !this.uncertain) {
        Scroll() {
          Row({ space: PageMetrics.pair }) {
            ForEach(this.labels, (label: string, index: number) => {
              ActionButton({ label: !this.direct && index === 1 && this.text ? '补全路径' :
                !this.direct && index === 3 ? '清空草稿' : label,
                secondary: true, quiet: true, available: !this.submitting, action: () => this.shortcut(index) })
            }, (label: string) => label)
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        if (!this.direct) {
          if (this.hint) {
            Scroll() {
              Row({ space: PageMetrics.pair }) {
                Text(this.hint).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                ForEach(this.choices, (choice: TerminalChoice) => {
                  ActionButton({ label: choice.label, secondary: true, action: () => this.applyChoice(choice) })
                }, (choice: TerminalChoice) => choice.insert)
              }
            }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
          }
          Row({ space: PageMetrics.pair }) {
            TextArea({ text: this.text, controller: this.draft, placeholder: '编写后发送，回车换行' }).layoutWeight(1).maxLength(65520)
              .fontFamily('monospace').fontSize(TypeScale.body).enterKeyType(EnterKeyType.NEW_LINE)
              .constraintSize({ minHeight: 48, maxHeight: 96 }).onChange((value: string) => this.changeDraft(value))
              .onTextSelectionChange((start: number, end: number) => this.select(start, end))
            ActionButton({ label: this.submitting ? '发送中' : '发送', available: !!this.text && !this.submitting, action: () => { this.submit(); } })
          }.width('100%')
        }
      }
      Scroll() {
        Column({ space: 4 }) {
          Text(this.status).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor(this.uncertain || this.phase === 'paused' ?
            $r('app.color.danger') : $r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
          Text(this.proof?.directory || '').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
        }.alignItems(HorizontalAlign.Start).width('100%')
      }.width('100%').constraintSize({ maxHeight: '18%' })
    }.width('100%').height('100%')
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
}
