import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { pasteboard } from '@kit.BasicServicesKit';
import { ReadingShell } from '../services/ReadingShell';
import { ReadingBlock } from '../services/ArchiveReader';
import { ReadingAction } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct ReadingPreview {
  block: ReadingBlock = new ReadingBlock('', '');
  bodySize: number = 17;
  close: () => void = () => {};
  current: () => boolean = () => false;
  @State state: string = 'loading';
  @State sourceVisible: boolean = false;
  @State attempt: number = 0;
  private shell: ReadingShell | null = null;
  private controller: webview.WebviewController = new webview.WebviewController();
  private started: boolean = false;
  private mounted: boolean = false;
  private timeout: number = -1;
  private source: string = '';
  private kind: string = '';
  private foreground = (active: boolean): void => { if (!active) { this.dismiss(); } };

  aboutToAppear(): void {
    this.mounted = true;
    this.source = this.block.text; this.kind = this.block.preview;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.eventHub.on('bridge-foreground', this.foreground);
    this.shell = new ReadingShell(context, this.kind === 'mermaid');
    this.begin();
  }

  aboutToDisappear(): void {
    this.mounted = false; clearTimeout(this.timeout);
    (this.getUIContext().getHostContext() as common.UIAbilityContext).eventHub.off('bridge-foreground', this.foreground);
  }

  private dismiss(): void {
    if (!this.mounted) { return; }
    this.mounted = false; clearTimeout(this.timeout); this.close();
  }

  private active(): boolean {
    if (!this.mounted) { return false; }
    if (this.current() && this.kind === this.block.preview && this.source === this.block.text) { return true; }
    this.dismiss(); return false;
  }

  private begin(): void {
    this.started = false; this.state = 'loading';
    const attempt = ++this.attempt, diagram = this.kind === 'mermaid';
    if ((!diagram && this.kind !== 'math') || !this.source.trim() || this.source.length > (diagram ? 16384 : 4096) ||
        (diagram && /%%\s*\{|^\s*---\s*$/m.test(this.source))) {
      this.fail(attempt); return;
    }
    this.timeout = setTimeout(() => this.fail(attempt), diagram ? 15000 : 6000);
  }

  private retry(): void {
    if (this.state !== 'failed' || !this.active()) { return; }
    this.controller = new webview.WebviewController();
    this.begin();
  }

  private select(source: boolean): void {
    if (this.active()) { this.sourceVisible = source; }
  }

  private async copySource(): Promise<void> {
    if (!this.active()) { return; }
    let message = '已复制源码';
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.source));
    } catch { message = '无法访问剪贴板'; }
    if (this.active()) { this.getUIContext().getPromptAction().showToast({ message: message }); }
  }

  private fail(attempt: number = this.attempt): void {
    if (!this.mounted || attempt !== this.attempt) { return; }
    clearTimeout(this.timeout); this.state = 'failed';
  }

  private ready(title: string, attempt: number = this.attempt): void {
    if (attempt !== this.attempt || !this.started || this.state !== 'loading' || !this.active()) { return; }
    if (title === 'preview-failed') { this.fail(attempt); }
    if (title === 'preview-ready') { clearTimeout(this.timeout); this.state = 'ready'; }
  }

  private async render(attempt: number = this.attempt): Promise<void> {
    if (attempt !== this.attempt || this.started || this.state !== 'loading' || !this.active()) { return; }
    this.started = true;
    try {
      if (this.controller.getUrl() !== ReadingShell.PAGE) { this.fail(attempt); return; }
      const ui = this.getUIContext();
      const size = Math.max(10, Math.min(80, ui.px2vp(ui.fp2px(this.bodySize))));
      const dark = (ui.getHostContext() as common.UIAbilityContext).config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      const result = await this.controller.runJavaScript('location.href===' + JSON.stringify(ReadingShell.PAGE) +
        '&&window.startPreview?.(' + JSON.stringify(this.kind) + ',' + JSON.stringify(this.source) + ',' + size + ',' + dark + ')');
      if (result !== 'true') { this.fail(attempt); }
    } catch { this.fail(attempt); }
  }

  build() {
    Column() {
      Row({ space: PageMetrics.pair }) {
        ReadingAction({ label: '返回', icon: $r('sys.symbol.arrow_up'), action: () => this.dismiss() })
          .rotate({ angle: -90 })
        Text(this.kind === 'math' ? '公式' : 'Mermaid 图表').fontSize(TypeScale.conversationTitle)
          .fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink')).layoutWeight(1)
      }.width('100%').constraintSize({ minHeight: PageMetrics.bar }).padding({ left: 6, right: PageMetrics.group })
      Scroll() {
        Column() {
          Row() {
            ForEach([false, true], (source: boolean) => {
              Button({ type: ButtonType.Capsule }) {
                Text(source ? '源码' : '渲染').fontSize(TypeScale.note)
                  .fontWeight(this.sourceVisible === source ? FontWeight.Medium : FontWeight.Normal)
                  .fontColor(this.sourceVisible === source ? $r('app.color.accent') : $r('app.color.ink'))
              }.backgroundColor(this.sourceVisible === source ? $r('app.color.paper') : Color.Transparent)
                .constraintSize({ minHeight: 40 }).layoutWeight(1).accessibilitySelected(this.sourceVisible === source)
                .onClick(() => this.select(source))
            }, (source: boolean) => String(source))
          }.width('100%').padding(PageMetrics.small).backgroundColor($r('app.color.panel')).borderRadius(100)
          if (this.sourceVisible) {
            Text(this.source).fontSize(this.bodySize - 1).fontFamily('monospace').lineHeight(TypeScale.sectionLine)
              .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
              .width('100%').padding(15).borderRadius(17).backgroundColor($r('app.color.panel'))
              .margin({ top: 14, bottom: 14 })
          }
          if (this.state === 'failed') {
            if (!this.sourceVisible) {
              Column() {
                SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(24)
                  .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
                Text(this.kind === 'math' ? '无法显示公式' : '无法显示图表')
                  .fontSize(TypeScale.body).fontColor($r('app.color.ink')).fontWeight(TypeScale.bodyWeight).margin({ top: 6 })
                Text('可查看或复制源码。').textAlign(TextAlign.Center)
                  .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                  .margin({ top: PageMetrics.group, bottom: PageMetrics.group })
                Button('重新读取', { type: ButtonType.Normal }).fontSize(TypeScale.body)
                  .fontColor($r('app.color.accent')).backgroundColor($r('app.color.selection')).borderRadius(16)
                  .constraintSize({ minHeight: PageMetrics.touch }).onClick(() => this.retry())
              }.width('100%').constraintSize({ minHeight: 200 }).justifyContent(FlexAlign.Center)
            }
          } else {
            Stack() {
              ForEach([this.attempt], (attempt: number) => {
                Web({ src: ReadingShell.PAGE, controller: this.controller, incognitoMode: true })
                  .height('100%').width('100%').javaScriptAccess(true).domStorageAccess(false).fileAccess(false)
                  .multiWindowAccess(false).allowWindowOpenMethod(false).mixedMode(MixedMode.None)
                  .geolocationAccess(false).blockNetwork(true).zoomAccess(true)
                  .onLoadIntercept(event => attempt !== this.attempt || !event ||
                    !this.shell?.navigation(event.data.getRequestUrl(), event.data.isMainFrame()))
                  .onInterceptRequest(event => this.shell!.response(attempt === this.attempt ?
                    event?.request.getRequestUrl() || '' : '', event?.request.getRequestMethod() || ''))
                  .onPageEnd(() => { this.render(attempt); })
                  .onTitleReceive(event => { if (event) { this.ready(event.title, attempt); } })
                  .onErrorReceive(event => { if (event?.request.isMainFrame()) { this.fail(attempt); } })
                  .onRenderExited(() => this.fail(attempt))
                  .onPermissionRequest(event => { event?.request.deny(); })
                  .onSslErrorEventReceive(event => { event?.handler.handleCancel(); this.fail(attempt); })
                  .onShowFileSelector(() => true).onDownloadStart(() => this.fail(attempt))
                  .enabled(this.state === 'ready' && !this.sourceVisible)
                  .accessibilityLevel(this.state === 'ready' && !this.sourceVisible ? 'auto' : 'no-hide-descendants')
              }, (attempt: number) => String(attempt))
              if (this.state === 'loading') {
                Column({ space: PageMetrics.pair }) {
                  LoadingProgress().width(32).height(32).color($r('app.color.accent'))
                  Text('正在生成预览').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                }.width('100%').height('100%').backgroundColor($r('app.color.panel')).justifyContent(FlexAlign.Center)
              }
            }.width('100%').height(this.kind === 'math' ? 100 : 276).borderRadius(16).clip(true)
              .visibility(this.sourceVisible ? Visibility.None : Visibility.Visible).margin({ top: 14, bottom: 14 })
          }
          Button({ type: ButtonType.Capsule }) {
            Text('复制源码').fontSize(TypeScale.note).fontColor($r('app.color.ink')).width('100%').textAlign(TextAlign.Start)
          }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).padding({ left: 11, right: 11 })
            .backgroundColor(Color.Transparent).onClick(() => { this.copySource(); })
        }.width('100%').padding(18)
      }.width('100%').layoutWeight(1).align(Alignment.TopStart)
    }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
  }
}
